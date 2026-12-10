;;; pichat-artifact-mermaid.el --- Local Docker Mermaid rendering -*- lexical-binding: t; -*-
;;; Commentary:
;; Rendering is local even for an SSH Pi runtime.  Publication is separate.
;; Docker is defense in depth, not a sandbox or a Pi permission boundary.
;; A missing image is downloaded only after the user asks for it in the
;; result view (`pichat-artifact-mermaid-download-image'), never from a
;; prompt that opens when Docker replies.
;;; Code:
(require 'cl-lib)
(require 'subr-x)
(require 'pichat-artifact-runner)

(defgroup pichat-artifact-mermaid nil "Local Docker Mermaid rendering."
  :group 'pichat-artifact-runner)
(defcustom pichat-artifact-mermaid-image
  "ghcr.io/mermaid-js/mermaid-cli/mermaid-cli:11.12.0"
  "Container image used to render Mermaid diagrams.
If the image is missing, the result view offers to download it."
  :type 'string :group 'pichat-artifact-mermaid)
(defcustom pichat-artifact-mermaid-max-bytes (* 4 1024 1024)
  "Maximum rendered PNG bytes accepted for preview and retention."
  :type 'integer :group 'pichat-artifact-mermaid)
(defcustom pichat-artifact-mermaid-max-dimension 8192
  "Maximum PNG width or height accepted from the renderer."
  :type 'integer :group 'pichat-artifact-mermaid)

(cl-defstruct (pichat-artifact-mermaid--job
               (:constructor pichat-artifact-mermaid--job-create))
  docker image endpoint workspace container session buffer process stage
  cancelled created cleanup-started)

(defun pichat-artifact-mermaid--png-size (file)
  "Validate PNG header and dimensions of FILE; return its byte size."
  (unless (and (not (file-symlink-p file)) (file-regular-p file)
               (<= 24 (file-attribute-size (file-attributes file))
                   pichat-artifact-mermaid-max-bytes))
    (error "Mermaid produced no PNG or exceeded the output byte limit"))
  (let ((bytes (with-temp-buffer
                 (set-buffer-multibyte nil)
                 (insert-file-contents-literally file nil 0 24)
                 (buffer-string))))
    (unless (and (= (length bytes) 24)
                 (equal (substring bytes 0 16)
                        (unibyte-string 137 80 78 71 13 10 26 10
                                        0 0 0 13 73 72 68 82)))
      (error "Mermaid output has an invalid PNG header"))
    (let ((width 0) (height 0))
      (dotimes (i 4)
        (setq width (+ (* 256 width) (aref bytes (+ 16 i)))
              height (+ (* 256 height) (aref bytes (+ 20 i)))))
      (unless (and (<= 1 width pichat-artifact-mermaid-max-dimension)
                   (<= 1 height pichat-artifact-mermaid-max-dimension))
        (error "Mermaid PNG dimensions exceed the preview limit"))))
  (file-attribute-size (file-attributes file)))

(defun pichat-artifact-mermaid--runtime-path (file session)
  "Return a verified Pi path for local FILE, or nil for remote SESSION.
Do not publish a local temporary filename as a remote file reference."
  (unless (and session
               (eq (pichat-transport-kind (pichat-session-transport session)) 'ssh))
    (let* ((resolved (pichat-path-resolve-to-runtime
                      file (if session (pichat-session-path-context session)
                             (pichat-transport-path-context pichat-transport-local))))
           (path (plist-get resolved :path)))
      (and (or (eq (plist-get resolved :status) 'mapped)
               (not (and session
                         (cl-some (lambda (arg)
                                    (member (file-name-nondirectory arg)
                                            '("docker" "podman")))
                                  (pichat-session-rpc-command session)))))
           (stringp path) (file-name-absolute-p path)
           (not (file-remote-p path)) path))))

(defvar-local pichat-artifact-mermaid--download nil
  "The run waiting for the user to allow an image download, or nil.
A list (JOB PROCESS EVENT) of the Mermaid job and the finished Docker
availability check, whose outcome the waiting run reports.")

(defun pichat-artifact-mermaid--note (job text)
  "Show TEXT in JOB's view, or Messages if the view has closed."
  (if (buffer-live-p (pichat-artifact-mermaid--job-buffer job))
      (with-current-buffer (pichat-artifact-mermaid--job-buffer job)
        (let ((inhibit-read-only t))
          (goto-char (point-max)) (insert "\n" text "\n")))
    (message "PiChat Mermaid: %s" text)))

(defun pichat-artifact-mermaid--label (text)
  "Return Mermaid label TEXT as one line of plain text."
  (let ((text (string-trim text)))
    (when (string-match "\\`\"\\(.*\\)\"\\'" text)
      (setq text (match-string 1 text)))
    (when (string-match "\\``\\(.*\\)`\\'" text)
      (setq text (match-string 1 text)))
    (string-trim
     (replace-regexp-in-string "<br[ \t]*/?>\\|[\n\t ]+" " " text))))

