;;; pichat-test-support.el --- Test helpers for PiChat -*- lexical-binding: t; -*-

;;; Commentary:

;; Shared helpers for PiChat ERT tests.  Keep behavior expectations in tests;
;; this file should only contain mechanics.

;;; Code:

(require 'cl-lib)
(require 'ert)
(require 'subr-x)
(require 'pichat)

(defmacro pichat-test-with-display-category (category &rest body)
  "Run BODY and check that CATEGORY matched the displayed destination.
CATEGORY is a window display category.  BODY must leave its destination
in the selected window."
  (declare (indent 1) (debug (form body)))
  (let ((matched (make-symbol "matched")))
    `(let* ((,matched nil)
            (display-buffer-alist
             (cons (list (cons 'category ,category)
                         (lambda (buffer _alist) (push buffer ,matched) nil))
                   display-buffer-alist)))
       (prog1 (progn ,@body)
         (should (memq (window-buffer (selected-window)) ,matched))))))

;; Tools list

(defmacro pichat-test-with-tool-picker (state &rest body)
  "Run BODY in a Tools list buffer owning picker STATE.
No discovery starts.  The buffer is killed afterwards without calling
STATE's callback."
  (declare (indent 1) (debug (form body)))
  (let ((buffer (make-symbol "buffer")))
    `(let ((,buffer (pichat-tool-picker--setup ,state)))
       (unwind-protect
           (with-current-buffer ,buffer ,@body)
         (when (buffer-live-p ,buffer)
           (with-current-buffer ,buffer (pichat-tool-picker--take-callback))
           (kill-buffer ,buffer))))))

(defun pichat-test-tool-picker-goto (id)
  "Move point to the Tools list row ID, failing the test without one."
  (goto-char (point-min))
  (while (and (not (eobp)) (not (equal id (tabulated-list-get-id))))
    (forward-line 1))
  (should (equal id (tabulated-list-get-id))))

(defun pichat-test-tool-picker-mark (id &optional operation)
  "Run OPERATION, `mark' by default, `unmark' or `toggle', on row ID."
  (pichat-test-tool-picker-goto id)
  (pcase (or operation 'mark)
    ('mark (pichat-marked-list-mark))
    ('unmark (pichat-marked-list-unmark))
    ('toggle (pichat-marked-list-toggle))))

(defun pichat-test-tool-picker-line (id)
  "Return the text of the Tools list row ID, without trailing spaces."
  (save-excursion
    (pichat-test-tool-picker-goto id)
    (string-trim-right
     (buffer-substring-no-properties (line-beginning-position) (line-end-position)))))

(defmacro pichat-test-with-launch-transient (context arguments &rest body)
  "Run BODY with the launcher transient initialized for CONTEXT and ARGUMENTS."
  (declare (indent 2) (debug t))
  `(let* ((transient--prefix
           (transient--init-prefix
            'pichat-launch
            (list :draft (pichat--launcher-draft-create
                          :context ,context :arguments ,arguments))))
          (transient--layout (transient--init-suffixes 'pichat-launch))
          (transient--suffixes (transient--flatten-suffixes transient--layout)))
     ,@body))

(defun pichat-test-launch-preset-command ()
  "Invoke the launcher preset infix without displaying the menu."
  (cl-letf (((symbol-function 'transient--show) #'ignore))
    (let ((this-command 'pichat-launch-preset))
      (call-interactively #'pichat-launch-preset))))

(defvar pichat-test-include-integration nil
  "When non-nil, load and run real Pi integration tests.")

(defvar pichat-test-pi-executable "pi"
  "Pi executable used by integration tests.")

(defvar pichat-test-timeout 10
  "Default timeout in seconds for asynchronous test waits.")

(defvar pichat-test-keep-temp-dirs nil
  "When non-nil, do not delete integration test temp directories.")

(defconst pichat-test-directory
  (file-name-directory (or load-file-name buffer-file-name))
  "Directory containing PiChat tests.")

(defconst pichat-test-pichat-directory
  (file-name-directory (directory-file-name pichat-test-directory))
  "Directory containing PiChat source files.")

(defconst pichat-test-fixture-directory
  (expand-file-name "fixtures/" pichat-test-directory)
  "Directory containing sanitized PiChat test fixtures.")

(defun pichat-test-eval-in-fresh-emacs (form)
  "Evaluate FORM in a fresh batch Emacs with this suite's dependency paths.
Assert successful exit, reporting child output on failure.  No loaded features
or user configuration are inherited."
  (with-temp-buffer
    (let ((status
           (apply #'call-process
                  (expand-file-name invocation-name invocation-directory)
                  nil (current-buffer) nil "-Q" "--batch"
                  (append
                   (cl-loop for directory in load-path
                            when (and directory (file-directory-p directory))
                            append (list "-L" directory))
                   (list "--eval"
                         (prin1-to-string
                          `(progn (require 'ert) (require 'cl-lib) ,form)))))))
      (ert-info ((buffer-string))
        (should (equal status 0))))))

(defun pichat-test-read-json-fixture (name)
  "Read sanitized JSON fixture NAME as plists and lists."
  (with-temp-buffer
    (insert-file-contents (expand-file-name name pichat-test-fixture-directory))
    (json-parse-buffer :object-type 'plist
                       :array-type 'list
                       :null-object nil
                       :false-object :json-false)))

(defun pichat-test--canonical-fixture-transcript ()
  "Return canonical transcript built from the sanitized session fixture."
  (let* ((fixture (pichat-test-read-json-fixture "canonical-session.json"))
         (cache (pichat-pi-entry-cache-full
                 (plist-get fixture :sessionId)
                 (plist-get fixture :sessionFile)
                 (plist-get fixture :entries)
                 (plist-get fixture :leafId))))
    (pichat-pi-build-canonical-transcript cache)))

(defun pichat-test--rpc-get-entries-callback (since callback)
  "Return callback from a shorthand or explicit get-entries call."
  (if (functionp since) since callback))

(defconst pichat-test-repository-directory
  (file-name-directory (directory-file-name pichat-test-pichat-directory))
  "Repository root directory.")

(defconst pichat-test-fake-provider-extension
  (expand-file-name "fixtures/fake-provider.ts" pichat-test-directory)
  "Fake provider extension fixture path.")

(defconst pichat-test-bridge-extension
  (expand-file-name "bridge/pichat-bridge.ts" pichat-test-pichat-directory)
  "Real PiChat bridge extension path.")

(defconst pichat-test-rpc-extension
  (expand-file-name "fixtures/rpc-test-extension.ts" pichat-test-directory)
  "Generic RPC extension fixture path.")

(defconst pichat-test-waiting-guard-extension
  (expand-file-name "fixtures/waiting-guard-extension.ts" pichat-test-directory)
  "Fixture asking a long question before every tool call, which it blocks.")

(defconst pichat-test-mutation-timing-extension
  (expand-file-name "fixtures/mutation-timing-extension.ts"
                    pichat-test-directory)
  "Real-Pi file-mutation timing fixture path.")

(defconst pichat-test-session-cancellation-extension
  (expand-file-name "fixtures/session-cancellation-extension.ts"
                    pichat-test-directory)
  "Real-Pi fork and switch cancellation fixture path.")

(defconst pichat-test-archive-extension
  (expand-file-name "fixtures/archive-package/extensions/archive.ts"
                    pichat-test-directory)
  "Standard-path archive capability integration fixture.")

(defconst pichat-test-archive-custom-extension
  (expand-file-name "fixtures/archive-package/extensions/archive-custom.ts"
                    pichat-test-directory)
  "Custom-path archive fixture which exposes no query marker.")

(defun pichat-test--hash-table-keys (table)
  "Return keys from hash TABLE."
  (let (keys)
    (maphash (lambda (key _value) (push key keys)) table)
    (nreverse keys)))

(defun pichat-test-reset-globals ()
  "Reset mutable PiChat global state between tests."
  (when-let* ((manager (get-buffer "*pi Sessions*")))
    (kill-buffer manager))
  (when-let* ((preview (get-buffer "*pi Runtime Preview*")))
    (kill-buffer preview))
  (setq pichat-current-session nil)
  (when (boundp 'pichat--manual-session-counter)
    (setq pichat--manual-session-counter 0))
  (when (boundp 'pichat--sessions-by-scope)
    (setq pichat--sessions-by-scope (make-hash-table :test #'equal)))
  (when (boundp 'pichat--preference-revisions)
    (setq pichat--preference-revisions (make-hash-table :test #'equal)))
  (when (boundp 'pichat--sessions-by-id)
    (setq pichat--sessions-by-id (make-hash-table :test #'equal)))
  (when (boundp 'pichat--session-order)
    (setq pichat--session-order nil))
  (when (boundp 'pichat-session--runtime-counter)
    (setq pichat-session--runtime-counter 0))
  (setq pichat-session-manager--aliases (make-hash-table :test #'equal)
        pichat-session-manager--reserved-aliases (make-hash-table :test #'equal))
  (when (boundp 'pichat--global-handlers)
    (setq pichat--global-handlers (make-hash-table :test #'eq)))
  (when (boundp 'pichat-tools-registry)
    (setq pichat-tools-registry (make-hash-table :test #'equal)))
  (when (boundp 'pichat-tools--deferrals)
    (setq pichat-tools--deferrals nil
          pichat-tools--unreleased nil))
  (when (boundp 'pichat-approval-rules)
    (setq pichat-approval-rules nil))
  (when (fboundp 'pichat-archive-reset)
    (pichat-archive-reset))
  (when (boundp 'pichat-sessions--summary-cache)
    (setq pichat-sessions--summary-cache (make-hash-table :test #'equal))))

(defmacro pichat-test-with-clean-state (&rest body)
  "Run BODY with PiChat globals reset before and after."
  (declare (indent 0) (debug t))
  `(unwind-protect
       (progn
         (pichat-test-reset-globals)
         ,@body)
     (pichat-test-reset-globals)))

(defmacro pichat-test-with-temp-dir (var &rest body)
  "Bind VAR to a fresh temporary directory while running BODY."
  (declare (indent 1) (debug (symbolp body)))
  `(let ((,var (file-name-as-directory (make-temp-file "pichat-test-" t))))
     (unwind-protect
         (progn ,@body)
       (unless pichat-test-keep-temp-dirs
         (ignore-errors (delete-directory ,var t))))))

(defun pichat-test-jj--bytes (file bytes)
  "Write unibyte BYTES to FILE, creating its directory."
  (make-directory (file-name-directory file) t)
  (let ((coding-system-for-write 'no-conversion))
    (write-region bytes nil file nil 'silent)))

(defun pichat-test-jj--field (number value)
  "Return protocol buffer field NUMBER holding string or bytes VALUE."
  (let* ((bytes (if (multibyte-string-p value) (encode-coding-string value 'utf-8) value))
         (length (length bytes))
         (varint nil))
    (while (progn (push (logior (logand length #x7f) (if (> length #x7f) #x80 0)) varint)
                  (setq length (ash length -7))
                  (> length 0)))
    (concat (unibyte-string (logior (ash number 3) 2))
            (apply #'unibyte-string (nreverse varint))
            bytes)))

(defun pichat-test-jj--random-bytes (count)
  "Return COUNT random bytes."
  (apply #'unibyte-string (cl-loop repeat count collect (random 256))))

(defun pichat-test-jj--hex (bytes)
  "Return BYTES as lowercase hexadecimal."
  (mapconcat (lambda (byte) (format "%02x" byte)) bytes ""))

(defun pichat-test-jj-write-view (repository workspaces)
  "Make WORKSPACES the workspaces of jj REPOSITORY's single current operation.
REPOSITORY is a repository directory (`.jj/repo' of the default
workspace); WORKSPACES a list of (NAME . ROOT).  Write a new operation
and view and the workspace store as jj does, and remember WORKSPACES for
later fixtures."
  (let* ((view-id (pichat-test-jj--random-bytes 64))
         (operation-id (pichat-test-jj--random-bytes 64))
         (heads (expand-file-name "op_heads/heads/" repository)))
    (when (file-directory-p heads)
      (dolist (head (directory-files heads t "\\`[0-9a-f]+\\'"))
        (delete-file head)))
    (pichat-test-jj--bytes (expand-file-name (pichat-test-jj--hex operation-id) heads) "")
    (pichat-test-jj--bytes
     (expand-file-name (pichat-test-jj--hex operation-id)
                       (expand-file-name "op_store/operations/" repository))
     (pichat-test-jj--field 1 view-id))
    (pichat-test-jj--bytes
     (expand-file-name (pichat-test-jj--hex view-id)
                       (expand-file-name "op_store/views/" repository))
     (apply #'concat
            (pichat-test-jj--field 1 (pichat-test-jj--random-bytes 20))
            (mapcar (lambda (workspace)
                      (pichat-test-jj--field
                       8 (concat (pichat-test-jj--field 1 (car workspace))
                                 (pichat-test-jj--field 2 (pichat-test-jj--random-bytes 20)))))
                    workspaces)))
    (pichat-test-jj--bytes
     (expand-file-name "workspace_store/index" repository)
     (apply #'concat
            (mapcar (lambda (workspace)
                      (pichat-test-jj--field
                       1 (concat (pichat-test-jj--field 1 (car workspace))
                                 (pichat-test-jj--field
                                  2 (file-relative-name (cdr workspace) repository)))))
                    workspaces)))
    (with-temp-file (expand-file-name "pichat-test-workspaces" repository)
      (prin1 workspaces (current-buffer)))))

(defun pichat-test-jj--workspaces (repository)
  "Return the (NAME . ROOT) workspaces fixtures recorded for REPOSITORY."
  (with-temp-buffer
    (insert-file-contents (expand-file-name "pichat-test-workspaces" repository))
    (read (current-buffer))))

(defun pichat-test-jj--working-copy (directory name)
  "Write the local working copy of jj workspace NAME in DIRECTORY's `.jj'."
  (let ((dot (expand-file-name ".jj/working_copy/" directory)))
    (pichat-test-jj--bytes (expand-file-name "type" dot) "local")
    (pichat-test-jj--bytes (expand-file-name "tree_state" dot) "")
    (pichat-test-jj--bytes (expand-file-name "checkout" dot)
                           (concat (pichat-test-jj--field 2 (pichat-test-jj--random-bytes 64))
                                   (pichat-test-jj--field 3 name)))))

(defun pichat-test-jj-repository (directory)
  "Make DIRECTORY the default workspace of a jj repository; return its true name.
Write the metadata jj keeps there, without running jj: a `.jj' directory
holding the repository (store, operation store and workspace store) and
the working copy of workspace \"default\"."
  (let ((repository (expand-file-name ".jj/repo/" directory)))
    (pichat-test-jj--bytes (expand-file-name "store/type" repository) "git")
    (pichat-test-jj--bytes (expand-file-name "op_store/type" repository) "simple_op_store")
    (pichat-test-jj--bytes (expand-file-name "op_heads/type" repository)
                           "simple_op_heads_store")
    (pichat-test-jj--bytes (expand-file-name "workspace_store/type" repository)
                           "simple_workspace_store")
    (pichat-test-jj--working-copy directory "default")
    (let ((root (file-name-as-directory (file-truename directory))))
      (pichat-test-jj-write-view repository (list (cons "default" root)))
      root)))

(defun pichat-test-jj-workspace (repository directory &optional name)
  "Make DIRECTORY another jj workspace of REPOSITORY; return its true name.
REPOSITORY is a directory from `pichat-test-jj-repository'.  NAME is the
workspace name, by default DIRECTORY's own.  As jj does, DIRECTORY's
`.jj/repo' file names the repository relative to its `.jj', and the
repository's current view and workspace store list the workspace."
  (let ((store (expand-file-name ".jj/repo/" repository))
        (name (or name (file-name-nondirectory (directory-file-name directory)))))
    (pichat-test-jj--working-copy directory name)
    (with-temp-file (expand-file-name ".jj/repo" directory)
      (insert (file-relative-name store (expand-file-name ".jj/" directory))))
    (let ((root (file-name-as-directory (file-truename directory))))
      (pichat-test-jj-write-view
       store (append (pichat-test-jj--workspaces store) (list (cons name root))))
      root)))

(defun pichat-test-jj (directory &rest arguments)
  "Run the real jj with ARGUMENTS in DIRECTORY; return its output.
Use an empty configuration, never the user's.  Signal an error when jj
fails."
  (let* ((process-environment (append (list "JJ_CONFIG=/dev/null" "JJ_USER=Test"
                                            "JJ_EMAIL=test@example.invalid")
                                      process-environment))
         (default-directory (file-name-as-directory directory)))
    (with-temp-buffer
      (unless (eql 0 (apply #'call-process "jj" nil t nil arguments))
        (error "jj %S failed: %s" arguments (buffer-string)))
      (buffer-string))))

(defconst pichat-test-vcs-environment
  '("JJ_CONFIG=/dev/null" "JJ_USER=Test" "JJ_EMAIL=test@example.invalid"
    "GIT_CONFIG_GLOBAL=/dev/null" "GIT_CONFIG_NOSYSTEM=1"
    "GIT_AUTHOR_NAME=Test" "GIT_AUTHOR_EMAIL=test@example.invalid"
    "GIT_COMMITTER_NAME=Test" "GIT_COMMITTER_EMAIL=test@example.invalid")
  "Environment that keeps jj and Git away from the user's configuration.")

(defmacro pichat-test-with-vcs-environment (&rest body)
  "Run BODY with jj and Git using empty configurations, never the user's."
  (declare (indent 0) (debug t))
  `(let ((process-environment (append pichat-test-vcs-environment process-environment)))
     ,@body))

(defun pichat-test-git (directory &rest arguments)
  "Run the real Git with ARGUMENTS in DIRECTORY; return its output.
Use an empty configuration, never the user's.  Signal an error when Git
fails."
  (pichat-test-with-vcs-environment
    (let ((default-directory (file-name-as-directory directory)))
      (with-temp-buffer
        (unless (eql 0 (apply #'call-process "git" nil t nil arguments))
          (error "git %S failed: %s" arguments (buffer-string)))
        (buffer-string)))))

(defun pichat-test-write-file (directory file contents)
  "Write CONTENTS to FILE under DIRECTORY, creating its directory."
  (let ((file (expand-file-name file directory))
        (coding-system-for-write 'utf-8-unix))
    (make-directory (file-name-directory file) t)
    (write-region contents nil file nil 'silent)))

(defun pichat-test--make-unit-process (session)
  "Return a live inert process associated with SESSION."
  (let ((proc (make-process :name "pichat-test-unit-rpc"
                            :buffer (generate-new-buffer " *pichat-test-unit-rpc*")
                            :command (list "sh" "-c" "cat >/dev/null")
                            :connection-type 'pipe
                            :sentinel #'pichat-rpc--process-sentinel
                            :noquery t)))
    (set-process-query-on-exit-flag proc nil)
    (process-put proc 'pichat-session session)
    (setf (pichat-session-process session) proc)
    proc))

(defun pichat-test-select-emacs-tools (session &rest names)
  "Capture exact Emacs-defined tool NAMES as SESSION's startup selection."
  (setf (pichat-session-tool-selection session)
        (list :builtins nil :mcp nil :names nil :emacs (sort (copy-sequence names) #'string<)))
  session)

(cl-defmacro pichat-test-with-unit-session ((session-var &optional process-var) &rest body)
  "Create an isolated SESSION-VAR for unit tests.
When PROCESS-VAR is non-nil, also create a live inert process."
  (declare (indent 1))
  `(pichat-test-with-clean-state
     (let* ((,session-var (pichat-session-make :cwd default-directory))
            ,@(when process-var
                `((,process-var (pichat-test--make-unit-process ,session-var)))))
       ,(if process-var
            `(unwind-protect
                 (progn ,@body)
               (when (process-live-p ,process-var)
                 (delete-process ,process-var))
               (when-let* ((buf (process-buffer ,process-var)))
                 (when (buffer-live-p buf) (kill-buffer buf))))
          `(progn ,@body)))))

(defun pichat-test-wait-until (predicate &optional timeout description)
  "Wait until PREDICATE returns non-nil or TIMEOUT elapses.
DESCRIPTION is included in timeout failures."
  (let* ((deadline (+ (float-time) (or timeout pichat-test-timeout)))
         value)
    (while (and (not (setq value (funcall predicate)))
                (< (float-time) deadline))
      (accept-process-output nil 0.02))
    (unless value
      (ert-fail (format "Timed out waiting for %s" (or description "condition"))))
    value))

(defun pichat-test-recent-rpc-events (session &optional count)
  "Return recent raw RPC events for SESSION."
  (let ((events (reverse (or (pichat-session-event-log session) nil))))
    (if count (last events (min count (length events))) events)))

(defun pichat-test-count-raw-events (session type)
  "Return the number of raw RPC events of TYPE in SESSION."
  (cl-count-if (lambda (event) (equal (plist-get event :type) type))
               (or (pichat-session-event-log session) nil)))

(defun pichat-test-wait-for-raw-event (session type &optional timeout after-count)
  "Wait for raw RPC event TYPE in SESSION and return it.
When AFTER-COUNT is non-nil, wait until more than AFTER-COUNT matching events
have been seen."
  (pichat-test-wait-until
   (lambda ()
     (let ((seen 0)
           found)
       (dolist (event (pichat-test-recent-rpc-events session))
         (when (equal (plist-get event :type) type)
           (cl-incf seen)
           (when (> seen (or after-count 0))
             (setq found event))))
       found))
   timeout
   (format "raw event %s after %S; recent events=%S pending=%S remainder=%S state=%S"
           type after-count
           (pichat-test-recent-rpc-events session 10)
           (pichat-test--hash-table-keys (pichat-session-pending-responses session))
           (pichat-session-rpc-receive-buffer session)
           (pichat-session-state session))))

(defun pichat-test-rpc-call (session type &optional payload timeout)
  "Send TYPE/PAYLOAD to SESSION and wait for the RPC response."
  (let (result)
    (pichat-rpc-send
     session type payload
     (lambda (response _session)
       (setq result (list :ok response)))
     (lambda (response _session)
       (setq result (list :error response))))
    (pichat-test-wait-until
     (lambda () result)
     timeout
     (format "RPC response for %s; recent events=%S pending=%S remainder=%S state=%S"
             type
             (pichat-test-recent-rpc-events session 10)
             (pichat-test--hash-table-keys (pichat-session-pending-responses session))
             (pichat-session-rpc-receive-buffer session)
             (pichat-session-state session)))
    (pcase (plist-get result :ok)
      ((and response (pred identity)) response)
      (_ (ert-fail (format "RPC %s failed: %S" type (plist-get result :error)))))))

(defun pichat-test-compaction-users (session)
  "Return SESSION's authoritative user messages (not pre-compaction history)."
  (cl-remove-if-not
   (lambda (m) (equal "user" (plist-get m :role)))
   (plist-get (plist-get (pichat-test-rpc-call session "get_messages") :data)
              :messages)))

(defun pichat-test-prompt-and-wait (session message &optional timeout)
  "Prompt SESSION with MESSAGE and wait until the run is settled."
  (let ((settled-count (pichat-test-count-raw-events session "agent_settled"))
        (response (pichat-test-rpc-call session "prompt" (list :message message) timeout)))
    (pichat-test-wait-for-raw-event session "agent_settled" timeout settled-count)
    response))

(defun pichat-test-chat-send-current-and-wait (session buffer &optional timeout)
  "Send current input in PiChat BUFFER and wait for SESSION to settle."
  (let ((settled-count (pichat-test-count-raw-events session "agent_settled")))
    (with-current-buffer buffer
      (goto-char (point-max))
      (pichat-chat-send-input))
    (pichat-test-wait-for-raw-event session "agent_settled" timeout settled-count)))

(defun pichat-test-chat-send-and-wait (session buffer text &optional timeout)
  "Insert TEXT in PiChat BUFFER, send it, and wait for SESSION to settle."
  (with-current-buffer buffer
    (goto-char (point-max))
    (insert text))
  (pichat-test-chat-send-current-and-wait session buffer timeout))

(defun pichat-test-buffer-text (buffer)
  "Return BUFFER text without properties."
  (with-current-buffer buffer
    (buffer-substring-no-properties (point-min) (point-max))))

(defun pichat-test-wait-for-buffer-contains (buffer needle &optional timeout)
  "Wait until BUFFER contains NEEDLE."
  (pichat-test-wait-until
   (lambda ()
     (and (buffer-live-p buffer)
          (string-match-p (regexp-quote needle) (pichat-test-buffer-text buffer))))
   timeout
   (format "buffer %S to contain %S; text=%S" buffer needle
           (and (buffer-live-p buffer) (pichat-test-buffer-text buffer)))))

(defun pichat-test-require-pi ()
  "Fail unless the configured Pi executable is available."
  (unless (executable-find pichat-test-pi-executable)
    (ert-fail (format "Full integration requested but Pi executable is unavailable: %s"
                      pichat-test-pi-executable))))

(defvar pichat-test--pi-version-cache (make-hash-table :test #'equal)
  "Successful version diagnostics by resolved executable for this test process.
The suite assumes each executable stays unchanged during a run.")

(defun pichat-test-pi-version ()
  "Return `pi --version' diagnostics, probing each executable once per run.
Do not cache failures, so a later fixture can retry a failed probe."
  (let ((executable (or (executable-find pichat-test-pi-executable)
                        pichat-test-pi-executable)))
    (or (gethash executable pichat-test--pi-version-cache)
        (with-temp-buffer
          (let* ((status (call-process executable nil t nil "--version"))
                 (diagnostic (format "status=%S output=%s"
                                     status (string-trim (buffer-string)))))
            (when (equal status 0)
              (puthash executable diagnostic pichat-test--pi-version-cache))
            diagnostic)))))

(defun pichat-test-file-bytes (file)
  "Return FILE's exact bytes as a unibyte string, or nil when it is absent."
  (when (file-exists-p file)
    (with-temp-buffer
      (set-buffer-multibyte nil)
      (insert-file-contents-literally file)
      (buffer-string))))

(defun pichat-test-draft-text (&optional buffer)
  "Return chat BUFFER's unsent draft through the public draft API.
BUFFER defaults to the current buffer."
  (pichat-chat-draft-text (pichat-chat-draft-capture buffer)))

(defun pichat-test-set-draft (text &optional buffer)
  "Replace chat BUFFER's unsent draft with TEXT through the public draft API.
BUFFER defaults to the current buffer."
  (pichat-chat-draft-replace (pichat-chat-draft-capture buffer) text))

(defun pichat-test-count-substring (needle haystack)
  "Return number of non-overlapping NEEDLE occurrences in HAYSTACK."
  (let ((start 0)
        (count 0))
    (while (string-match (regexp-quote needle) haystack start)
      (setq start (match-end 0))
      (cl-incf count))
    count))

(defun pichat-test-provider-status (status-file)
  "Return parsed fake-provider STATUS-FILE, or nil while unavailable."
  (when (file-exists-p status-file)
    (condition-case nil
        (with-temp-buffer
          (insert-file-contents status-file)
          (json-parse-buffer :object-type 'plist
                             :array-type 'list
                             :null-object nil
                             :false-object nil))
      (error nil))))

(defun pichat-test-assert-provider-script-consumed (status-file)
  "Assert fake provider STATUS-FILE reports a fully consumed clean script."
  (let ((status
         (pichat-test-wait-until
          (lambda ()
            (let ((value (pichat-test-provider-status status-file)))
              (when (or (plist-get value :consumedAll)
                        (> (or (plist-get value :unexpectedCalls) 0) 0))
                value)))
          2
          (format "fake provider script consumption in %s" status-file))))
    (should (plist-get status :consumedAll))
    (should (= 0 (or (plist-get status :unexpectedCalls) 0)))))

(cl-defmacro pichat-test-with-integration-session
    ((session-var &key script no-session extensions settings tools preset selection
                  before-start)
     &rest body)
  "Start real Pi RPC bound to SESSION-VAR and run BODY.
SCRIPT is a Lisp object encoded as the fake provider script JSON.
When NO-SESSION is nil, persistent sessions are enabled in an isolated dir.
EXTENSIONS is a list of additional extension file paths loaded after the fake
provider.  SETTINGS, when non-nil, is written to the isolated Pi agent dir.
TOOLS, when non-nil, selects explicit Pi tools instead of disabling built-ins.
PRESET uses structured startup and optional raw SELECTION, rather than the
legacy complete-command fixture.  This exercises real preset command building.
BEFORE-START is evaluated after global reset and before startup, for example
to register Emacs-defined tools that SELECTION captures."
  (declare (indent 1))
  `(progn
     (pichat-test-require-pi)
     (pichat-test-with-clean-state
       (pichat-test-with-temp-dir project-dir
         (pichat-test-with-temp-dir agent-dir
           (pichat-test-with-temp-dir session-dir
             (let* ((pichat-default-preset 'standard)
                    (script-file (expand-file-name "fake-provider-script.json" project-dir))
                    (status-file (expand-file-name "fake-provider-status.json" project-dir))
                    (process-environment
                     (append (list "PI_OFFLINE=1"
                                   "PI_SKIP_VERSION_CHECK=1"
                                   "PI_TELEMETRY=0"
                                   (concat "PI_CODING_AGENT_DIR=" agent-dir)
                                   (concat "PI_CODING_AGENT_SESSION_DIR=" session-dir)
                                   (concat "PICHAT_FAKE_PROVIDER_SCRIPT=" script-file)
                                   (concat "PICHAT_FAKE_PROVIDER_STATUS=" status-file))
                             process-environment))
                    (pichat-rpc-command
                     (append (list pichat-test-pi-executable
                                   "--mode" "rpc"
                                   "--offline"
                                   "--no-approve"
                                   "--no-context-files"
                                   "--no-skills"
                                   "--no-prompt-templates"
                                   "--no-themes"
                                   "--no-extensions")
                             (unless ,preset
                               (if ,tools (list "--tools" ,tools)
                                 (list "--no-builtin-tools")))
                             (when ,no-session (list "--no-session"))
                             (unless ,no-session (list "--session-dir" session-dir))
                             (list "-e" pichat-test-fake-provider-extension)
                             (cl-mapcan (lambda (extension) (list "-e" extension))
                                        ,extensions)
                             (list "--model" "pichat-fake/pichat-fake")))
                    (pichat-pi-executable pichat-test-pi-executable)
                    (pichat-pi-default-args (if ,preset (cdr pichat-rpc-command) pichat-pi-default-args))
                    (pichat-pi-extra-args (unless ,preset pichat-pi-extra-args))
                    (pichat-pi-session-dir (unless ,preset pichat-pi-session-dir))
                    (pichat-bridge-extension-file (unless ,preset pichat-bridge-extension-file))
                    (pichat-rpc-command (unless ,preset pichat-rpc-command))
                    (,session-var nil))
               (with-temp-file script-file
                 (insert (json-serialize ,script
                                         :false-object :json-false
                                         :null-object nil)))
               (when ,settings
                 (with-temp-file (expand-file-name "settings.json" agent-dir)
                   (insert (json-serialize ,settings
                                           :false-object :json-false
                                           :null-object nil))))
               (unwind-protect
                   (let ((default-directory project-dir))
                     ,before-start
                     (message "PiChat integration using %s" (pichat-test-pi-version))
                     (setq ,session-var
                           (if ,preset
                               (pichat-start-session project-dir nil (list :preset ,preset :tools ,selection))
                             (pichat-start-session project-dir)))
                     (pichat-test-rpc-call ,session-var "get_state")
                     (pichat-test-rpc-call ,session-var "set_auto_retry" (list :enabled :json-false))
                     (pichat-test-rpc-call ,session-var "set_auto_compaction" (list :enabled :json-false))
                     (prog1 (progn ,@body)
                       (pichat-test-assert-provider-script-consumed status-file)))
                 (when ,session-var
                   (ignore-errors (pichat-rpc-stop ,session-var))
                   (when-let* ((proc (pichat-session-process ,session-var)))
                     (when (process-live-p proc) (delete-process proc))
                     (when-let* ((buf (process-buffer proc)))
                       (when (buffer-live-p buf) (kill-buffer buf)))))))))))))

(provide 'pichat-test-support)
;;; pichat-test-support.el ends here
