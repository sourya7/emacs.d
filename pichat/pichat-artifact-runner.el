;;; pichat-artifact-runner.el --- Explicit code execution on Pi's host -*- lexical-binding: t; -*-
;;; Commentary:
;; Not a sandbox.  Scripts can access credentials/network/files on the
;; selected host.  Pi tool permissions do not govern these subprocesses.
;;; Code:
(require 'cl-lib)
(require 'pichat-buffer-name)
(require 'subr-x)
(require 'pichat-artifact-elisp)
(require 'pichat-view)
(require 'pichat-artifact-result)
(require 'pichat-session)
(require 'pichat-path)

(defgroup pichat-artifact-runner nil "Explicit PiChat code runners." :group 'pichat)
(defcustom pichat-artifact-runner-timeout 120
  "Maximum subprocess run time in seconds (not output publication time)."
  :type '(number :tag "Seconds" :match-alternatives
                 ((lambda (v) (and (numberp v) (>= v 0)))))
  :group 'pichat-artifact-runner)
(defcustom pichat-artifact-runner-output-limit 65536
  "Maximum output characters shown in a subprocess result view."
  :type 'natnum :group 'pichat-artifact-runner)
(defcustom pichat-artifact-runner-output-max-bytes (* 32 1024 1024)
  "Maximum UTF-8 bytes retained in a subprocess spill file.
The run continues after this limit, but the resulting file is incomplete."
  :type 'natnum :group 'pichat-artifact-runner)
(defcustom pichat-artifact-runner-output-directory nil
  "Directory for published output files.
Nil uses the runtime's temporary directory (remote /tmp for SSH runtimes).
An override must be accessible to the runtime through its path mappings."
  :type '(choice (const :tag "Runtime temporary directory" nil) directory)
  :group 'pichat-artifact-runner)
(defcustom pichat-artifact-runner-publication-timeout 30
  "Maximum seconds allowed to publish an output file over TRAMP."
  :type '(number :tag "Seconds" :match-alternatives
                 ((lambda (v) (and (numberp v) (>= v 0)))))
  :group 'pichat-artifact-runner)

(defvar pichat-artifact-runner-specs
  '((python :context origin-host :aliases ("python" "python3" "py")
            :start pichat-artifact-runner--script :executable "python3" :extension ".py")
    (javascript :context origin-host :aliases ("javascript" "js" "node")
                :start pichat-artifact-runner--script :executable "node" :extension ".js")
    (shell :context origin-host :aliases ("sh" "shell" "bash")
           :start pichat-artifact-runner--script :executable "sh" :extension ".sh")
    (elisp :context emacs :aliases ("elisp" "emacs-lisp")
           :start pichat-artifact-runner--elisp)
    (mermaid :context local-independent :aliases ("mermaid" "mmd")
             :start pichat-artifact-mermaid--run))
  "Named runner definitions; :start receives code, directory, session and spec.
:context must be `origin-host', `local-independent', or `emacs'.
Local-independent runners use local temporary storage, not the origin cwd.
Emacs runners evaluate in-process and reject SSH origins.
SESSION describes captured provenance, including output path accessibility;
it need not represent a live RPC process.")

(defun pichat-artifact-runner-register (spec)
  "Register SPEC with a unique ID, language aliases and start function."
  (unless (and (memq (plist-get (cdr spec) :context)
                     '(origin-host local-independent emacs))
               (symbolp (car spec))
               (cl-every #'stringp (plist-get (cdr spec) :aliases))
               (symbolp (plist-get (cdr spec) :start)))
    (error "Invalid runner specification"))
  (setq pichat-artifact-runner-specs
        (append (cl-remove (car spec) pichat-artifact-runner-specs :key #'car)
                (list spec))))
(autoload 'pichat-artifact-mermaid--run "pichat-artifact-mermaid")

(defvar-local pichat-artifact-runner--process nil)
(defvar-local pichat-artifact-runner--timer nil)
(defvar-local pichat-artifact-runner--file nil)
(defvar-local pichat-artifact-runner--captured-output nil)
(defvar-local pichat-artifact-runner--preview-limit nil)
(defvar-local pichat-artifact-runner--share-limit nil)
(defvar-local pichat-artifact-runner--preview-truncated nil)
(defvar-local pichat-artifact-runner--status nil)
(defvar-local pichat-artifact-runner--terminal-reason nil)
(defvar-local pichat-artifact-runner--exit nil)
(defvar-local pichat-artifact-runner--code nil)
(defvar-local pichat-artifact-runner--directory nil)
(defvar-local pichat-artifact-runner--executable nil)
(defvar-local pichat-artifact-runner--transport nil)
(defvar-local pichat-artifact-runner--session nil)
(defvar-local pichat-artifact-runner--staging nil)
(defvar-local pichat-artifact-runner--output-file nil)
(defvar-local pichat-artifact-runner--output-bytes 0)
(defvar-local pichat-artifact-runner--discarded-bytes 0)
(defvar-local pichat-artifact-runner--capture-error nil)
(defvar-local pichat-artifact-runner--plan nil)
(defvar-local pichat-artifact-runner--result-error nil)
(defvar-local pichat-artifact-runner--artifact-file nil)
(defvar-local pichat-artifact-runner--artifact-runtime-path nil)

(autoload 'pichat-artifact-mermaid-download-image "pichat-artifact-mermaid" nil t)

(defvar-keymap pichat-artifact-runner-result-mode-map
  :doc "Keymap for `pichat-artifact-runner-result-mode'."
  :parent pichat-artifact-result-mode-map
  "P" #'pichat-artifact-mermaid-download-image)

(define-derived-mode pichat-artifact-runner-result-mode pichat-artifact-result-mode
  "PiChat-Code-Run"
  "Read the output and exit status of a code block run in a subprocess.

\\{pichat-artifact-runner-result-mode-map}")

(defun pichat-artifact-runner-select (language)
  "Return runner spec for LANGUAGE, prompting for unknown or missing language."
  (or (cl-find-if (lambda (spec) (member (downcase (or language "")) (plist-get (cdr spec) :aliases)))
                  pichat-artifact-runner-specs)
      (assoc (intern (completing-read "Run with: "
                                    (mapcar (lambda (spec) (symbol-name (car spec)))
                                            pichat-artifact-runner-specs)
                                    nil t)) pichat-artifact-runner-specs)))

(defun pichat-artifact-runner--output-description (&optional for-agent)
  "Describe output availability, omitting Emacs-only paths when FOR-AGENT."
  (cond
   (pichat-artifact-runner--output-file
    (format "Output: %s; %soutput at %s (%d bytes captured%s)"
            (if pichat-artifact-runner--preview-truncated
                "preview shown" "full output shown in view")
            (if (> pichat-artifact-runner--discarded-bytes 0)
                "INCOMPLETE " "")
            pichat-artifact-runner--output-file
            pichat-artifact-runner--output-bytes
            (concat
             (if (> pichat-artifact-runner--discarded-bytes 0)
                 (format "; %d bytes discarded at safety limit"
                         pichat-artifact-runner--discarded-bytes) "")
             (if pichat-artifact-runner--session ""
               "; Emacs-local, Pi access not verified"))))
   (pichat-artifact-runner--capture-error
    (concat "Output: full output unavailable to Pi ("
            (pichat-artifact-result-bounded pichat-artifact-runner--capture-error)
            ")"
            (if (or for-agent (not pichat-artifact-runner--staging)) ""
              (format "; Emacs-only staging file: %s"
                      pichat-artifact-runner--staging))))
   (pichat-artifact-runner--staging
    (if (eq pichat-artifact-runner--status 'publishing)
        "Output: preview shown; publishing full output to Pi's host"
      "Output: preview shown; collecting full output (not yet available to Pi)"))
   (t "Output: preview shown")))

(defun pichat-artifact-runner--agent-output-description ()
  "Describe the shared output, not the Emacs view."
  (cond
   (pichat-artifact-runner--output-file
    (concat "Output excerpt — "
            (if (> pichat-artifact-runner--discarded-bytes 0)
                (format "INCOMPLETE output at %s (%d bytes captured; %d discarded)"
                        pichat-artifact-runner--output-file
                        pichat-artifact-runner--output-bytes
                        pichat-artifact-runner--discarded-bytes)
              (format "full output: %s" pichat-artifact-runner--output-file))
            (unless pichat-artifact-runner--session
              " (Emacs-local; Pi access not verified)")))
   (pichat-artifact-runner--capture-error
    (concat "Output excerpt — full output unavailable: "
            (pichat-artifact-result-bounded pichat-artifact-runner--capture-error)))
   (pichat-artifact-runner--staging
    (if (eq pichat-artifact-runner--status 'publishing)
        "Output excerpt — full output is being published"
      "Output excerpt — full output is still being collected"))
   (t "Output:")))

(defun pichat-artifact-runner--fence (text)
  "Delimit TEXT safely even when it contains Markdown fences."
  (let ((fence "```"))
    (while (string-match-p (regexp-quote fence) text)
      (setq fence (concat fence "`")))
    (concat fence "\n" text (unless (string-suffix-p "\n" text) "\n") fence)))

(defun pichat-artifact-runner--report ()
  "Return a bounded report using this run's captured sharing threshold."
  (let ((pichat-artifact-result-share-limit
         (or pichat-artifact-runner--share-limit
             pichat-artifact-result-share-limit)))
    (format "Ran with %s — %s%s%s\n\nExecuted script:\n%s\n\n%s\n%s"
            (or (plist-get pichat-artifact-runner--plan :label)
                (file-name-nondirectory pichat-artifact-runner--executable))
            (pcase pichat-artifact-runner--status
              ('running "running (partial output)")
              ('publishing "publishing output (not ready to share)")
              ('timeout "timed out")
              ('exit (format "exit %s" pichat-artifact-runner--exit))
              ('signal (format "signal (status %s)" pichat-artifact-runner--exit))
              (_ "unknown"))
            (cond (pichat-artifact-runner--artifact-runtime-path
                   (format "\nRendered PNG: %s" pichat-artifact-runner--artifact-runtime-path))
                  (pichat-artifact-runner--artifact-file
                   "\nRendered PNG is not verified Pi-accessible; see the result view")
                  (t ""))
            (if pichat-artifact-runner--result-error
                (format "\nRender error: %s"
                        (pichat-artifact-result-bounded
                         pichat-artifact-runner--result-error))
              "")
            (pichat-artifact-runner--fence
             (pichat-artifact-result-bounded pichat-artifact-runner--code))
            (pichat-artifact-runner--agent-output-description)
            (pichat-artifact-runner--fence
             (pichat-artifact-result-bounded pichat-artifact-runner--captured-output)))))

(defun pichat-artifact-runner--cleanup ()
  "Stop execution and remove the script and unpublished, unneeded staging."
  (when (timerp pichat-artifact-runner--timer)
    (cancel-timer pichat-artifact-runner--timer))
  (setq pichat-artifact-runner--timer nil)
  (let ((process pichat-artifact-runner--process)
        (file pichat-artifact-runner--file)
        (transport pichat-artifact-runner--transport))
    (setq pichat-artifact-runner--process nil
          pichat-artifact-runner--file nil)
    (if-let* ((stop (plist-get pichat-artifact-runner--plan :stop)))
        (funcall stop)
      ;; Otherwise `kill-buffer' can delete the process implicitly before
      ;; deferred cleanup gets a turn.  The closure owns only these resources.
      (when (and (process-live-p process) (eq (process-buffer process) (current-buffer)))
        (set-process-buffer process nil))
      (pichat-transport-run-when-idle
       transport
       (lambda ()
         (when (process-live-p process) (delete-process process))
         (when file (ignore-errors (delete-file file)))))))
  (when-let* ((cleanup (plist-get pichat-artifact-runner--plan :cleanup)))
    (setq pichat-artifact-runner--plan
          (plist-put pichat-artifact-runner--plan :cleanup nil))
    (condition-case err
        (funcall cleanup)
      (error (setq pichat-artifact-runner--result-error
                   (format "Cleanup failed: %s" (error-message-string err)))
             (message "PiChat runner: %s" pichat-artifact-runner--result-error))))
  ;; An explicitly reported failed staging file remains available for manual
  ;; inspection; successful published files outlive the result view.
  (when (and pichat-artifact-runner--staging
             (not pichat-artifact-runner--capture-error))
    (ignore-errors (delete-file pichat-artifact-runner--staging))
    (setq pichat-artifact-runner--staging nil)))

(defun pichat-artifact-runner--destination ()
  "Return (EMACS-FILE-PREFIX . PI-PATH-PREFIX) for output publication."
  (let* ((transport pichat-artifact-runner--transport)
         (ssh (eq (pichat-transport-kind transport) 'ssh))
         (override pichat-artifact-runner-output-directory)
         (directory (file-name-as-directory
                     (expand-file-name
                      (or override
                          (if ssh
                              (pichat-transport-runtime-file-name transport "/tmp")
                            temporary-file-directory)))))
         (remote (file-remote-p directory))
         (path (cond
                ((and ssh remote
                      (equal remote (pichat-transport-tramp-prefix transport)))
                 (file-local-name directory))
                ((and ssh remote)
                 (error "Output directory belongs to a different SSH target"))
                (t (plist-get
                    (pichat-path-resolve-to-runtime
                     (expand-file-name "pichat-output-" directory)
                     (if pichat-artifact-runner--session
                         (pichat-session-path-context
                          pichat-artifact-runner--session)
                       (pichat-transport-path-context pichat-transport-local)))
                    :path)))))
    (unless (and path (file-name-absolute-p path) (not (file-remote-p path)))
      (error "Output directory is not mapped to a native Pi runtime path"))
    (cons (expand-file-name "pichat-output-" directory)
          (expand-file-name "pichat-output-" (file-name-directory path)))))

(defun pichat-artifact-runner--publish ()
  "Publish this buffer's spill file to the captured Pi runtime."
  (when (and pichat-artifact-runner--staging
             (not pichat-artifact-runner--capture-error))
    (let ((target nil)
          (staging pichat-artifact-runner--staging))
      (condition-case err
          (let* ((destination (pichat-artifact-runner--destination))
                 (prefix (car destination)))
            (if (and (not (file-remote-p prefix))
                     (equal (file-name-directory prefix)
                            (file-name-directory staging)))
                (setq target staging)
              (with-timeout (pichat-artifact-runner-publication-timeout
                             (error "Output publication timed out"))
                (setq target (make-temp-file prefix nil ".txt"))
                (copy-file staging target t)
                (set-file-modes target #o600)
                (unless (= (file-attribute-size (file-attributes target))
                           pichat-artifact-runner--output-bytes)
                  (error "Published output size differs from captured output"))))
            (setq pichat-artifact-runner--output-file
                  (if (eq target staging)
                      (concat (cdr destination)
                              (substring (file-name-nondirectory staging)
                                         (length (file-name-nondirectory prefix))))
                    (concat (file-name-directory (cdr destination))
                            (file-name-nondirectory target))))
            (unless (eq target staging)
              (delete-file staging))
            (setq pichat-artifact-runner--staging nil))
        (error
         (setq pichat-artifact-runner--capture-error
               (format "output publication failed: %s" (error-message-string err)))
         (when (and target (not (equal target staging)))
           (ignore-errors (delete-file target))))))))

(defun pichat-artifact-runner--finish (process event)
  "Finish PROCESS on EVENT and publish its captured output."
  (let ((buffer (process-buffer process)))
    (when (buffer-live-p buffer)
      (with-current-buffer buffer
        (when (eq process pichat-artifact-runner--process)
          (setq pichat-artifact-runner--exit (process-exit-status process)
                pichat-artifact-runner--status 'publishing)
          (when (timerp pichat-artifact-runner--timer)
            (cancel-timer pichat-artifact-runner--timer))
          (setq pichat-artifact-runner--timer nil)
          (pichat-artifact-runner--publish)
          (when (and (eq (process-status process) 'exit)
                     (= pichat-artifact-runner--exit 0)
                     (not pichat-artifact-runner--terminal-reason))
            (when-let* ((finish (plist-get pichat-artifact-runner--plan :finish)))
              (condition-case err
                  (funcall finish)
                (error (setq pichat-artifact-runner--result-error
                             (error-message-string err))))))
          (setq pichat-artifact-runner--status
                (or pichat-artifact-runner--terminal-reason
                    (if (eq (process-status process) 'exit) 'exit 'signal)))
          (let ((inhibit-read-only t))
            (goto-char (point-max))
            (insert (format "\nExit: %s (%s)\n%s\n"
                            pichat-artifact-runner--exit (string-trim event)
                            (pichat-artifact-runner--output-description))))
          (pichat-artifact-runner--cleanup)
          (when pichat-artifact-runner--result-error
            (let ((inhibit-read-only t))
              (goto-char (point-max))
              (insert (format "Result error: %s\n" pichat-artifact-runner--result-error)))))))))

(defun pichat-artifact-runner--byte-prefix (text budget)
  "Return longest character prefix of TEXT fitting in BUDGET UTF-8 bytes."
  (let ((low 0) (high (length text)))
    (while (< low high)
      (let ((mid (/ (+ low high 1) 2)))
        (if (<= (string-bytes (encode-coding-string (substring text 0 mid)
                                                  'utf-8-unix)) budget)
            (setq low mid)
          (setq high (1- mid)))))
    (substring text 0 low)))

(defun pichat-artifact-runner--spool (text)
  "Append TEXT to the bounded local spill file, or record a capture error."
  (when (and pichat-artifact-runner--staging
             (not pichat-artifact-runner--capture-error)
             (not (string-empty-p text)))
    (let* ((bytes (string-bytes (encode-coding-string text 'utf-8-unix)))
           (remaining (max 0 (- pichat-artifact-runner-output-max-bytes
                                pichat-artifact-runner--output-bytes)))
           (part (if (<= bytes remaining) text
                   (pichat-artifact-runner--byte-prefix text remaining)))
           (written (string-bytes (encode-coding-string part 'utf-8-unix))))
      (condition-case err
          (progn
            (unless (string-empty-p part)
              (let ((coding-system-for-write 'utf-8-unix))
                (write-region part nil pichat-artifact-runner--staging t 'silent)))
            (cl-incf pichat-artifact-runner--output-bytes written)
            (cl-incf pichat-artifact-runner--discarded-bytes (- bytes written)))
        (error (setq pichat-artifact-runner--capture-error
                     (format "output capture failed: %s" (error-message-string err))))))))

(defun pichat-artifact-runner--filter (process output)
  "Record PROCESS OUTPUT for the preview and shareable result.
Keep both bounded and spool output if either exceeds its limit."
  (when (buffer-live-p (process-buffer process))
    (with-current-buffer (process-buffer process)
      (when (and (eq pichat-artifact-runner--status 'running)
                 (or (null pichat-artifact-runner--process)
                     (eq process pichat-artifact-runner--process)))
        (let* ((preview-limit (or pichat-artifact-runner--preview-limit
                                  (max 0 pichat-artifact-runner-output-limit)))
               (share-limit (or pichat-artifact-runner--share-limit
                                (max 0 pichat-artifact-result-share-limit)))
               (previous (length pichat-artifact-runner--captured-output))
               (remaining (max 0 (- preview-limit previous)))
               (shown (substring output 0 (min remaining (length output))))
               (preview-overflow (> (length output) remaining))
               (spill (> (+ previous (length output))
                         (min preview-limit share-limit)))
               (created nil)
               (inhibit-read-only t))
          (unless (string-empty-p shown)
            (goto-char (point-max))
            (insert shown)
            (setq pichat-artifact-runner--captured-output
                  (concat pichat-artifact-runner--captured-output shown)))
          (when (and spill (not pichat-artifact-runner--staging)
                     (not pichat-artifact-runner--capture-error))
            (condition-case err
                (setq pichat-artifact-runner--staging
                      (make-temp-file "pichat-output-" nil ".txt")
                      created t)
              (error (setq pichat-artifact-runner--capture-error
                           (format "output capture failed: %s"
                                   (error-message-string err)))))
            (pichat-artifact-runner--spool pichat-artifact-runner--captured-output))
          (when pichat-artifact-runner--staging
            ;; The new file already contains SHOWN; later chunks must spool
            ;; their entire output even while SHOWN still grows in the view.
            (pichat-artifact-runner--spool
             (if created (substring output (length shown)) output)))
          (when (and preview-overflow (not pichat-artifact-runner--preview-truncated))
            (setq pichat-artifact-runner--preview-truncated t)
            (goto-char (point-max))
            (insert "\n[Preview limit reached; run continues]\n")))))))

(defun pichat-artifact-runner--timeout (process)
  "Stop PROCESS on deadline and report the timeout in its result buffer."
  (when (process-live-p process)
    (when (buffer-live-p (process-buffer process))
      (with-current-buffer (process-buffer process)
        (setq pichat-artifact-runner--terminal-reason 'timeout)
        (let ((inhibit-read-only t))
          (goto-char (point-max))
          (insert "\n[Timed out]\n"))))
    (let ((transport (when (buffer-live-p (process-buffer process))
                       (buffer-local-value 'pichat-artifact-runner--transport
                                           (process-buffer process)))))
      (pichat-transport-run-when-idle
       transport (lambda () (when (process-live-p process)
                              (delete-process process)))))))

(defun pichat-artifact-runner--context (directory session)
  "Return (TRANSPORT RUNTIME-CWD EMACS-CWD) for DIRECTORY and SESSION."
  (let* ((transport (if session (pichat-session-transport session)
                      pichat-transport-local))
         (ssh (eq (pichat-transport-kind transport) 'ssh))
         (cwd (if ssh (pichat-session-runtime-cwd session) directory)))
    (when (and ssh (or (not (stringp cwd))
                       (not (file-name-absolute-p cwd))
                       (file-remote-p cwd)))
      (user-error "SSH session has no valid runtime working directory"))
    (let ((emacs-cwd (if ssh (pichat-transport-runtime-file-name transport cwd)
                       directory)))
      (when (and (file-remote-p directory)
                 (not (and ssh (equal (file-remote-p directory)
                                      (pichat-transport-tramp-prefix transport)))))
        (user-error "Runner directory does not belong to the Pi SSH target"))
      (unless (file-directory-p emacs-cwd)
        (user-error "Working directory is unavailable on the execution host: %s" cwd))
      (list transport cwd emacs-cwd))))

(defun pichat-artifact-runner--executable (name transport emacs-cwd)
  "Find NAME on TRANSPORT, using EMACS-CWD for the remote PATH lookup."
  (let* ((remote (eq (pichat-transport-kind transport) 'ssh))
         (default-directory emacs-cwd)
         (tramp-remote-path (if (and remote (pichat-transport-remote-path transport))
                                (pichat-transport-remote-path transport)
                              tramp-remote-path))
         (found (if remote (executable-find name t) (executable-find name))))
    (unless found (user-error "Runner executable not found on %s: %s"
                              (pichat-transport-label transport) name))
    (if (file-remote-p found) (file-local-name found) found)))

(defun pichat-artifact-runner-run (code language directory &optional session)
  "Run exact CODE using LANGUAGE's declared execution context policy.
For origin-host runners, SESSION supplies the host (local without SESSION).
DIRECTORY is the originating Emacs directory; for SSH the captured session's
runtime cwd, not DIRECTORY, determines where the subprocess runs.
Local-independent runners ignore DIRECTORY and use local temporary storage."
  (pichat-artifact-runner-start
   code (pichat-artifact-runner-select language) directory session))

(defun pichat-artifact-runner-capture-session (session)
  "Snapshot SESSION's execution and publication provenance, without RPC state."
  (when session
    (pichat-session-create
     :transport (copy-tree (pichat-session-transport session) t)
     :path-context (copy-tree
                    (or (pichat-session-path-context session)
                        (pichat-transport-path-context
                         (pichat-session-transport session) pichat-path-mappings)) t)
     :runtime-cwd (pichat-session-runtime-cwd session)
     :emacs-cwd (pichat-session-emacs-cwd session)
     :rpc-command (copy-tree (pichat-session-rpc-command session)))))

(defun pichat-artifact-runner-start (code spec directory session &optional handoff)
  "Execute CODE with selected SPEC and captured DIRECTORY and SESSION.
HANDOFF, when supplied, is (ORIGIN TOKEN), independent of execution context.
Reject unknown policies rather than silently executing locally.  Runners retain
responsibility for executable checks, resource limits, and cancellation."
  (let ((policy (plist-get (cdr spec) :context))
        (pichat-artifact-result--handoff-context handoff))
    (pcase policy
      ('local-independent
       (setq directory (file-name-as-directory temporary-file-directory)))
      ('origin-host
       (unless (and (stringp directory) (file-name-absolute-p directory))
         (user-error "Captured execution directory is unavailable; select the artifact again")))
      ('emacs
       (when (and session
                  (eq (pichat-transport-kind (pichat-session-transport session)) 'ssh))
         (user-error "Emacs Lisp runs in this Emacs, not on the SSH Pi host")))
      (_ (user-error "Runner %s must declare an execution context policy" (car spec))))
    (when (and (eq policy 'local-independent) (file-remote-p directory))
      (user-error "Local-independent runners require local temporary storage"))
    (let ((default-directory directory))
      (funcall (plist-get (cdr spec) :start) code directory session spec))))

(defun pichat-artifact-runner--elisp (code directory session _spec)
  "Run CODE in Emacs with DIRECTORY as its working directory.
Reject the operation if SESSION uses SSH."
  (pcase-let ((`(,transport ,_cwd ,_emacs-cwd)
               (pichat-artifact-runner--context directory session)))
    (when (eq (pichat-transport-kind transport) 'ssh)
      (user-error "Emacs Lisp runs in this Emacs, not on the SSH Pi host"))
    (pichat-artifact-elisp-run code directory)))

(defun pichat-artifact-runner--script (code directory session spec)
  "Run CODE in DIRECTORY with the interpreter described by SPEC.
Use SESSION to resolve the execution target and working directory."
  (pcase-let ((`(,transport ,cwd ,emacs-cwd)
               (pichat-artifact-runner--context directory session)))
    (pichat-artifact-runner--run-process code cwd emacs-cwd transport session spec)))

(defun pichat-artifact-runner--run-process (code cwd emacs-cwd transport session spec
                                                &optional plan)
  "Run CODE using runner SPEC on TRANSPORT in runtime directory CWD.
EMACS-CWD is the corresponding host directory.  SESSION is the runtime
that supplied the code.  Optional PLAN can override process arguments
and supply lifecycle hooks."
  (let* ((origin (current-buffer))
         (token (pichat-artifact-result-source-token origin))
         (executable (pichat-artifact-runner--executable
                      (or (plist-get plan :executable)
                          (plist-get (cdr spec) :executable))
                      transport emacs-cwd))
         (buffer (generate-new-buffer (pichat-buffer-name "Code Run")))
         (remote (eq (pichat-transport-kind transport) 'ssh))
         file)
    (condition-case error-data
        (progn
          (unless plan
            (setq file (make-temp-file
                        (if remote
                            (pichat-transport-runtime-file-name
                             transport "/tmp/pichat-code-")
                          "pichat-code-") nil (plist-get (cdr spec) :extension)))
            (with-temp-file file (insert code))
            (set-file-modes file #o600))
          (let* ((script (and file (if remote (file-local-name file) file)))
                 (command (if plan (cons executable (plist-get plan :args))
                            (list executable script))))
            (with-current-buffer buffer
              (setq default-directory emacs-cwd)
              (let ((inhibit-read-only t))
                (insert (format "Submitted code:\n%s\n\nHost: %s\nExecutable/arguments: %S\nCwd: %s\n\n[s] Share after completion  [w / g y] Copy  [q] Quit\n\nstdout/stderr:\n"
                                code (pichat-transport-description transport)
                                command cwd)))
              (pichat-artifact-runner-result-mode)
              (setq-local pichat-artifact-runner--plan plan
                          pichat-artifact-runner--file file
                          pichat-artifact-runner--captured-output ""
                          pichat-artifact-runner--preview-limit
                          (max 0 pichat-artifact-runner-output-limit)
                          pichat-artifact-runner--share-limit
                          (max 0 pichat-artifact-result-share-limit)
                          pichat-artifact-runner--status 'running
                          pichat-artifact-runner--code code
                          pichat-artifact-runner--directory cwd
                          pichat-artifact-runner--executable executable
                          pichat-artifact-runner--transport transport
                          pichat-artifact-runner--session session)
              (pichat-artifact-result-setup
               origin token (or (plist-get plan :report)
                                #'pichat-artifact-runner--report)
               (lambda () (not (memq pichat-artifact-runner--status
                                     '(running publishing)))))
              (add-hook 'kill-buffer-hook #'pichat-artifact-runner--cleanup nil t)
              (unless (boundp 'quit-window-kill-buffer)
                (add-hook 'quit-window-hook #'pichat-artifact-runner--cleanup nil t))
              (setq-local pichat-artifact-runner--process
                          (pichat-transport-make-process
                           transport cwd :name "pichat-code" :buffer buffer
                           :command command
                           :coding 'utf-8-unix
                           :filter #'pichat-artifact-runner--filter
                           :sentinel (or (plist-get plan :sentinel)
                                         #'pichat-artifact-runner--finish)))
              (setq-local pichat-artifact-runner--timer
                          (run-at-time pichat-artifact-runner-timeout nil
                                       (or (plist-get plan :timeout)
                                           #'pichat-artifact-runner--timeout)
                                       pichat-artifact-runner--process))))
          (pichat-view-display buffer 'pichat-result t)
          buffer)
      ((error quit)
       (if (and (buffer-live-p buffer)
                (memq #'pichat-artifact-runner--cleanup
                      (buffer-local-value 'kill-buffer-hook buffer)))
           (kill-buffer buffer)
         (when file (ignore-errors (delete-file file)))
         (when (buffer-live-p buffer) (kill-buffer buffer))
         (when-let* ((cleanup (plist-get plan :cleanup)))
           (ignore-errors (funcall cleanup))))
       (signal (car error-data) (cdr error-data))))))
(provide 'pichat-artifact-runner)
;;; pichat-artifact-runner.el ends here