(defun pichat-artifact-mermaid--statements (code)
  "Return the header and statements of Mermaid CODE.
The value is (HEADER . STATEMENTS), without front matter, comments,
directives and blank lines."
  (let ((lines (mapcar #'string-trim (split-string code "\n")))
        statements)
    ;; Skip YAML front matter.
    (when (equal (car lines) "---")
      (setq lines (cdr (member "---" (cdr lines)))))
    (dolist (line lines)
      (unless (or (string-empty-p line) (string-prefix-p "%%" line))
        (push line statements)))
    (setq statements (nreverse statements))
    (cons (car statements) (cdr statements))))

(defun pichat-artifact-mermaid--flow-node (labels)
  "Read a flowchart node at point and record its label in hash LABELS.
Return the node ID and move past the node, or return nil."
  (when (looking-at "[ \t]*\\([[:alnum:]_]+\\)")
    (let ((id (match-string 1)))
      (goto-char (match-end 0))
      (when (looking-at "[[({>][[({/\\\\]*")
        (let* ((open (match-string 0))
               (close (mapconcat
                       (lambda (char)
                         (pcase char
                           ((or ?/ ?\\) "[/\\\\]")
                           (?\[ "]") (?\( ")") (?\{ "}") (?> "]")))
                       (reverse open) ""))
               (start (match-end 0))
               (quoted (eq (char-after start) ?\")))
          (goto-char start)
          (unless (and (or (not quoted)
                           (search-forward "\"" nil t 2))
                       (re-search-forward close nil t))
            (error "Unclosed node shape"))
          (puthash id (pichat-artifact-mermaid--label
                       (buffer-substring start (match-beginning 0)))
                   labels)))
      (when (looking-at ":::[[:alnum:]_-]+")
        (goto-char (match-end 0)))
      (unless (gethash id labels) (puthash id id labels))
      id)))

(defun pichat-artifact-mermaid--flow-group (labels)
  "Read nodes joined by & at point, recording labels in hash LABELS.
Return the list of node IDs, or nil."
  (when-let* ((first (pichat-artifact-mermaid--flow-node labels)))
    (let ((ids (list first)))
      (while (looking-at "[ \t]*&")
        (goto-char (match-end 0))
        (push (or (pichat-artifact-mermaid--flow-node labels)
                  (error "Missing node after &"))
              ids))
      (nreverse ids))))

(defconst pichat-artifact-mermaid--flow-link
  (concat
   "[ \t]*\\(?:"
   ;; A -- text --> B
   "\\(?:--\\|==\\|-\\.\\)[ \t]+\\([^|\n]*?\\)[ \t]+"
   "\\(--+[->ox]?\\|==+[=>ox]?\\|\\.+-[->]?\\)"
   "\\|"
   ;; A --> B and A -->|text| B
   "\\(<?[ox]?\\(?:--+\\|==+\\|-\\.+-\\)[->ox]?\\|~~~+\\)"
   "\\(?:[ \t]*|\\([^|\n]*\\)|\\)?"
   "\\)")
  "Regexp matching a flowchart link and its optional text.")

(defun pichat-artifact-mermaid--split (line)
  "Split flowchart LINE at semicolons outside double quotes."
  (let ((start 0) (quoted nil) parts)
    (dotimes (i (length line))
      (pcase (aref line i)
        (?\" (setq quoted (not quoted)))
        (?\; (unless quoted
               (push (substring line start i) parts)
               (setq start (1+ i))))))
    (push (substring line start) parts)
    (delete "" (mapcar #'string-trim (nreverse parts)))))

(defun pichat-artifact-mermaid--flow-statement (statement labels)
  "Parse flowchart STATEMENT, recording node labels in hash LABELS.
Return (NODES . EDGES), where an edge is (FROM SYMBOL TO TEXT).  Signal
an error when STATEMENT is not a node or link statement."
  (with-temp-buffer
    (insert statement)
    (goto-char (point-min))
    (let* ((left (or (pichat-artifact-mermaid--flow-group labels)
                     (error "No node")))
           (nodes (copy-sequence left))
           edges)
      (while (looking-at pichat-artifact-mermaid--flow-link)
        (let* ((arrow (or (match-string 2) (match-string 3)))
               (text (or (match-string 1) (match-string 4)))
               (directed (string-match-p "[>ox]\\'" arrow))
               (symbol (cond ((and directed (string-prefix-p "<" arrow)) "<->")
                             (directed "->")
                             (t "--")))
               (right (progn
                        (goto-char (match-end 0))
                        (or (pichat-artifact-mermaid--flow-group labels)
                            (error "No target")))))
          (dolist (from left)
            (dolist (to right)
              (push (list from symbol to
                          (and text (pichat-artifact-mermaid--label text)))
                    edges)))
          (setq nodes (append nodes right)
                left right)))
      (skip-chars-forward " \t")
      (unless (eobp) (error "Trailing text"))
      (cons nodes (nreverse edges)))))

(defun pichat-artifact-mermaid--flow-outline (statements)
  "Return outline lines for flowchart STATEMENTS."
  (let ((labels (make-hash-table :test #'equal))
        (linked (make-hash-table :test #'equal))
        nodes edges other)
    (dolist (statement (mapcan #'pichat-artifact-mermaid--split statements))
      (cond
       ((string-match (concat "\\`subgraph[ \t]+\\(?:[[:alnum:]_]+[ \t]*"
                              "\\[\\(.*\\)\\]\\|\\(.+\\)\\)\\'")
                      statement)
        (push (format "Group: %s"
                      (pichat-artifact-mermaid--label
                       (or (match-string 1 statement)
                           (match-string 2 statement))))
              other))
       ((string-match-p
         (concat "\\`\\(?:end\\|classDef\\|class\\|style\\|linkStyle\\|"
                 "click\\|direction\\|accTitle\\|accDescr\\)\\_>")
         statement))
       (t
        (condition-case nil
            (pcase-let ((`(,new-nodes . ,new-edges)
                         (pichat-artifact-mermaid--flow-statement
                          statement labels)))
              (dolist (id new-nodes) (cl-pushnew id nodes :test #'equal))
              (dolist (edge new-edges)
                (puthash (nth 0 edge) t linked)
                (puthash (nth 2 edge) t linked)
                (push edge edges)))
          (error (push (format "Not outlined: %s" statement) other))))))
    (append
     (mapcar (pcase-lambda (`(,from ,symbol ,to ,text))
               (format "%s %s %s%s" (gethash from labels) symbol
                       (gethash to labels)
                       (if (and text (not (string-empty-p text)))
                           (format " [%s]" text) "")))
             (nreverse edges))
     (delq nil (mapcar (lambda (id)
                         (unless (gethash id linked)
                           (format "%s (no links)" (gethash id labels))))
                       (nreverse nodes)))
     (nreverse other))))

(defun pichat-artifact-mermaid--sequence-outline (statements)
  "Return outline lines for sequence diagram STATEMENTS."
  (let ((names (make-hash-table :test #'equal))
        (depth 0)
        lines)
    (cl-flet ((name (id) (let ((id (string-trim id)))
                           (gethash id names id)))
              (add (depth text)
                (push (concat (make-string (* 2 (max 0 depth)) ?\s) text) lines))
              (heading (keyword text)
                (if (string-empty-p text) keyword
                  (format "%s: %s" keyword
                          (pichat-artifact-mermaid--label text)))))
      (dolist (statement statements)
        (cond
         ((string-match "\\`\\(?:participant\\|actor\\)[ \t]+\\(.+?\\)\\(?:[ \t]+as[ \t]+\\(.+\\)\\)?\\'"
                        statement)
          (when (match-string 2 statement)
            (puthash (match-string 1 statement)
                     (pichat-artifact-mermaid--label (match-string 2 statement))
                     names)))
         ((string-match "\\`\\(?:autonumber\\|activate\\|deactivate\\|destroy\\|create\\)\\_>"
                        statement))
         ((string-match (concat "\\`\\(loop\\|alt\\|opt\\|par\\|critical\\|"
                                "break\\|rect\\|box\\)\\_>[ \t]*\\(.*\\)")
                        statement)
          (add depth (heading (match-string 1 statement) (match-string 2 statement)))
          (cl-incf depth))
         ((string-match "\\`\\(else\\|and\\|option\\)\\_>[ \t]*\\(.*\\)" statement)
          (add (1- depth)
               (heading (match-string 1 statement) (match-string 2 statement))))
         ((string-match "\\`end\\'" statement)
          (cl-decf depth))
         ((string-match "\\`[Nn]ote[ \t]+\\(left of\\|right of\\|over\\)[ \t]+\\([^:]+\\):[ \t]*\\(.*\\)\\'"
                        statement)
          (pcase-let ((`(,place ,ids ,text)
                       (mapcar (lambda (n) (match-string n statement)) '(1 2 3))))
            (add depth (format "Note %s %s: %s" place
                               (mapconcat #'name (split-string ids ",") ", ")
                               (pichat-artifact-mermaid--label text)))))
         ((string-match (concat "\\`\\([^-<>:]+?\\)[ \t]*"
                                "\\(<<--?>>\\|--?>>\\|--?>\\|--?x\\|--?)\\)"
                                "[ \t]*[-+]?\\([^:]+?\\)[ \t]*:[ \t]*\\(.*\\)\\'")
                        statement)
          (pcase-let ((`(,from ,arrow ,to ,text)
                       (mapcar (lambda (n) (match-string n statement)) '(1 2 3 4))))
            (add depth (format "%s %s %s: %s" (name from)
                               (if (string-prefix-p "--" arrow) "-->" "->")
                               (name to) (pichat-artifact-mermaid--label text)))))
         (t (add depth (format "Not outlined: %s" statement))))))
    (nreverse lines)))

(defun pichat-artifact-mermaid-outline (code)
  "Return a plain-text outline of Mermaid CODE, or nil.
Flowcharts list their links between node labels; sequence diagrams list
their messages, notes and blocks.  Other diagram types return nil.
Statements the outline cannot read are listed as they are.  The outline
needs no renderer, so it also serves where images cannot be shown."
  (pcase-let* ((`(,header . ,statements)
                (pichat-artifact-mermaid--statements (or code "")))
               (type (and header (car (split-string header))))
               (lines (pcase type
                        ((or "graph" "flowchart")
                         (pichat-artifact-mermaid--flow-outline statements))
                        ("sequenceDiagram"
                         (pichat-artifact-mermaid--sequence-outline statements)))))
    (when (and type (member type '("graph" "flowchart" "sequenceDiagram")))
      (concat (format "Diagram as text (%s):\n" type)
              (if lines
                  (mapconcat (lambda (line) (concat "  " line)) lines "\n")
                "  (empty)")))))

(defun pichat-artifact-mermaid--collect (job)
  "Retain JOB's validated local output; remove an unsuccessful publication."
  (let ((output (expand-file-name "output.png"
                                  (pichat-artifact-mermaid--job-workspace job)))
        retained committed)
    (pichat-artifact-mermaid--png-size output)
    (unwind-protect
        (progn
          (setq retained (make-temp-file "pichat-mermaid-output-" nil ".png"))
          (copy-file output retained t)
          (set-file-modes retained #o600)
          (pichat-artifact-mermaid--png-size retained)
          (setq pichat-artifact-runner--artifact-file retained
                pichat-artifact-runner--artifact-runtime-path
                (pichat-artifact-mermaid--runtime-path
                 retained (pichat-artifact-mermaid--job-session job))
                committed t)
          (pichat-artifact-mermaid--note job (format "PNG (retained locally): %s" retained))
          (condition-case err
              (if (display-images-p)
                  (let ((inhibit-read-only t))
                    (goto-char (point-max))
                    (insert-image (create-image retained 'png nil
                                                :max-width 900 :max-height 900)
                                  "[PNG diagram]")
                    (insert "\n"))
                (pichat-artifact-mermaid--note
                 job "This Emacs cannot show images; read the diagram as text below."))
            (error (pichat-artifact-mermaid--note
                    job (format "PNG preview unavailable: %s" (error-message-string err)))))
          (pichat-artifact-mermaid--note
           job (or (pichat-artifact-mermaid-outline pichat-artifact-runner--code)
                   "No text outline for this diagram type; the submitted source above is its text form.")))
      (when (and retained (not committed)) (delete-file retained)))))

(defun pichat-artifact-mermaid--cleanup (job)
  "Asynchronously remove JOB's owned container, then its disposable workspace.
Creating a container is allowed to settle before removal, preventing a late
create from racing a successful removal of a not-yet-existing container."
  (unless (pichat-artifact-mermaid--job-cleanup-started job)
    (setf (pichat-artifact-mermaid--job-cleanup-started job) t)
    (let* ((workspace (pichat-artifact-mermaid--job-workspace job))
           (container (pichat-artifact-mermaid--job-container job))
           (default-directory temporary-file-directory)
           (buffer (generate-new-buffer " *PiChat Mermaid cleanup*"))
           process timer)
      (condition-case err
          (progn
            (setq process
                  (make-process
                   :name "pichat-mermaid-cleanup" :buffer buffer
                   :command (append (list (pichat-artifact-mermaid--job-docker job))
                                    (when (pichat-artifact-mermaid--job-endpoint job)
                                      (list "--host" (pichat-artifact-mermaid--job-endpoint job)))
                                    (list "rm" "--force" container))
                   :connection-type 'pipe :noquery t
                   :sentinel
                   (lambda (proc _event)
                     (when (memq (process-status proc) '(exit signal))
                       (when timer (cancel-timer timer))
                       (unwind-protect
                           (if (or (and (eq (process-status proc) 'exit)
                                        (= 0 (process-exit-status proc)))
                                   (and (not (pichat-artifact-mermaid--job-created job))
                                        (with-current-buffer buffer
                                          (string-match-p "No such container" (buffer-string)))))
                               (condition-case failure
                                   (delete-directory workspace t)
                                 (error (pichat-artifact-mermaid--note
                                         job (error-message-string failure))))
                             (pichat-artifact-mermaid--note
                              job (format "Cleanup unconfirmed: container %s; workspace %s. Remove manually."
                                          container workspace)))
                         (kill-buffer buffer))))))
            (setq timer (run-at-time 15 nil
                                     (lambda ()
                                       (when (process-live-p process)
                                         (delete-process process))))))
        (error (kill-buffer buffer)
               (pichat-artifact-mermaid--note
                job (format "Cleanup failed for %s (%s): %s"
                            container workspace (error-message-string err))))))))

(defun pichat-artifact-mermaid--stop (job)
  "Cancel JOB; wait for an outstanding create before removing its container."
  (setf (pichat-artifact-mermaid--job-cancelled job) t)
  (let ((process (pichat-artifact-mermaid--job-process job)))
    (if (and (eq (pichat-artifact-mermaid--job-stage job) 'create)
             (process-live-p process))
        ;; Keep the client alive to observe creation's definitive outcome.
        ;; If Docker is unresponsive, report uncertainty instead of pretending
        ;; a single `rm' closes the create/remove race.
        (run-at-time
         15 nil
         (lambda ()
           (when (process-live-p process)
             (set-process-sentinel process #'ignore)
             (delete-process process)
             (pichat-artifact-mermaid--note
              job (format "Creation cancellation unconfirmed: container %s; workspace %s. Inspect Docker manually."
                          (pichat-artifact-mermaid--job-container job)
                          (pichat-artifact-mermaid--job-workspace job))))))
      (when (process-live-p process)
        (set-process-sentinel process #'ignore)
        (delete-process process))
      (pichat-artifact-mermaid--cleanup job))))

(defun pichat-artifact-mermaid--timeout (job _process)
  "Mark JOB timed out and cancel its current stage."
  (when (buffer-live-p (pichat-artifact-mermaid--job-buffer job))
    (with-current-buffer (pichat-artifact-mermaid--job-buffer job)
      (setq pichat-artifact-runner--status 'timeout
            pichat-artifact-runner--terminal-reason 'timeout)
      (pichat-artifact-mermaid--note job "Timed out")
      (pichat-artifact-mermaid--stop job)
      (pichat-artifact-runner--publish))))

(defun pichat-artifact-mermaid--stage (job stage args)
  "Start asynchronous Docker STAGE with ARGS for JOB."
  (with-current-buffer (pichat-artifact-mermaid--job-buffer job)
    (when (timerp pichat-artifact-runner--timer)
      (cancel-timer pichat-artifact-runner--timer))
    (setf (pichat-artifact-mermaid--job-stage job) stage)
    (pichat-artifact-mermaid--note job (format "Docker stage: %s" stage))
    (setq pichat-artifact-runner--process
          (make-process
           :name "pichat-mermaid" :buffer (current-buffer)
           :command (append (list (pichat-artifact-mermaid--job-docker job)
                                  "--host" (pichat-artifact-mermaid--job-endpoint job))
                            args)
           :connection-type 'pipe :noquery t :coding 'utf-8-unix
           :filter #'pichat-artifact-runner--filter
           :sentinel (lambda (proc event) (pichat-artifact-mermaid--sentinel job proc event))))
    (setf (pichat-artifact-mermaid--job-process job) pichat-artifact-runner--process)
    (setq pichat-artifact-runner--timer
          (run-at-time (if (eq stage 'pull) 300 pichat-artifact-runner-timeout)
                       nil #'pichat-artifact-mermaid--timeout
                       job pichat-artifact-runner--process))))

(defun pichat-artifact-mermaid--create (job)
  "Create JOB's container without starting it, so cancellation has an owner."
  (pichat-artifact-mermaid--stage
   job 'create
   (list "create" "--name" (pichat-artifact-mermaid--job-container job)
         "--pull=never" "--network=none" "--cpus=1" "--memory=512m" "--pids-limit=128"
         "--user" (format "%s:%s" (user-uid) (group-gid))
         "--mount" (format "type=bind,src=%s,dst=/data"
                           (pichat-artifact-mermaid--job-workspace job))
         (pichat-artifact-mermaid--job-image job)
         "-i" "/data/input.mmd" "-o" "/data/output.png" "-c" "/data/config.json")))

(defun pichat-artifact-mermaid--sentinel (job process event)
  "Advance JOB on terminal PROCESS EVENT, or clean up cancelled creation."
  (when (memq (process-status process) '(exit signal))
    (setf (pichat-artifact-mermaid--job-process job) process)
    (if (or (pichat-artifact-mermaid--job-cancelled job)
            (not (buffer-live-p (process-buffer process))))
        (pichat-artifact-mermaid--cleanup job)
      (with-current-buffer (process-buffer process)
        (setf (pichat-artifact-mermaid--job-buffer job) (current-buffer))
        (when (timerp pichat-artifact-runner--timer)
          (cancel-timer pichat-artifact-runner--timer))
        (let ((success (and (eq (process-status process) 'exit)
                            (= 0 (process-exit-status process)))))
          (condition-case err
              (pcase (pichat-artifact-mermaid--job-stage job)
                ('context
                 (unless (and success
                              (string-prefix-p "unix://"
                                               (string-trim pichat-artifact-runner--captured-output)))
                   (error "Mermaid requires a local Docker daemon (Unix socket)"))
                 (setf (pichat-artifact-mermaid--job-endpoint job)
                       (string-trim pichat-artifact-runner--captured-output))
                 (pichat-artifact-mermaid--stage job 'inspect
                                               (list "image" "inspect" "--format" "{{.Id}}"
                                                     (pichat-artifact-mermaid--job-image job))))
                ('inspect
                 (if success (pichat-artifact-mermaid--create job)
                   ;; Distinguish an absent image from daemon/permission failures.
                   (pichat-artifact-mermaid--stage job 'availability
                                                 '("info" "--format" "{{.ID}}"))))
                ('availability
                 (unless success (error "Docker daemon unavailable; see diagnostics"))
                 (pichat-artifact-mermaid--offer-download job process event))
                ('pull
                 (unless success (error "Image download failed; see diagnostics"))
                 (pichat-artifact-mermaid--create job))
                ('create
                 (unless success (error "Container creation failed; see diagnostics"))
                 (setf (pichat-artifact-mermaid--job-created job) t)
                 (pichat-artifact-mermaid--stage job 'render
                                               (list "start" "--attach"
                                                     (pichat-artifact-mermaid--job-container job))))
                ('render (pichat-artifact-runner--finish process event)))
            ((error quit)
             (pichat-artifact-mermaid--fail
              job process event (error-message-string err)))))))))

(defun pichat-artifact-mermaid--offer-download (job process event)
  "Wait in JOB's view for the user to allow downloading the missing image.
PROCESS and EVENT are the finished availability check.  Nothing runs and
no timeout applies while the run waits."
  (setq pichat-artifact-mermaid--download (list job process event))
  (let ((inhibit-read-only t))
    (goto-char (point-max))
    (insert (format "\nImage %s is not on this machine.\n"
                    (pichat-artifact-mermaid--job-image job))
            (substitute-command-keys
             "Press \\<pichat-artifact-runner-result-mode-map>\
\\[pichat-artifact-mermaid-download-image] or "))
    (insert-text-button "Download image"
                        'action (lambda (_button)
                                  (pichat-artifact-mermaid-download-image))
                        'follow-link t
                        'help-echo "Download the Mermaid image and render")
    (insert " to download it and render; quit to discard the run.\n")))

(defun pichat-artifact-mermaid-download-image ()
  "Download the missing Mermaid image for this result view, then render.
Ask first; declining ends the run without rendering."
  (interactive)
  (pcase-let ((`(,job ,process ,event) pichat-artifact-mermaid--download))
    (unless (and job (eq (pichat-artifact-mermaid--job-stage job) 'availability)
                 (not (pichat-artifact-mermaid--job-cancelled job)))
      (user-error "No Mermaid image download is waiting in this view"))
    ;; Quitting the question keeps the offer, so the user can answer later.
    (let ((consent (yes-or-no-p
                    (format "Pull image %s? "
                            (pichat-artifact-mermaid--job-image job)))))
      (setq pichat-artifact-mermaid--download nil)
      (if consent
          (pichat-artifact-mermaid--stage
           job 'pull (list "pull" (pichat-artifact-mermaid--job-image job)))
        (pichat-artifact-mermaid--fail
         job process event "Image download declined; nothing rendered")))))

(defun pichat-artifact-mermaid--fail (job process event message)
  "End JOB with error MESSAGE after its finished PROCESS and EVENT."
  (with-current-buffer (pichat-artifact-mermaid--job-buffer job)
    (setq pichat-artifact-runner--result-error message)
    ;; Prevent a successful preflight from collecting a nonexistent PNG.
    (setq pichat-artifact-runner--plan
          (plist-put pichat-artifact-runner--plan :finish nil))
    (pichat-artifact-runner--finish process event)))

(defun pichat-artifact-mermaid--run (code _directory session _spec)
  "Render CODE locally, independently of SESSION's execution host."
  (when (and (getenv "DOCKER_HOST") (not (string-empty-p (getenv "DOCKER_HOST"))))
    (user-error "Mermaid requires a local Docker context; unset DOCKER_HOST"))
  (let* ((default-directory (file-name-as-directory temporary-file-directory))
         (docker (or (executable-find "docker") (user-error "Local Docker is not installed")))
         (workspace (make-temp-file "pichat-mermaid-" t))
         (job (pichat-artifact-mermaid--job-create
               :docker docker :image pichat-artifact-mermaid-image
               :workspace workspace :container (file-name-nondirectory workspace)
               :session session :stage 'context)))
    (condition-case err
        (progn
          (set-file-modes workspace #o700)
          (dolist (entry `(("input.mmd" . ,code)
                           ("config.json" . "{\"securityLevel\":\"strict\",\"maxTextSize\":50000}")))
            (let ((file (expand-file-name (car entry) workspace)))
              (with-temp-file file (insert (cdr entry)))
              (set-file-modes file #o600)))
          (let ((view
                 (pichat-artifact-runner--run-process
                  code default-directory default-directory pichat-transport-local
                  session '(mermaid)
                  (list :executable docker :label "Mermaid (local Docker)"
                        :args '("context" "inspect" "--format" "{{.Endpoints.docker.Host}}")
                        :sentinel (lambda (proc event)
                                    (pichat-artifact-mermaid--sentinel job proc event))
                        :timeout (lambda (proc) (pichat-artifact-mermaid--timeout job proc))
                        :stop (lambda () (pichat-artifact-mermaid--stop job))
                        :finish (lambda () (pichat-artifact-mermaid--collect job))))))
            (setf (pichat-artifact-mermaid--job-buffer job) view
                  (pichat-artifact-mermaid--job-process job)
                  (buffer-local-value 'pichat-artifact-runner--process view))
            view))
      ((error quit)
       (delete-directory workspace t)
       (signal (car err) (cdr err))))))

(provide 'pichat-artifact-mermaid)
;;; pichat-artifact-mermaid.el ends here
