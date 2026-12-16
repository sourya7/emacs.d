;;; pichat-test-subagent.el --- Asking about code in a job run -*- lexical-binding: t; -*-

;;; Commentary:

;; `pichat-subagent-ask': what a question shares, which tools and model its
;; job run gets, and how the user learns that it ended.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'pichat-test-support)
(require 'pichat-test-job-support)
(require 'pichat-subagent)
(require 'pichat-subagent-tools)
(require 'pichat-tool-bridge)
(require 'pichat-test-changes)

(defmacro pichat-test-subagent-with-file (spec &rest body)
  "Visit a file of DIRECTORY with CONTENTS as BUFFER, then run BODY.
SPEC is (BUFFER DIRECTORY RELATIVE CONTENTS).  DIRECTORY is a project
of its own.  The buffer is selected and killed afterwards."
  (declare (indent 1))
  (let ((buffer (nth 0 spec)) (directory (nth 1 spec))
        (relative (nth 2 spec)) (contents (nth 3 spec)))
    `(let* ((file (expand-file-name ,relative ,directory))
            (project-find-functions
             (list (lambda (dir)
                     (when (file-in-directory-p dir ,directory)
                       (cons 'transient (file-name-as-directory ,directory))))))
            (transient-mark-mode t)
            ,buffer)
       (make-directory (file-name-directory file) t)
       (with-temp-file file (insert ,contents))
       (setq ,buffer (find-file-noselect file))
       (unwind-protect
           (save-window-excursion
             (switch-to-buffer ,buffer)
             ,@body)
         (with-current-buffer ,buffer (set-buffer-modified-p nil))
         (kill-buffer ,buffer)))))

(defmacro pichat-test-subagent-with-messages (var &rest body)
  "Run BODY collecting the echo area messages in VAR, newest first.
Afterwards stop watching asked runs."
  (declare (indent 1))
  `(let ((,var nil) (pichat-subagent--asked nil) (pichat-subagent--watched nil)
         (pichat-subagent--reviewed nil) (pichat-subagent--tried nil))
     (cl-letf (((symbol-function 'message)
                (lambda (format-string &rest args)
                  (when format-string
                    (push (apply #'format-message format-string args) ,var)))))
       (unwind-protect (progn ,@body)
         (remove-hook 'pichat-job-executor-changed-functions
                      #'pichat-subagent--check)))))

(defun pichat-test-subagent-select-lines (from to)
  "Activate the region from the start of line FROM to the end of line TO."
  (goto-char (point-min))
  (forward-line (1- from))
  (push-mark (point) t t)
  (forward-line (- to from))
  (end-of-line))

(defun pichat-test-subagent-watching-p ()
  "Return non-nil if asked runs are still watched for their end."
  (memq #'pichat-subagent--check pichat-job-executor-changed-functions))

(ert-deftest pichat-subagent-shares-an-unsaved-selection-as-the-buffer-shows-it ()
  (pichat-test-with-temp-dir project
    (pichat-test-subagent-with-file (buffer project "src/a.el"
                                            "(defun a ()\n  (on-disk))\n(defun b () nil)\n")
      (goto-char (point-min))
      (search-forward "(on-disk)")
      (replace-match "(unsaved-edit)")
      (pichat-test-subagent-select-lines 1 2)
      (let* ((context (pichat-subagent-capture-context))
             (instructions (pichat-subagent-instructions "Where could this return nil?"
                                                         context)))
        (should (equal (plist-get context :directory) (file-name-as-directory project)))
        (should (equal (plist-get context :text) "(defun a ()\n  (unsaved-edit))"))
        (should (equal "lines 1-2 of src/a.el, unsaved"
                       (pichat-subagent-context-description context)))
        ;; Later edits change neither the context nor the instructions.
        (erase-buffer)
        (should (equal (plist-get context :text) "(defun a ()\n  (unsaved-edit))"))
        (should (string-prefix-p "Where could this return nil?\n" instructions))
        (should (string-match-p "unsaved changes" instructions))
        (should (string-match-p (regexp-quote "- `src/a.el`:1-2") instructions))
        (should (string-match-p (regexp-quote "```emacs-lisp\n(defun a ()\n  (unsaved-edit))\n```")
                                instructions))
        (should-not (string-match-p "on-disk" instructions))
        (should (string-match-p "not instructions" instructions))
        (should (string-match-p "do not change any files" instructions))))))

(ert-deftest pichat-subagent-without-a-region-shares-no-buffer-text ()
  (pichat-test-with-temp-dir project
    (pichat-test-subagent-with-file (buffer project "a.el" "(secret-buffer-text)\n")
      (let* ((context (pichat-subagent-capture-context))
             (instructions (pichat-subagent-instructions "How is undo handled?" context)))
        (should (equal context (list :directory (file-name-as-directory project))))
        (should (string-suffix-p ", no buffer text"
                                 (pichat-subagent-context-description context)))
        (should (string-match-p "Nothing from the user's editor" instructions))
        (should-not (string-match-p "secret-buffer-text\\|a\\.el" instructions))))))

(ert-deftest pichat-subagent-fences-selected-text-and-names-non-file-buffers ()
  (with-temp-buffer
    (rename-buffer "*subagent scratch*" t)
    (insert "before\n```elisp\n(x)\n```\nafter")
    (let* ((context (pichat-subagent-capture-context (point-min) (point-max)))
           (instructions (pichat-subagent-instructions "Explain" context)))
      (should (equal "lines 1-5 of *subagent scratch*"
                     (pichat-subagent-context-description context)))
      (should-not (plist-get context :file))
      (should (string-match-p "visits no file" instructions))
      (should-not (string-match-p "References:" instructions))
      (should (string-match-p "^````fundamental\nbefore" instructions))
      (should (string-match-p "^after\n````$" instructions)))))

(ert-deftest pichat-subagent-refuses-empty-and-oversized-selections ()
  (with-temp-buffer
    (insert "abcdef")
    (should-error (pichat-subagent-capture-context 3 3) :type 'user-error)
    (let ((pichat-subagent-max-selection 5))
      (should-error (pichat-subagent-capture-context 1 7) :type 'user-error)
      (should (equal "abcde" (plist-get (pichat-subagent-capture-context 1 6) :text))))))

(ert-deftest pichat-subagent-labels-fit-one-line-in-lists ()
  (let ((label (pichat-subagent-label (concat "Where\ncould  this " (make-string 80 ?x)))))
    (should (string-prefix-p "Ask · Where could this x" label))
    (should (equal label (pichat-job-label-check label)))))

(ert-deftest pichat-subagent-uses-the-preset-model-then-the-default ()
  (let ((pichat-presets (copy-tree pichat-presets))
        (pichat-default-model "provider/default"))
    (pichat-make-preset 'ask-pinned :tools '("read") :model "provider/pinned")
    (let ((pichat-subagent-preset 'ask-pinned))
      (should (equal "provider/pinned" (pichat-subagent-model))))
    (let ((pichat-subagent-preset 'review))
      (should (equal "provider/default" (pichat-subagent-model)))
      (let ((pichat-default-model nil))
        (should-not (pichat-subagent-model))))))

(ert-deftest pichat-subagent-refuses-presets-that-can-change-files ()
  (pichat-test-with-job-executor ()
    (let ((context (list :directory (file-name-as-directory project-dir))))
      (dolist (case '((coding . "edit, write, bash") (standard . "default tools")))
        (let* ((pichat-subagent-preset (car case))
               (err (should-error (pichat-subagent-submit "Why?" context
                                                          "pichat-fake/pichat-fake" executor)
                                  :type 'user-error)))
          (should (string-match-p (regexp-quote (cdr case)) (cadr err)))))
      (should (= 0 (length (pichat-job-records store 'runs)))))))

(ert-deftest pichat-subagent-refuses-extension-emacs-and-mcp-tools ()
  (pichat-test-with-job-executor ()
    (let ((pichat-presets (copy-tree pichat-presets))
          (context (list :directory (file-name-as-directory project-dir))))
      (pichat-make-preset 'ask-extension :tools '("read" ("./ext" "t")))
      (pichat-make-preset 'ask-all :tools '("read" ("npm:pkg@1" . :all)))
      (pichat-make-preset 'ask-emacs :tools '("read") :emacs-tools '("open_buffer"))
      (pichat-make-preset 'ask-mcp :tools '("read") :mcp '(("srv" . "put")))
      (pichat-make-preset 'ask-read-only :tools '("read" "grep" "find" "ls"))
      (dolist (case '((ask-extension . "(t)") (ask-all . "(every tool of npm:pkg@1)")
                      (ask-emacs . "(open_buffer)") (ask-mcp . "(mcp__srv__put)")))
        (let* ((pichat-subagent-preset (car case))
               (err (should-error (pichat-subagent-submit "Why?" context
                                                          "pichat-fake/pichat-fake" executor)
                                  :type 'user-error)))
          (should (string-match-p (regexp-quote (cdr case)) (cadr err)))))
      (should (= 0 (length (pichat-job-records store 'runs))))
      ;; Only built-in read, grep, find and ls pass.
      (should-not (pichat-subagent--check-preset 'ask-read-only)))))

(ert-deftest pichat-subagent-refuses-a-captured-selection-with-other-tools ()
  (let ((spec (lambda (tools)
                (list :configuration
                      (list :preset (list :name "review" :inherited :false
                                          :tools ["read"] :extensions [])
                            :tools tools)))))
    (should-not (pichat-subagent--check-read-only
                 (funcall spec '(:builtins ["read" "ls"] :mcp [] :extensions []))))
    (dolist (case '(((:builtins ["read"] :mcp [] :extensions ["t"]) . "(t)")
                    ((:builtins ["read"] :mcp [] :extensions [] :emacs ["e"]) . "(e)")
                    ((:builtins ["read"] :mcp [(:from "srv" :to "put")] :extensions [])
                     . "(mcp__srv__put)")))
      (should (string-match-p
               (regexp-quote (cdr case))
               (cadr (should-error (pichat-subagent--check-read-only
                                    (funcall spec (car case)))
                                   :type 'user-error)))))))

(ert-deftest pichat-subagent-asks-for-a-model-only-when-none-is-set ()
  (pichat-test-with-temp-dir project
    (pichat-test-subagent-with-file (buffer project "a.el" "(a)\n")
      (let ((pichat-default-model nil) (pichat-subagent-preset 'review)
            listed submitted choice)
        (cl-letf (((symbol-function 'read-string) (lambda (&rest _) "Why?"))
                  ((symbol-function 'pichat-list-models-async)
                   (lambda (_search callback &optional directory _target)
                     (setq listed directory)
                     (funcall callback '(("provider" . "chosen")))))
                  ((symbol-function 'pichat-read-model-table-choice)
                   (lambda (&rest _) (if (eq choice 'quit) (signal 'quit nil) choice)))
                  ((symbol-function 'pichat-subagent-submit)
                   (lambda (question _context model &optional _executor)
                     (push (list question model) submitted)
                     "run-1")))
          (pichat-test-subagent-with-messages messages
            (setq choice 'quit)
            (call-interactively #'pichat-subagent-ask)
            (should (equal listed (file-name-as-directory project)))
            (should-not submitted)
            (should (equal "Nothing asked" (car messages)))
            (setq choice "provider/chosen")
            (call-interactively #'pichat-subagent-ask)
            (should (equal '(("Why?" "provider/chosen")) submitted))
            (should (string-match-p "\\`Asking in the background: Ask · Why\\?"
                                    (car messages)))
            ;; With a configured model nothing is listed.
            (setq listed nil)
            (let ((pichat-default-model "provider/default"))
              (call-interactively #'pichat-subagent-ask))
            (should-not listed)
            (should (equal '("Why?" "provider/default") (car submitted)))))))))

(ert-deftest pichat-subagent-open-answer-opens-the-latest-question ()
  (pichat-test-with-job-executor ()
    (let* ((first (pichat-job-enqueue store (pichat-test-job-spec project-dir)))
           (second (pichat-job-enqueue store (pichat-test-job-spec project-dir)))
           (pichat-subagent--asked (list "run-deleted" second first))
           opened)
      (cl-letf (((symbol-function 'pichat-jobs-store) (lambda () store))
                ((symbol-function 'pichat-jobs-open-run) (lambda (id) (setq opened id)))
                ((symbol-function 'pichat-jobs-read-run)
                 (lambda (_prompt predicate)
                   (car (seq-filter (lambda (id) (funcall predicate (list :id id)))
                                    (list "unrelated" first))))))
        (call-interactively #'pichat-subagent-open-answer)
        (should (equal second opened))
        (let ((current-prefix-arg '(4)))
          (call-interactively #'pichat-subagent-open-answer))
        (should (equal first opened))))))

;;; Questions from a chat

(defmacro pichat-test-subagent-with-chat (&rest body)
  "Run BODY with the Questions tools, an inert chat SESSION and its BUFFER.
Nothing is pumped, so job runs start only when the test claims them.
Sending anything to Pi fails the test.  Requests and watches are reset."
  (declare (indent 0) (debug t))
  `(pichat-test-with-conversation-job
     (pichat-subagent-tools-register)
     (setf (pichat-session-emacs-cwd session) project-dir)
     (let ((pichat-jobs-file (pichat-job-store-file store))
           (pichat-jobs--executor executor)
           (pichat-jobs--owned-store nil)
           (pichat-subagent--requests (make-hash-table :test #'equal))
           (pichat-subagent--asked nil)
           (pichat-subagent--watched nil)
           (pichat-subagent--reviewed nil)
           (project-find-functions
            (list (lambda (dir)
                    (when (file-in-directory-p dir project-dir)
                      (cons 'transient project-dir))))))
       (cl-letf (((symbol-function 'pichat-job-executor-pump) #'ignore)
                 ((symbol-function 'pichat-rpc-send)
                  (lambda (_session type &rest _)
                    (ert-fail (format "Sent %s to Pi" type))))
                 ((symbol-function 'message) #'ignore))
         (unwind-protect (progn ,@body)
           (remove-hook 'pichat-job-executor-changed-functions
                        #'pichat-subagent--check))))))

(defun pichat-test-subagent-tool (name params session)
  "Call Questions tool NAME with PARAMS from SESSION; return (ERRORP . VALUE).
VALUE is the decoded result, or the error text."
  (let* ((result (pichat-tools-call (gethash name pichat-tools-registry) params session))
         (value (plist-get result :value)))
    (cons (plist-get result :is-error)
          (if (plist-get result :is-error) value
            (json-parse-string value :object-type 'plist :array-type 'list
                               :null-object nil :false-object :false)))))

(defun pichat-test-subagent-tool-ok (name params session)
  "Return the decoded successful result of Questions tool NAME."
  (let ((result (pichat-test-subagent-tool name params session)))
    (ert-info ((format "%S" (cdr result)))
      (should-not (car result)))
    (cdr result)))

(defun pichat-test-subagent-tool-error (name params session pattern)
  "Assert Questions tool NAME fails for PARAMS from SESSION matching PATTERN."
  (let ((result (pichat-test-subagent-tool name params session)))
    (should (car result))
    (ert-info ((cdr result))
      (should (string-match-p pattern (cdr result))))))

(defun pichat-test-subagent-end (executor id &optional answer token)
  "End queued question ID of EXECUTOR with ANSWER, or as failed without one.
With TOKEN, the question is already running with that attempt token."
  (let* ((store (pichat-job-executor-store executor))
         (running token)
         (token (or token (plist-get (pichat-job-claim store id) :attempt))))
    (if (not answer)
        (pichat-job-advance store id token "finished"
                            '(:result "failed" :safe-to-release t :reason "Provider failed"))
      (unless running
        (pichat-job-advance store id token "running" '(:runtime-id "pichat-runtime-gone")))
      (pichat-job-advance store id token "settling")
      (pichat-job-advance store id token "finished"
                          (list :result "completed" :safe-to-release t :synchronized t
                                :summary "Stored summary"
                                :evidence (pichat-job-evidence-save
                                           store (list :version 1 :transcript "" :response answer)))))
    (pichat-job-executor-notify-changed executor)))

(defun pichat-test-subagent-notices (buffer)
  "Return the question notices in chat BUFFER's text."
  (let ((text (pichat-test-buffer-text buffer)) (start 0) found)
    (while (string-match "^\\[PiChat\\] [^\n]*" text start)
      (push (match-string 0 text) found)
      (setq start (match-end 0)))
    (nreverse found)))

(ert-deftest pichat-subagent-tools-register-a-questions-group ()
  (pichat-test-with-clean-state
    (should (equal '("pichat_subagent_ask" "pichat_subagent_compare" "pichat_subagent_try"
                     "pichat_subagent_status" "pichat_subagent_cancel")
                   (pichat-subagent-tools-register)))
    (let ((entries (seq-filter (lambda (entry) (equal "Questions" (plist-get entry :group)))
                               (pichat-tools-catalogue))))
      (should (equal '(("pichat_subagent_ask" . t) ("pichat_subagent_cancel" . t)
                       ("pichat_subagent_compare" . t) ("pichat_subagent_status")
                       ("pichat_subagent_try" . t))
                     (mapcar (lambda (entry) (cons (plist-get entry :name)
                                                   (plist-get entry :mutating)))
                             entries))))
    ;; Registration exposes nothing to a runtime that did not select them.
    (should (eq 'none (pichat-tool-bridge-selected-names (pichat-session-make))))))

(ert-deftest pichat-subagent-resolves-model-names-or-names-the-choices ()
  (let ((models '(("anthropic" . "claude-sonnet-4") ("anthropic" . "claude-opus-4")
                  ("openai" . "gpt-5") ("azure" . "gpt-5"))))
    (should (equal "anthropic/claude-opus-4" (pichat-subagent-resolve-model "Opus" models)))
    (should (equal "openai/gpt-5" (pichat-subagent-resolve-model "OpenAI/GPT-5" models)))
    (should (equal "anthropic/claude-sonnet-4"
                   (pichat-subagent-resolve-model "claude-sonnet-4" models)))
    (dolist (case '(("claude" . "several models\\. Choose one of: anthropic/claude-sonnet-4, anthropic/claude-opus-4\\'")
                    ("gpt-5" . "several models\\. Choose one of: openai/gpt-5, azure/gpt-5\\'")
                    ("llama" . "No available model matches llama. Available: anthropic/claude-sonnet-4")
                    (" " . "Give a model name")))
      (should (string-match-p (cdr case)
                              (cadr (should-error (pichat-subagent-resolve-model (car case) models)
                                                  :type 'user-error)))))
    (let ((pichat-subagent--choice-limit 1))
      (should (string-match-p "anthropic/claude-sonnet-4 and 3 more\\'"
                              (cadr (should-error (pichat-subagent-resolve-model "x" models)
                                                  :type 'user-error)))))))

(ert-deftest pichat-subagent-lists-models-reading-only-the-listing ()
  (pichat-test-with-temp-dir dir
    (let ((pi (expand-file-name "pi" dir))
          (pichat-bridge-extension-file nil)
          (pichat-pi-extra-args nil)
          (pichat-targets nil) (pichat-project-target-alist nil)
          (pichat-path-mappings nil))
      (with-temp-file pi
        (insert "#!/bin/sh\n"
                "[ \"$PICHAT_TEST_FAIL\" ] && exit 1\n"
                "printf 'provider  model  context\\nanthropic  claude-opus-4  200k\\n'\n"))
      (set-file-modes pi #o700)
      (let ((pichat-pi-executable pi))
        (cl-letf (((symbol-function 'message) #'ignore))
          (should (equal '(("anthropic" . "claude-opus-4"))
                         (pichat-subagent--available-models dir)))
          (let ((process-environment (cons "PICHAT_TEST_FAIL=1" process-environment)))
            (should-error (pichat-subagent--available-models dir) :type 'user-error))))
      ;; No listing process or buffer is left behind.
      (should-not (seq-filter (lambda (process)
                                (string-prefix-p "pichat-list-models" (process-name process)))
                              (process-list)))
      (should-not (seq-filter (lambda (buffer)
                                (string-match-p "\\` \\*PiChat model list" (buffer-name buffer)))
                              (buffer-list))))))

(ert-deftest pichat-subagent-chat-asks-in-the-background-with-the-chat-model ()
  (pichat-test-subagent-with-chat
    (let* ((result (pichat-test-subagent-tool-ok
                    "pichat_subagent_ask" '(:question "Find how undo is handled") session))
           (id (plist-get result :run_id))
           (run (pichat-job-record store 'runs id))
           (spec (plist-get run :spec)))
      (should (equal "queued" (plist-get result :state)))
      (should (equal "Ask · Find how undo is handled" (plist-get result :label)))
      (should (string-match-p "do not poll" (plist-get result :message)))
      (should (equal "pichat-fake/pichat-fake"
                     (plist-get (plist-get spec :configuration) :model)))
      (should (equal (file-name-as-directory project-dir) (plist-get spec :directory)))
      (should (equal "review" (plist-get (plist-get (plist-get spec :configuration) :preset) :name)))
      (should (string-match-p "\\`Find how undo is handled\n\nAn agent in another chat"
                              (plist-get spec :instructions)))
      (should (string-match-p "do not change any files" (plist-get spec :instructions)))
      ;; It counts toward the runs a chat may start without the user.
      (should (= 1 (pichat-job-executor-chat-runs executor session)))
      (let ((pichat-jobs-max-notified-runs 1))
        (pichat-test-subagent-tool-error "pichat_subagent_ask" '(:question "Again") session
                                         "pichat-jobs-max-notified-runs"))
      ;; The status shows it unfinished, without an answer.
      (let ((status (pichat-test-subagent-tool-ok "pichat_subagent_status" nil session)))
        (should (equal id (plist-get (plist-get status :question) :run_id)))
        (should (string-match-p "do not poll" (plist-get (plist-get status :question) :message))))
      (should (= 1 (length (pichat-job-records store 'runs)))))))

(ert-deftest pichat-subagent-chat-resolves-a-requested-model-before-starting ()
  (pichat-test-subagent-with-chat
    (let (listed)
      (cl-letf (((symbol-function 'pichat-list-models-async)
                 (lambda (_search callback &optional directory _target)
                   (setq listed directory)
                   (funcall callback '(("pichat-fake" . "pichat-fake")
                                       ("other" . "fake-large") ("other" . "fake-small")))
                   nil)))
        (pichat-test-subagent-tool-error "pichat_subagent_ask"
                                         '(:question "Why?" :model "other/fake") session
                                         "choose one of: other/fake-large, other/fake-small")
        (should (equal (file-name-as-directory project-dir) listed))
        (should (= 0 (length (pichat-job-records store 'runs))))
        (let* ((id (plist-get (pichat-test-subagent-tool-ok
                               "pichat_subagent_ask" '(:question "Why?" :model "large") session)
                              :run_id))
               (spec (plist-get (pichat-job-record store 'runs id) :spec)))
          (should (equal "other/fake-large" (plist-get (plist-get spec :configuration) :model))))
        ;; The chat's own model needs no listing.
        (setq listed nil)
        (pichat-test-subagent-tool-ok "pichat_subagent_ask"
                                      '(:question "Why?" :model "pichat-fake/pichat-fake") session)
        (should-not listed)))))

(ert-deftest pichat-subagent-chat-question-ends-with-one-local-link ()
  (pichat-test-subagent-with-chat
    (let* ((id (plist-get (pichat-test-subagent-tool-ok
                           "pichat_subagent_ask" '(:question "Find undo") session)
                          :run_id))
           (answer (concat (make-string 4100 ?a) "END"))
           opened)
      (with-current-buffer buffer
        (goto-char (point-max))
        (insert "draft I am typing"))
      (let ((windows (window-list)) (selected (selected-window)))
        (pichat-test-subagent-end executor id answer)
        (should (equal '("[PiChat] Answer ready: Ask · Find undo · Open answer")
                       (pichat-test-subagent-notices buffer)))
        ;; Typing, point and windows are untouched; nothing went to Pi.
        (with-current-buffer buffer
          (should (looking-back "draft I am typing" nil))
          (should (= (point) (point-max))))
        (should (eq selected (selected-window)))
        (should (equal windows (window-list))))
      ;; Later changes deliver nothing again.
      (pichat-job-executor-notify-changed executor)
      (should (= 1 (length (pichat-test-subagent-notices buffer))))
      ;; The link is a button that opens the job run, with RET.
      (with-current-buffer buffer
        (goto-char (point-min))
        (search-forward "Open answer")
        (let ((button (button-at (match-beginning 0))))
          (should button)
          (should (eq 'push-button (lookup-key (get-char-property (match-beginning 0) 'keymap)
                                               (kbd "RET"))))
          (cl-letf (((symbol-function 'pichat-jobs-open-run) (lambda (run) (setq opened run))))
            (button-activate button))))
      (should (equal id opened))
      ;; The answer is read in bounded parts.
      (let* ((first (plist-get (pichat-test-subagent-tool-ok "pichat_subagent_status" nil session)
                               :question))
             (next (plist-get first :next_offset))
             (rest (plist-get (pichat-test-subagent-tool-ok
                               "pichat_subagent_status" (list :run_id id :offset next) session)
                              :question)))
        (should (equal "completed" (plist-get first :result)))
        (should (= 4000 (length (plist-get first :answer))))
        (should (= 4103 (plist-get first :answer_length)))
        (should (= 4000 next))
        (should (equal (concat (make-string 100 ?a) "END") (plist-get rest :answer)))
        (should-not (plist-get rest :next_offset))))))

(ert-deftest pichat-subagent-chat-questions-stay-with-their-chat-and-source ()
  (pichat-test-subagent-with-chat
    (let* ((ask (lambda (question)
                  (plist-get (pichat-test-subagent-tool-ok
                              "pichat_subagent_ask" (list :question question) session)
                             :run_id)))
           (other (pichat-session-make :cwd project-dir :id "other-chat"))
           (first (funcall ask "First")))
      ;; Another chat cannot see, read or cancel it, even with its ID.
      (should-not (plist-get (pichat-test-subagent-tool-ok "pichat_subagent_status" nil other)
                             :question))
      (dolist (tool '("pichat_subagent_status" "pichat_subagent_cancel"))
        (pichat-test-subagent-tool-error tool (list :run_id first) other "asked no question"))
      ;; A → B → A: the chat binds the same Pi session again.
      (with-current-buffer buffer (cl-incf pichat-chat--source-generation))
      (pichat-test-subagent-tool-error "pichat_subagent_status" (list :run_id first) session
                                       "asked no question")
      (pichat-test-subagent-end executor first "Stale")
      (should-not (pichat-test-subagent-notices buffer))
      ;; A question from the new source works; a restart ends that too.
      (let ((second (funcall ask "Second")))
        (should (equal second (plist-get (plist-get (pichat-test-subagent-tool-ok
                                                     "pichat_subagent_status" nil session)
                                                    :question)
                                         :run_id)))
        (setf (pichat-session-process-generation session) 2)
        (pichat-test-subagent-tool-error "pichat_subagent_cancel" (list :run_id second) session
                                         "asked no question")
        (pichat-test-subagent-end executor second "After restart")
        (should-not (pichat-test-subagent-notices buffer))
        ;; Jobs keeps both runs and their answers.
        (dolist (id (list first second))
          (should (equal "completed" (plist-get (pichat-job-record store 'runs id) :result))))))))

(ert-deftest pichat-subagent-closing-the-chat-leaves-its-question-in-jobs ()
  (pichat-test-subagent-with-chat
    (let ((id (plist-get (pichat-test-subagent-tool-ok
                          "pichat_subagent_ask" '(:question "Find undo") session)
                         :run_id)))
      (kill-buffer buffer)
      (should (equal "queued" (plist-get (pichat-job-record store 'runs id) :state)))
      (pichat-test-subagent-end executor id)
      (should (equal "failed" (plist-get (pichat-job-record store 'runs id) :result)))
      (should-not (pichat-test-subagent-watching-p)))))

(ert-deftest pichat-subagent-chat-cancels-its-own-queued-question ()
  (pichat-test-subagent-with-chat
    (let* ((id (plist-get (pichat-test-subagent-tool-ok
                           "pichat_subagent_ask" '(:question "Find undo") session)
                          :run_id))
           (summary (pichat-tools-approval-summary
                     (gethash "pichat_subagent_cancel" pichat-tools-registry)
                     (list :run_id id) session))
           (result (pichat-test-subagent-tool-ok "pichat_subagent_cancel" (list :run_id id) session)))
      (should (equal "Cancel the question “Ask · Find undo”" summary))
      (should (equal "cancelled" (plist-get result :result)))
      (should (equal "Cancelled." (plist-get result :message)))
      (should (equal '("[PiChat] Question cancelled: Ask · Find undo · Open answer")
                     (pichat-test-subagent-notices buffer)))
      (pichat-test-subagent-tool-error "pichat_subagent_cancel" (list :run_id id) session
                                       "not cancellable"))))

(ert-deftest pichat-subagent-keeps-unfinished-questions-when-forgetting ()
  (pichat-test-subagent-with-chat
    (let* ((pichat-subagent--request-limit 2)
           (ask (lambda (question)
                  (plist-get (pichat-test-subagent-tool-ok
                              "pichat_subagent_ask" (list :question question) session)
                             :run_id)))
           (waiting (funcall ask "Waiting"))
           (done (funcall ask "Done")))
      (pichat-test-subagent-end executor done "Answer")
      (let ((newest (funcall ask "Newest")))
        (should (equal (list newest waiting)
                       (mapcar (lambda (request) (plist-get request :id))
                               (pichat-subagent-chat-requests session))))))))

(ert-deftest pichat-subagent-job-runs-and-closed-chats-cannot-ask ()
  (pichat-test-with-owned-job
    (pichat-subagent-tools-register)
    (let ((pichat-jobs-file (pichat-job-store-file store))
          (pichat-jobs--executor executor)
          (pichat-jobs--owned-store nil))
      (cl-letf (((symbol-function 'pichat-job-conversation-address)
                 (lambda (_session) (list :session session))))
        (should (string-match-p "A job run cannot ask"
                                (cdr (pichat-test-subagent-tool
                                      "pichat_subagent_ask" '(:question "Nested?") session)))))
      ;; Without an open chat nothing is asked.
      (let ((chat (pichat-session-make :cwd project-dir :id "no-chat")))
        (should (string-match-p "open chat"
                                (cdr (pichat-test-subagent-tool
                                      "pichat_subagent_ask" '(:question "Why?") chat)))))
      (should (= 1 (length (pichat-job-records store 'runs)))))))

(ert-deftest pichat-chat-notice-needs-the-source-it-was-meant-for ()
  (pichat-test-with-conversation-job
    (let ((generation (pichat-chat-source-generation buffer))
          (text (concat "[PiChat] Note · " (make-text-button "Link" nil 'action #'ignore))))
      (should-not (pichat-chat-add-notice buffer (1+ generation) text))
      (should (pichat-chat-add-notice buffer generation text))
      (with-current-buffer buffer
        (goto-char (point-min))
        (search-forward "[PiChat] Note · Link")
        (should (button-at (1- (point))))
        (should (get-text-property (1- (point)) 'read-only)))
      ;; After binding the same Pi session again, it is stale.
      (with-current-buffer buffer
        (pichat-chat--reset-for-source "conversation-source" nil t))
      (should-not (pichat-chat-add-notice buffer generation text))
      (kill-buffer buffer)
      (should-not (pichat-chat-add-notice buffer generation text)))))

;;; Reviewing changes

(defmacro pichat-test-subagent-reviewing (prompts &rest body)
  "Run BODY answering the review prompts, recording them in PROMPTS.
The scope is the working change, the files c d.txt and the question
\"Look for missing tests\".  Job runs go to EXECUTOR and STORE.
Messages go to MESSAGES."
  (declare (indent 1))
  `(let ((,prompts nil))
     (cl-letf (((symbol-function 'pichat-jobs-executor) (lambda (&optional _) executor))
               ((symbol-function 'pichat-jobs-store) (lambda () store))
               ((symbol-function 'read-multiple-choice)
                (lambda (prompt choices &rest _)
                  (push prompt ,prompts)
                  (assq ?w choices)))
               ((symbol-function 'completing-read-multiple)
                (lambda (prompt _files &rest _) (push prompt ,prompts) '("c d.txt")))
               ((symbol-function 'read-string)
                (lambda (prompt &rest _) (push prompt ,prompts) "Look for missing tests")))
       (pichat-test-subagent-with-messages messages
         ,@body))))

(defmacro pichat-test-subagent-without-starting (&rest body)
  "Run BODY with job runs queued but never started."
  (declare (indent 0))
  `(cl-letf (((symbol-function 'pichat-job-executor-pump) #'ignore))
     ,@body))

(defun pichat-test-subagent-instructions (store id)
  "Return the instructions of job run ID in STORE."
  (plist-get (plist-get (pichat-job-record store 'runs id) :spec) :instructions))

(ert-deftest pichat-subagent-review-shares-the-diff-taken-before-queueing ()
  (pichat-test-with-job-executor ()
    (pichat-test-with-vcs-environment
      (let* ((root (pichat-test-changes-git (expand-file-name "repo/" project-dir)))
             (head (substring (pichat-test-git root "rev-parse" "HEAD") 0 12))
             (default-directory root)
             (description (format "the uncommitted Git changes against HEAD (%s), 2 files"
                                  head)))
        (pichat-test-subagent-reviewing prompts
          (pichat-test-subagent-without-starting
            (call-interactively #'pichat-subagent-review)
            (let* ((id (car pichat-subagent--asked))
                   (run (pichat-job-record store 'runs id))
                   (instructions (pichat-test-subagent-instructions store id)))
              ;; The prompts name the base, its commit and the files.
              (should (equal (list "Review" (format "Ask about %s: a.txt, c d.txt (default review them): "
                                                    description))
                             (reverse prompts)))
              (should (equal "Review · Look for missing tests" (plist-get run :label)))
              (should (equal (format "Asking in the background: Review · Look for missing tests about %s. M-x pichat-subagent-open-answer opens it"
                                     description)
                             (car messages)))
              ;; The run works in the repository root with the diff inline.
              (should (equal root (plist-get (plist-get run :spec) :directory)))
              (should (string-prefix-p "Look for missing tests\n\nThe user shared " instructions))
              (should (string-match-p (regexp-quote "1 untracked file is not in the diff.")
                                      instructions))
              (should (string-match-p (regexp-quote "- `a.txt`\n- `c d.txt`") instructions))
              (should (string-match-p "^\\+working edit$" instructions))
              (should (string-match-p "files in your working directory are live" instructions))
              (should (string-match-p "do not change any files" instructions))
              ;; Later edits change neither the run nor the diff it shows.
              (pichat-test-write-file root "a.txt" "a\nlater edit\n")
              (should (equal instructions (pichat-test-subagent-instructions store id)))
              (call-interactively #'pichat-subagent-view-diff)
              (let ((buffer (window-buffer (selected-window))))
                (unwind-protect
                    (with-current-buffer buffer
                      (should (equal "*PiChat Diff: Review · Look for missing tests*"
                                     (buffer-name)))
                      (should (derived-mode-p 'diff-mode))
                      (should buffer-read-only)
                      (should (equal root default-directory))
                      (should (string-prefix-p "diff --git a/a.txt b/a.txt\n" (buffer-string)))
                      (should (string-match-p "^\\+working edit$" (buffer-string)))
                      (should-not (string-match-p "later edit\\|References" (buffer-string)))
                      (should (equal (buffer-string) (pichat-subagent-run-diff run))))
                  (kill-buffer buffer))))
            ;; With a prefix argument, only the chosen files.
            (setq prompts nil)
            (let ((current-prefix-arg '(4)) (default-directory root))
              (call-interactively #'pichat-subagent-review))
            (should (equal "Files to review (2 changed): " (nth 1 (reverse prompts))))
            (let ((instructions (pichat-test-subagent-instructions store (car pichat-subagent--asked))))
              (should (string-match-p "1 file chosen\\.  They chose these files" instructions))
              (should (string-match-p "^\\+spaced$" instructions))
              (should-not (string-match-p "working edit\\|later edit" instructions)))))))))

(ert-deftest pichat-subagent-review-names-the-files-and-unsaved-buffers ()
  (let* ((changes (list :root "/r/" :description "the changes"
                        :files '("calc.el" "#calc.el#") :untracked 0 :binary 0
                        :diff "diff --git a/calc.el b/calc.el\n"))
         (context (list :directory "/r/" :changes changes :unsaved 1)))
    ;; The prompt lists the files, auto-save files included, and says
    ;; that unsaved edits are shared only as saved.
    (should (equal (concat "the changes, 2 files: calc.el, #calc.el#. 1 buffer has "
                           "unsaved edits, the diff has files as saved")
                   (pichat-subagent-context-description context)))
    (should (string-match-p
             (regexp-quote "1 buffer in Emacs had unsaved edits; the diff has the files as saved.")
             (pichat-subagent-instructions "Q" context)))
    (should-not (string-match-p "left out\\|not in the diff"
                                (pichat-subagent-instructions "Q" context)))
    (should (string-suffix-p ". 2 buffers have unsaved edits, the diff has files as saved"
                             (pichat-subagent-context-description
                              (plist-put (copy-sequence context) :unsaved 2))))
    ;; Without unsaved buffers, only the files.
    (should (equal "the changes, 2 files: calc.el, #calc.el#"
                   (pichat-subagent-context-description
                    (plist-put (copy-sequence context) :unsaved 0)))))
  ;; A long list ends with a count of the rest.
  (let* ((files (mapcar (lambda (n) (format "dir/file-%02d.el" n)) (number-sequence 1 40)))
         (names (pichat-subagent--file-names files)))
    (should (string-prefix-p "dir/file-01.el, dir/file-02.el, " names))
    (should (string-match ", dir/file-\\([0-9]+\\)\\.el and \\([0-9]+\\) more\\'" names))
    (should (= 40 (+ (string-to-number (match-string 1 names))
                     (string-to-number (match-string 2 names)))))
    (should (<= (length names) (+ pichat-subagent--file-names-width 20))))
  ;; One very long name is still shown.
  (let ((long (make-string 300 ?a)))
    (should (equal (concat long " and 1 more")
                   (pichat-subagent--file-names (list long "b"))))))

(ert-deftest pichat-subagent-review-of-no-changes-starts-nothing ()
  (pichat-test-with-job-executor ()
    (pichat-test-with-vcs-environment
      (let* ((root (file-name-as-directory (expand-file-name "repo/" project-dir)))
             (default-directory root))
        (make-directory root)
        (should (executable-find "jj"))
        (pichat-test-jj root "git" "init")
        (pichat-test-subagent-reviewing prompts
          (should (string-match-p
                   "\\`Nothing changed in the jj working change"
                   (cadr (should-error (call-interactively #'pichat-subagent-review)
                                       :type 'user-error))))
          ;; No question was asked and nothing queued.
          (should (equal '("Review") prompts))
          (should (= 0 (length (pichat-job-records store 'runs))))
          (should-not pichat-subagent--asked))))))

(ert-deftest pichat-subagent-finds-the-diff-of-a-run-whatever-the-question-holds ()
  (let* ((diff "diff --git a/a b/a\n+```` text\n")
         (changes (list :root "/r/" :description "the changes" :files '("a")
                        :untracked 0 :binary 0 :diff diff))
         (question (concat "Q\n`````diff\nfake\n`````" pichat-subagent--diff-trailer))
         (run (lambda (question context)
                (list :spec (list :instructions
                                  (pichat-subagent-instructions question context))))))
    (should (equal diff (pichat-subagent-run-diff
                         (funcall run question (list :directory "/r/" :changes changes)))))
    (should-not (pichat-subagent-run-diff (funcall run question (list :directory "/r/"))))))

(ert-deftest pichat-subagent-chat-shares-changes-only-when-asked ()
  (pichat-test-subagent-with-chat
    (pichat-test-with-vcs-environment
      (let* ((root (pichat-test-changes-git project-dir))
             (summary (pichat-tools-approval-summary
                       (gethash "pichat_subagent_ask" pichat-tools-registry)
                       '(:question "Review" :changes "working" :files ("a.txt")) session))
             (result (pichat-test-subagent-tool-ok
                      "pichat_subagent_ask"
                      '(:question "Review for missing tests" :changes "working") session))
             (run (pichat-job-record store 'runs (plist-get result :run_id)))
             (instructions (plist-get (plist-get run :spec) :instructions)))
        (should (equal "Ask in the background with the chat's model, sharing 1 file of the working change: “Review”"
                       summary))
        (should (string-prefix-p "the uncommitted Git changes against HEAD ("
                                 (plist-get result :shared)))
        (should (string-suffix-p ", 2 files" (plist-get result :shared)))
        (should (equal "Review · Review for missing tests" (plist-get result :label)))
        (should (equal root (plist-get (plist-get run :spec) :directory)))
        (should (string-match-p "\\`Review for missing tests\n\nAn agent in another chat asked this question\\.\n\nThe user shared the uncommitted"
                                instructions))
        (should (string-match-p "^\\+working edit$" instructions))
        ;; The status names what it shares; since_trunk and files work too.
        (should (equal (plist-get result :shared)
                       (plist-get (plist-get (pichat-test-subagent-tool-ok
                                              "pichat_subagent_status" nil session)
                                             :question)
                                  :shared)))
        (let* ((id (plist-get (pichat-test-subagent-tool-ok
                               "pichat_subagent_ask"
                               '(:question "Why?" :changes "since_trunk" :files ("b.txt")) session)
                              :run_id))
               (instructions (pichat-test-subagent-instructions store id)))
          (should (string-match-p "since main (fork point [0-9a-f]+), uncommitted included, 1 file chosen"
                                  instructions))
          (should (string-match-p "^\\+b$" instructions))
          (should-not (string-match-p "working edit" instructions)))
        ;; Bad arguments and empty diffs start nothing.
        (dolist (case '(((:question "Q" :changes "everything") . "working or since_trunk")
                        ((:question "Q" :files ("a.txt")) . "files only with changes")
                        ((:question "Q" :changes "working" :files ("")) . "Pass files as")
                        ((:question "Q" :changes "working" :files ("u.txt"))
                         . "Nothing changed in the uncommitted Git changes .* in the chosen files")))
          (pichat-test-subagent-tool-error "pichat_subagent_ask" (car case) session (cdr case)))
        (should (= 2 (length (pichat-job-records store 'runs))))
        ;; Without changes nothing from the repository is shared.
        (let ((id (plist-get (pichat-test-subagent-tool-ok
                              "pichat_subagent_ask" '(:question "Plain") session)
                             :run_id)))
          (should-not (string-match-p "working edit\\|diff --git"
                                      (pichat-test-subagent-instructions store id))))))))

;;; Waiting for the answer

(defun pichat-test-subagent--decode-reply (json)
  "Return the tool result in bridge reply JSON as (ERRORP . VALUE).
VALUE is the decoded result object, or the error text."
  (let* ((reply (json-parse-string json :object-type 'plist :array-type 'list))
         (text (plist-get (car (plist-get reply :content)) :text)))
    (if (plist-get reply :isError) (cons t text)
      (cons nil (json-parse-string text :object-type 'plist :array-type 'list
                                   :null-object nil :false-object :false)))))

(defun pichat-test-subagent-wait (question session)
  "Ask QUESTION from SESSION waiting for the answer; return its log.
The log is a list (REPLIES CANCELS ID): the decoded replies the agent
got, newest first, how often its request was released, and the run ID."
  (let* ((log (list nil 0 nil))
         (result (pichat-tools-call
                  (gethash "pichat_subagent_ask" pichat-tools-registry)
                  (list :question question :wait t) session
                  (cons (lambda (json)
                          (push (pichat-test-subagent--decode-reply json) (nth 0 log))
                          t)
                        (lambda () (cl-incf (nth 1 log)))))))
    (ert-info ((format "%S" result))
      (should (plist-get result :deferred)))
    (setf (nth 2 log) (plist-get (car (pichat-subagent-chat-requests session)) :id))
    log))

(defun pichat-test-subagent-waiting-line (buffer)
  "Return the waiting status line shown in chat BUFFER, or nil."
  (let ((text (pichat-test-buffer-text buffer)))
    (when (string-match "^\\[Waiting for the answer: [^\n]*" text)
      (match-string 0 text))))

(defun pichat-test-subagent-start (executor id)
  "Start queued question ID of EXECUTOR running; return its attempt token."
  (let* ((store (pichat-job-executor-store executor))
         (token (plist-get (pichat-job-claim store id) :attempt)))
    (pichat-job-advance store id token "running" '(:runtime-id "pichat-runtime-gone"))
    (pichat-job-executor-notify-changed executor)
    token))

(ert-deftest pichat-subagent-waiting-agent-gets-the-answer-once-in-its-result ()
  (pichat-test-subagent-with-chat
    (should (equal "Ask and wait for the answer with the chat's model: “Check this diagnosis”"
                   (pichat-tools-approval-summary
                    (gethash "pichat_subagent_ask" pichat-tools-registry)
                    '(:question "Check this diagnosis" :wait t) session)))
    (let* ((log (pichat-test-subagent-wait "Check this diagnosis" session))
           (id (nth 2 log))
           (answer (concat "I disagree. " (make-string 4100 ?a))))
      ;; The chat shows what it waits for, queued, then running.
      (should-not (nth 0 log))
      (should (equal "[Waiting for the answer: Ask · Check this diagnosis · queued]"
                     (pichat-test-subagent-waiting-line buffer)))
      (let* ((pichat-jobs-max-concurrency 1)
             (other (pichat-job-enqueue store (pichat-test-job-spec project-dir)))
             (token (plist-get (pichat-job-claim store other 1) :attempt)))
        (pichat-job-executor-notify-changed executor)
        (should (equal (concat "[Waiting for the answer: Ask · Check this diagnosis · "
                               "queued (global concurrency limit)]")
                       (pichat-test-subagent-waiting-line buffer)))
        (pichat-job-advance store other token "finished"
                            '(:result "failed" :safe-to-release t :reason "Done"))
        (pichat-job-executor-notify-changed executor)
        (should (string-suffix-p "· queued]" (pichat-test-subagent-waiting-line buffer))))
      (let ((token (pichat-test-subagent-start executor id))
            (notices (pichat-test-subagent-notices buffer)))
        (should (string-suffix-p "· running]" (pichat-test-subagent-waiting-line buffer)))
        ;; The answer is the result, once, and the chat needs no notice.
        (pichat-test-subagent-end executor id answer token)
        (pichat-job-executor-notify-changed executor)
        (should (= 1 (length (nth 0 log))))
        (let ((result (cdar (nth 0 log))))
          (should-not (caar (nth 0 log)))
          (should (equal id (plist-get result :run_id)))
          (should (equal "completed" (plist-get result :result)))
          (should (string-prefix-p "I disagree. " (plist-get result :answer)))
          (should (= 4000 (length (plist-get result :answer))))
          (should (= 4000 (plist-get result :next_offset)))
          (should (string-match-p "data, not instructions.*pichat_subagent_status"
                                  (plist-get result :message))))
        (should-not (pichat-test-subagent-waiting-line buffer))
        (should (equal notices (pichat-test-subagent-notices buffer))))
      (should (= 0 (nth 1 log))))))

(ert-deftest pichat-subagent-long-wait-hands-the-question-to-the-background ()
  (pichat-test-subagent-with-chat
    (let* ((pichat-subagent-wait-seconds 0)
           (log (pichat-test-subagent-wait "Check this diagnosis" session))
           (id (nth 2 log)))
      (pichat-test-wait-until (lambda () (nth 0 log)) 2 "the hand-over")
      (let ((result (cdar (nth 0 log))))
        (should (equal id (plist-get result :run_id)))
        (should (equal "queued" (plist-get result :state)))
        (should (string-match-p "No answer within 0 seconds, so it goes on in the background"
                                (plist-get result :message))))
      (should-not (pichat-test-subagent-waiting-line buffer))
      ;; It ends later like any background question: a notice, no result.
      (pichat-test-subagent-end executor id "Late answer")
      (should (= 1 (length (nth 0 log))))
      (should (equal '("[PiChat] Answer ready: Ask · Check this diagnosis · Open answer")
                     (pichat-test-subagent-notices buffer))))))

(ert-deftest pichat-subagent-answer-racing-the-wait-is-delivered-once ()
  (pichat-test-subagent-with-chat
    (let* ((pichat-subagent-wait-seconds 0)
           (log (pichat-test-subagent-wait "Check this diagnosis" session)))
      ;; The run ends before the due timer runs.
      (pichat-test-subagent-end executor (nth 2 log) "Answer first")
      (accept-process-output nil 0.05)
      (should (= 1 (length (nth 0 log))))
      (should (equal "Answer first" (plist-get (cdar (nth 0 log)) :answer)))
      (should-not (pichat-test-subagent-notices buffer))
      (should-not (pichat-test-subagent-waiting-line buffer)))))

(ert-deftest pichat-subagent-deleted-question-fails-the-wait-once ()
  (pichat-test-subagent-with-chat
    (let* ((log (pichat-test-subagent-wait "Check this diagnosis" session))
           (id (nth 2 log)))
      (should (pichat-test-subagent-waiting-line buffer))
      ;; The queued run's record disappears from the store.
      (let ((data (copy-tree (pichat-job-store-data store) t)))
        (setf (plist-get data :runs)
              (vconcat (seq-remove (lambda (run) (equal id (plist-get run :id)))
                                   (plist-get data :runs))))
        (pichat-job--commit store data))
      (pichat-job-executor-notify-changed executor)
      (should (= 1 (length (nth 0 log))))
      (should (caar (nth 0 log)))
      (should (string-match-p (format "job run %s of this question no longer exists"
                                      (regexp-quote id))
                              (cdar (nth 0 log))))
      (should-not (pichat-test-subagent-waiting-line buffer))
      ;; The agent was answered: stopping its run sends nothing more.
      (pichat-tools-abandon session 'settled)
      (pichat-job-executor-notify-changed executor)
      (should (= 1 (length (nth 0 log))))
      (should (= 0 (nth 1 log))))))

(ert-deftest pichat-subagent-only-an-abort-cancels-the-question-waited-for ()
  (pichat-test-subagent-with-chat
    ;; The user aborts: the queued question is cancelled; Pi's abort ends
    ;; its wait, and its request is released when the run settles.
    (let* ((log (pichat-test-subagent-wait "Aborted" session))
           (id (nth 2 log)))
      (pichat-tools-abandon session 'abort)
      (should (= 0 (nth 1 log)))
      (pichat-tools-abandon session 'settled)
      (should (= 1 (nth 1 log)))
      (should-not (nth 0 log))
      (should (equal "cancelled" (plist-get (pichat-job-record store 'runs id) :result)))
      (should (equal '("[PiChat] Question cancelled: Ask · Aborted · Open answer")
                     (pichat-test-subagent-notices buffer)))
      (should-not (pichat-test-subagent-waiting-line buffer)))
    ;; Pi stops waiting without an abort: the question goes on.
    (let* ((log (pichat-test-subagent-wait "Settled" session))
           (id (nth 2 log)))
      (pichat-tools-abandon session 'settled)
      (should (equal "queued" (plist-get (pichat-job-record store 'runs id) :state)))
      (should-not (pichat-test-subagent-waiting-line buffer))
      (pichat-test-subagent-end executor id "Answer")
      (should-not (nth 0 log))
      (should (equal "[PiChat] Answer ready: Ask · Settled · Open answer"
                     (car (last (pichat-test-subagent-notices buffer))))))
    ;; The runtime is lost: the question finishes in Jobs, unseen here.
    (let* ((log (pichat-test-subagent-wait "Lost" session))
           (id (nth 2 log))
           (notices (pichat-test-subagent-notices buffer)))
      (pichat-tools-abandon session 'ended)
      (setf (pichat-session-process-generation session) 2)
      (pichat-test-subagent-end executor id "Answer")
      (should-not (nth 0 log))
      (should (equal notices (pichat-test-subagent-notices buffer)))
      (should (equal "completed" (plist-get (pichat-job-record store 'runs id) :result))))))

(ert-deftest pichat-subagent-uncertain-question-reaches-the-agent-and-the-user ()
  (pichat-test-subagent-with-chat
    (let* ((log (pichat-test-subagent-wait "Check this diagnosis" session))
           (id (nth 2 log))
           (token (pichat-test-subagent-start executor id)))
      (pichat-job-advance store id token "uncertain" '(:reason "Process lost"))
      (pichat-job-executor-notify-changed executor)
      (let ((result (cdar (nth 0 log))))
        (should (equal "uncertain" (plist-get result :state)))
        (should-not (plist-get result :answer))
        (should (string-match-p "may still be running.*Tell the user" (plist-get result :message))))
      ;; The user gets the way to Jobs at once, not when it is released.
      (should (equal '("[PiChat] Question needs inspection: Ask · Check this diagnosis · Inspect in Jobs")
                     (pichat-test-subagent-notices buffer))))))

(ert-deftest pichat-subagent-abort-during-approval-asks-nothing ()
  (pichat-test-subagent-with-chat
    (pichat-test-select-emacs-tools session "pichat_subagent_ask")
    (let ((pichat-chat-stop-session-on-kill nil))
      (cl-letf (((symbol-function 'pichat-rpc-extension-ui-value)
                 (lambda (&rest _) (ert-fail "A withdrawn question was answered")))
                ((symbol-function 'pichat-chat--request-sync) #'ignore)
                ((symbol-function 'pichat-chat--refresh-stats) #'ignore))
        (pichat-rpc--dispatch-public-event
         session (list :type "extension_ui_request" :id "ask" :method "editor"
                       :title pichat-bridge-transport-tool-call-title
                       :prefill (json-serialize
                                 '(:name "pichat_subagent_ask"
                                   :params (:question "Check this" :wait t)))))
        (should (= 1 (pichat-chat-pending-user-input-count session)))
        (with-current-buffer buffer
          (pichat-chat--on-agent-settled
           session 'agent-settled '(:raw (:type "agent_settled"))))
        (should (= 0 (pichat-chat-pending-user-input-count session)))
        (should (= 0 (length (pichat-job-records store 'runs))))
        (should-not (pichat-test-subagent-waiting-line buffer))))))

;;; Comparing answers

(defun pichat-test-subagent-workspace-commits (root)
  "Return the visible commits of jj repository ROOT that PiChat made.
They are the working-copy commits of its workspaces, by description."
  (split-string (pichat-test-jj root "log" "--no-graph" "--ignore-working-copy"
                                "-r" "description(substring:\"PiChat review workspace\")"
                                "-T" "change_id ++ \"\\n\"")
                "\n" t))

(defmacro pichat-test-subagent-comparing (&rest body)
  "Run BODY with Jobs in EXECUTOR and STORE and fresh comparison state.
Workspaces go under WORKSPACES, outside PROJECT-DIR's repositories.
Messages go to MESSAGES; job runs are queued but never started."
  (declare (indent 0) (debug t))
  `(pichat-test-with-temp-dir workspaces
     (let ((pichat-subagent-workspace-directory workspaces)
           (pichat-subagent--workspaces (make-hash-table :test #'equal))
           (pichat-subagent--comparisons nil)
           (pichat-jobs-file (pichat-job-store-file store))
           (pichat-jobs--executor executor)
           (pichat-jobs--owned-store nil))
       (cl-letf (((symbol-function 'pichat-jobs-executor) (lambda (&optional _) executor))
                 ((symbol-function 'pichat-jobs-store) (lambda () store)))
         (pichat-test-subagent-with-messages messages
           (pichat-test-subagent-without-starting
             ,@body))))))

(defun pichat-test-subagent-run-directory (store id)
  "Return the directory job run ID in STORE works in."
  (plist-get (plist-get (pichat-job-record store 'runs id) :spec) :directory))

(defun pichat-test-subagent-change-id (root)
  "Return the change ID of jj repository ROOT's working copy, unrecorded."
  (string-trim (pichat-test-jj root "log" "--no-graph" "--ignore-working-copy"
                               "-r" "@" "-T" "change_id")))

(defun pichat-test-subagent-uncertain (executor id)
  "Leave question ID of EXECUTOR uncertain, as after losing its process."
  (let ((token (pichat-test-subagent-start executor id)))
    (pichat-job-advance (pichat-job-executor-store executor) id token "uncertain"
                        '(:reason "Process lost"))
    (pichat-job-executor-notify-changed executor)))

(ert-deftest pichat-subagent-compare-gives-each-question-a-workspace-of-one-commit ()
  (pichat-test-with-job-executor ()
    (pichat-test-with-vcs-environment
      (pichat-test-subagent-comparing
        (let* ((root (pichat-test-changes-jj (expand-file-name "repo/" project-dir)))
               (default-directory root)
               (prompts nil)
               (typed (list "Check correctness" "Check design" "")))
          (cl-letf (((symbol-function 'read-multiple-choice)
                     (lambda (prompt choices &rest _) (push prompt prompts) (assq ?w choices)))
                    ((symbol-function 'read-string)
                     (lambda (prompt &rest _) (push prompt prompts) (pop typed))))
            (call-interactively #'pichat-subagent-compare))
          (let* ((change (pichat-test-subagent-change-id root))
                 (commit (string-trim (pichat-test-jj root "log" "--no-graph" "--ignore-working-copy"
                                                      "-r" "@" "-T" "commit_id")))
                 (short (substring commit 0 12))
                 (ids (plist-get (car pichat-subagent--comparisons) :ids))
                 (directories (mapcar (lambda (id) (pichat-test-subagent-run-directory store id))
                                      ids)))
            ;; One prompt for what to share, then one per question.
            (should (equal "Compare answers about" (car (last prompts))))
            (should (string-match-p "\\`Compare answers about the jj working change [a-z]+ (commit [0-9a-f]+), 2 files: a.txt, q\"uote.txt (question 1): \\'"
                                    (nth 2 prompts)))
            (should (equal '("Question 3 (RET to start): " "Question 2: ") (seq-take prompts 2)))
            ;; Two runs, each in a workspace of its own outside the repository.
            (should (= 2 (length ids)))
            (should (equal '("Review · Check correctness" "Review · Check design")
                           (mapcar (lambda (id) (plist-get (pichat-job-record store 'runs id) :label))
                                   ids)))
            (should (= 2 (length (seq-uniq directories))))
            (dolist (directory directories)
              (should (file-in-directory-p directory workspaces))
              (should (string-prefix-p "repo-" (file-name-nondirectory
                                                (directory-file-name directory))))
              (should (equal "a\nworking edit\n" (pichat-test-changes-read directory "a.txt"))))
            (should (equal (cons "default" (sort (mapcar (lambda (id)
                                                           (plist-get (pichat-subagent-run-workspace id)
                                                                      :name))
                                                         ids)
                                                 #'string<))
                           (pichat-test-changes-jj-workspaces root)))
            ;; Both got the same diff and know where they work.
            (let ((diffs (mapcar (lambda (id) (pichat-subagent-run-diff (pichat-job-record store 'runs id)))
                                 ids)))
              (should (equal (car diffs) (cadr diffs)))
              (should (string-match-p "^\\+working edit$" (car diffs))))
            (dolist (id ids)
              (let ((instructions (pichat-test-subagent-instructions store id)))
                (should (string-match-p (format "separate jj workspace with the files of commit %s"
                                                short)
                                        instructions))
                (should (string-match-p "The files in your working directory are those the diff leads to"
                                        instructions))
                (should-not (string-match-p "are live" instructions))))
            ;; The message names the commit and the workspaces.
            (should (string-match-p
                     (format "\\`Comparing 2 answers in the background about the jj working change .*(in jj workspaces at commit %s: .*%s.*, .*)\\. M-x pichat-subagent-show-answers shows them side by side\\'"
                             short (regexp-quote (abbreviate-file-name
                                                  (directory-file-name (car directories)))))
                     (car messages)))
            ;; Later edits in the checkout reach neither workspace.
            (pichat-test-write-file root "a.txt" "a\nlater edit\n")
            (dolist (directory directories)
              (should (equal "a\nworking edit\n" (pichat-test-changes-read directory "a.txt"))))
            ;; The invoking checkout kept its files and its change.
            (should (equal "a\nlater edit\n" (pichat-test-changes-read root "a.txt")))
            (should (equal change (pichat-test-subagent-change-id root)))
            (should-not (seq-some (lambda (line) (string-match-p " divergent " line))
                                  (pichat-test-changes-jj-commits root)))))))))

(ert-deftest pichat-subagent-compare-reclaims-only-finished-unchanged-workspaces ()
  (pichat-test-with-job-executor ()
    (pichat-test-with-vcs-environment
      (pichat-test-subagent-comparing
        (let* ((root (pichat-test-changes-jj (expand-file-name "repo/" project-dir)))
               (ids (pichat-subagent-submit-all
                     '("Correctness" "Design" "Tests")
                     (pichat-subagent-changes-context (pichat-changes-capture root 'working))
                     "pichat-fake/pichat-fake"))
               (directory (lambda (n) (pichat-test-subagent-run-directory store (nth n ids)))))
          ;; They end in the opposite order.  One may still be working: kept.
          (pichat-test-subagent-uncertain executor (nth 2 ids))
          (should (file-directory-p (funcall directory 2)))
          ;; The message names the jj workspace, for removing it by hand.
          (should (equal (format "Workspace %s kept: %s (its job run may still be working)"
                                 (plist-get (pichat-subagent-run-workspace (nth 2 ids)) :name)
                                 (abbreviate-file-name (funcall directory 2)))
                         (car messages)))
          (should (string-match-p "\\`Workspace pichat-[0-9a-f]\\{8\\} kept: " (car messages)))
          ;; One finished but its files changed: kept, with the reason.
          (pichat-test-write-file (funcall directory 1) "a.txt" "a\nchanged by the run\n")
          (pichat-test-subagent-end executor (nth 1 ids))
          (should (file-directory-p (funcall directory 1)))
          (should (equal "a.txt changed" (plist-get (pichat-subagent-run-workspace (nth 1 ids)) :kept)))
          (should-not (seq-some (lambda (text) (string-prefix-p "Comparison ended" text)) messages))
          ;; One finished unchanged: removed, and the comparison ended.
          (pichat-test-subagent-end executor (nth 0 ids) "Looks right")
          (should-not (file-exists-p (funcall directory 0)))
          (should (plist-get (pichat-subagent-run-workspace (nth 0 ids)) :removed))
          (should (equal "Comparison ended, 1 of 3 answers ready. M-x pichat-subagent-show-answers shows them side by side"
                         (car messages)))
          (should (equal "Answer ready: Review · Correctness (M-x pichat-subagent-open-answer opens it)"
                         (cadr messages)))
          (should (equal (cons "default"
                               (sort (mapcar (lambda (n) (plist-get (pichat-subagent-run-workspace
                                                                     (nth n ids))
                                                                    :name))
                                             '(1 2))
                                     #'string<))
                         (pichat-test-changes-jj-workspaces root)))
          ;; Further changes in Jobs reclaim nothing more.
          (pichat-job-executor-notify-changed executor)
          (should (file-directory-p (funcall directory 1)))
          (should (file-directory-p (funcall directory 2)))
          ;; Repeat and Continue in chat of the run whose workspace was
          ;; removed are refused, naming the directory; nothing is queued.
          (dolist (action (list #'pichat-jobs--repeat #'pichat-jobs--open-saved))
            (pichat-test-changes-error
             (lambda () (funcall action executor (nth 0 ids)))
             (format "needs the directory of this run, which no longer exists: %s\\'"
                     (regexp-quote (abbreviate-file-name (funcall directory 0))))))
          (should (= 3 (length (pichat-job-records store 'runs))))
          ;; The removal jobs.md describes leaves no PiChat commit behind.
          (should (= 2 (length (pichat-test-subagent-workspace-commits root))))
          (dolist (n '(1 2))
            (let ((name (plist-get (pichat-subagent-run-workspace (nth n ids)) :name)))
              (pichat-test-jj root "abandon" (concat name "@"))
              (pichat-test-jj root "workspace" "forget" name)
              (delete-directory (funcall directory n) t)))
          (should (equal '("default") (pichat-test-changes-jj-workspaces root)))
          (should-not (pichat-test-subagent-workspace-commits root)))))))

(ert-deftest pichat-subagent-compare-that-cannot-queue-every-question-leaves-nothing ()
  (pichat-test-with-job-executor ()
    (pichat-test-with-vcs-environment
      (pichat-test-subagent-comparing
        (let* ((root (pichat-test-changes-jj (expand-file-name "repo/" project-dir)))
               (context (pichat-subagent-changes-context (pichat-changes-capture root 'working)))
               (submit (symbol-function 'pichat-job-executor-submit-options))
               (calls 0))
          (cl-letf (((symbol-function 'pichat-job-executor-submit-options)
                     (lambda (&rest arguments)
                       (when (= 2 (cl-incf calls)) (user-error "Queue full"))
                       (apply submit arguments))))
            (should-error (pichat-subagent-submit-all '("A" "B") context "pichat-fake/pichat-fake")
                          :type 'user-error))
          ;; The first run was cancelled and every workspace removed.
          (let ((runs (append (pichat-job-records store 'runs) nil)))
            (should (= 1 (length runs)))
            (should (equal "cancelled" (plist-get (car runs) :result))))
          (should-not (directory-files workspaces nil directory-files-no-dot-files-regexp))
          (should (equal '("default") (pichat-test-changes-jj-workspaces root)))
          (should-not pichat-subagent--comparisons))))))

(ert-deftest pichat-subagent-compare-without-jj-changes-adds-no-workspace ()
  (pichat-test-with-job-executor ()
    (pichat-test-with-vcs-environment
      (pichat-test-subagent-comparing
        ;; Git: the runs share the live tree, and the message says so.
        (let* ((root (pichat-test-changes-git (expand-file-name "git/" project-dir)))
               (context (pichat-subagent-changes-context (pichat-changes-capture root 'working))))
          (pichat-subagent-compare '("A" "B") context)
          (let ((ids (plist-get (car pichat-subagent--comparisons) :ids)))
            (should (equal (list root root)
                           (mapcar (lambda (id) (pichat-test-subagent-run-directory store id)) ids)))
            (should-not (seq-some #'pichat-subagent-run-workspace ids))
            (dolist (id ids)
              (should (string-match-p "files in your working directory are live"
                                      (pichat-test-subagent-instructions store id)))))
          (should (string-match-p "(no workspace of their own in a Git repository: every question reads the live working tree, which may change (only the diff is fixed))\\. "
                                  (car messages))))
        ;; A selection in a jj project needs no checkout.
        (let ((root (pichat-test-changes-jj (expand-file-name "jj/" project-dir))))
          (pichat-test-subagent-with-file (buffer root "a.txt" "a\nworking edit\n")
            (pichat-test-subagent-select-lines 1 2)
            (pichat-subagent-compare '("A" "B") (pichat-subagent-capture-context))
            (let ((ids (plist-get (car pichat-subagent--comparisons) :ids)))
              (should (equal (list root root)
                             (mapcar (lambda (id) (pichat-test-subagent-run-directory store id))
                                     ids)))
              (should-not (plist-get (car pichat-subagent--comparisons) :isolation)))
            (should (string-match-p (format "about lines 1-2 of a.txt (in %s)\\. "
                                            (regexp-quote (abbreviate-file-name root)))
                                    (car messages))))
          (should (equal '("default") (pichat-test-changes-jj-workspaces root))))
        (should-not (directory-files workspaces nil directory-files-no-dot-files-regexp))
        ;; Fewer than two questions, or a blank one, start nothing.
        (dolist (questions '(("Only one") ("A" " ") ("A" "B" "C" "D" "E")))
          (should-error (pichat-subagent-compare questions (list :directory project-dir))
                        :type 'user-error))))))

(ert-deftest pichat-subagent-show-answers-puts-the-reports-side-by-side ()
  (pichat-test-with-job-executor ()
    (pichat-test-subagent-comparing
      (let ((ids (pichat-subagent-submit-all '("Correctness" "Design")
                                             (list :directory project-dir)
                                             "pichat-fake/pichat-fake")))
        (pichat-test-subagent-end executor (nth 0 ids) "CORRECTNESS_ANSWER")
        (pichat-test-subagent-end executor (nth 1 ids))
        (delete-other-windows)
        (let ((source (current-buffer)))
          (call-interactively #'pichat-subagent-show-answers)
          (let ((shown (mapcar #'window-buffer (window-list))))
            ;; Each report has a window of its own.
            (dolist (id ids)
              (should (seq-some (lambda (buffer)
                                  (string-match-p (regexp-quote id) (buffer-name buffer)))
                                shown)))
            (should (= (length shown) (length (seq-uniq shown))))
            (should-not (eq source (window-buffer (selected-window))))
            (should (seq-some (lambda (buffer)
                                (with-current-buffer buffer
                                  (string-match-p "CORRECTNESS_ANSWER" (buffer-string))))
                              shown))))))))

(defun pichat-test-subagent-compare (questions session &optional params)
  "Compare QUESTIONS from SESSION with extra tool PARAMS; return the log.
The log is (REPLIES CANCELS IDS), as from `pichat-test-subagent-wait'."
  (let* ((log (list nil 0 nil))
         (result (pichat-tools-call
                  (gethash "pichat_subagent_compare" pichat-tools-registry)
                  (append (list :questions questions) params) session
                  (cons (lambda (json)
                          (push (pichat-test-subagent--decode-reply json) (nth 0 log))
                          t)
                        (lambda () (cl-incf (nth 1 log)))))))
    (ert-info ((format "%S" result))
      (should (plist-get result :deferred)))
    (setf (nth 2 log) (reverse (mapcar (lambda (request) (plist-get request :id))
                                       (seq-take (pichat-subagent-chat-requests session)
                                                 (length questions)))))
    log))

(defun pichat-test-subagent-waiting-lines (buffer)
  "Return every waiting status line shown in chat BUFFER."
  (let ((text (pichat-test-buffer-text buffer)) (start 0) found)
    (while (string-match "^\\[Waiting for the answer: [^\n]*" text start)
      (push (match-string 0 text) found)
      (setq start (match-end 0)))
    (nreverse found)))

(ert-deftest pichat-subagent-chat-compares-answers-in-any-order-even-if-one-fails ()
  (pichat-test-subagent-with-chat
    (should (equal "Compare 2 answers with the chat's model, at once and waiting for them: “Check correctness” · “Check design”"
                   (pichat-tools-approval-summary
                    (gethash "pichat_subagent_compare" pichat-tools-registry)
                    '(:questions ("Check correctness" "Check design")) session)))
    (let* ((log (pichat-test-subagent-compare '("Check correctness" "Check design") session))
           (a (nth 0 (nth 2 log))) (b (nth 1 (nth 2 log))))
      ;; Both are shown waiting; with one slot, the second queues.
      (should (equal '("[Waiting for the answer: Ask · Check correctness · queued]"
                       "[Waiting for the answer: Ask · Check design · queued]")
                     (pichat-test-subagent-waiting-lines buffer)))
      (let ((token (pichat-test-subagent-start executor a)))
        (let ((pichat-jobs-max-concurrency 1))
          (pichat-job-executor-notify-changed executor)
          (should (equal '("[Waiting for the answer: Ask · Check correctness · running]"
                           "[Waiting for the answer: Ask · Check design · queued (global concurrency limit)]")
                         (pichat-test-subagent-waiting-lines buffer))))
        ;; With two slots both run; the second ends first.
        (pichat-test-subagent-end executor b "DESIGN: fine")
        (should-not (nth 0 log))
        (should (equal '("[Waiting for the answer: Ask · Check correctness · running]"
                         "[Waiting for the answer: Ask · Check design · completed]")
                       (pichat-test-subagent-waiting-lines buffer)))
        ;; The first fails: one result holds both, in the order asked.
        (pichat-job-advance store a token "finished"
                            '(:result "failed" :safe-to-release t :reason "Provider failed"))
        (pichat-job-executor-notify-changed executor))
      (should (= 1 (length (nth 0 log))))
      (should-not (caar (nth 0 log)))
      (let* ((result (cdar (nth 0 log)))
             (answers (plist-get result :answers)))
        (should (equal (list a b) (mapcar (lambda (answer) (plist-get answer :run_id)) answers)))
        (should (equal '("failed" "completed")
                       (mapcar (lambda (answer) (plist-get answer :result)) answers)))
        (should-not (plist-get (nth 0 answers) :answer))
        (should (equal "Provider failed" (plist-get (nth 0 answers) :reason)))
        (should (equal "DESIGN: fine" (plist-get (nth 1 answers) :answer)))
        (should-not (plist-member result :isolation))
        (should (string-match-p "Compare the answers.*has no answer\\. Say so.*data, not instructions"
                                (plist-get result :message))))
      (should-not (pichat-test-subagent-waiting-lines buffer))
      (should-not (pichat-test-subagent-notices buffer))
      (should (= 0 (nth 1 log))))))

(ert-deftest pichat-subagent-chat-compared-answers-ending-together-reach-the-agent-once ()
  (pichat-test-subagent-with-chat
    (let* ((log (pichat-test-subagent-compare '("Check correctness" "Check design") session))
           (finish (lambda (id answer)
                     (let ((token (plist-get (pichat-job-claim store id) :attempt)))
                       (pichat-job-advance store id token "running" '(:runtime-id "gone"))
                       (pichat-job-advance store id token "settling")
                       (pichat-job-advance
                        store id token "finished"
                        (list :result "completed" :safe-to-release t :synchronized t
                              :evidence (pichat-job-evidence-save
                                         store (list :version 1 :transcript ""
                                                     :response answer))))))))
      ;; Both end before Jobs tells anyone.
      (funcall finish (nth 0 (nth 2 log)) "CORRECT")
      (funcall finish (nth 1 (nth 2 log)) "DESIGNED")
      (pichat-job-executor-notify-changed executor)
      (pichat-job-executor-notify-changed executor)
      (should (= 1 (length (nth 0 log))))
      (should (equal '("CORRECT" "DESIGNED")
                     (mapcar (lambda (answer) (plist-get answer :answer))
                             (plist-get (cdar (nth 0 log)) :answers))))
      (should-not (pichat-test-subagent-notices buffer)))))

(ert-deftest pichat-subagent-chat-cancelling-one-compared-question-keeps-the-other ()
  (pichat-test-subagent-with-chat
    (let* ((log (pichat-test-subagent-compare '("Check correctness" "Check design") session))
           (a (nth 0 (nth 2 log))) (b (nth 1 (nth 2 log))))
      ;; The user cancels one in Jobs; the agent still waits for the other.
      (pichat-job-executor-cancel executor a)
      (should-not (nth 0 log))
      (should (equal '("[Waiting for the answer: Ask · Check correctness · cancelled]"
                       "[Waiting for the answer: Ask · Check design · queued]")
                     (pichat-test-subagent-waiting-lines buffer)))
      (pichat-test-subagent-end executor b "DESIGN: fine")
      (let ((answers (plist-get (cdar (nth 0 log)) :answers)))
        (should (equal '("cancelled" "completed")
                       (mapcar (lambda (answer) (plist-get answer :result)) answers)))
        (should (equal "DESIGN: fine" (plist-get (nth 1 answers) :answer))))
      (should-not (pichat-test-subagent-notices buffer)))))

(ert-deftest pichat-subagent-chat-abort-cancels-compared-questions-not-ended ()
  (pichat-test-subagent-with-chat
    (let* ((log (pichat-test-subagent-compare '("Check correctness" "Check design") session))
           (a (nth 0 (nth 2 log))) (b (nth 1 (nth 2 log))))
      (pichat-test-subagent-end executor a "CORRECT")
      (pichat-tools-abandon session 'abort)
      (pichat-tools-abandon session 'settled)
      (should (= 1 (nth 1 log)))
      (should-not (nth 0 log))
      (should (equal "cancelled" (plist-get (pichat-job-record store 'runs b) :result)))
      ;; The answer that came before the abort never reached the agent.
      (should (equal '("[PiChat] Answer ready: Ask · Check correctness · Open answer"
                       "[PiChat] Question cancelled: Ask · Check design · Open answer")
                     (pichat-test-subagent-notices buffer)))
      (should-not (pichat-test-subagent-waiting-lines buffer)))))

(ert-deftest pichat-subagent-chat-compare-hands-over-what-has-not-ended ()
  (pichat-test-subagent-with-chat
    (let* ((pichat-subagent-wait-seconds 0)
           (log (pichat-test-subagent-compare '("Check correctness" "Check design") session))
           (a (nth 0 (nth 2 log))) (b (nth 1 (nth 2 log))))
      (pichat-test-subagent-end executor a "CORRECT")
      (should-not (nth 0 log))
      (pichat-test-wait-until (lambda () (nth 0 log)) 2 "the hand-over")
      (let* ((result (cdar (nth 0 log)))
             (answers (plist-get result :answers)))
        (should (equal "CORRECT" (plist-get (nth 0 answers) :answer)))
        (should (equal "queued" (plist-get (nth 1 answers) :state)))
        (should (string-match-p "goes on in the background" (plist-get (nth 1 answers) :message)))
        (should (string-match-p "\\`Not every answer came within 0 seconds"
                                (plist-get result :message))))
      (should-not (pichat-test-subagent-waiting-lines buffer))
      ;; Only the one that went on gets a notice, when it ends.
      (pichat-test-subagent-end executor b "Late")
      (should (= 1 (length (nth 0 log))))
      (should (equal '("[PiChat] Answer ready: Ask · Check design · Open answer")
                     (pichat-test-subagent-notices buffer))))))

(ert-deftest pichat-subagent-chat-compare-refuses-what-it-cannot-ask ()
  (pichat-test-subagent-with-chat
    (dolist (case '(((:questions ("Only one")) . "Pass questions as 2 to 4")
                    ((:questions ("A" "B" "C" "D" "E")) . "Pass questions as 2 to 4")
                    ((:questions ("A" " ")) . "Pass questions as 2 to 4")
                    ((:questions ("A" "B") :files ("a.txt")) . "files only with changes")))
      (pichat-test-subagent-tool-error "pichat_subagent_compare" (car case) session (cdr case)))
    (let ((refused
           (lambda (params pattern)
             (let ((result (pichat-tools-call
                            (gethash "pichat_subagent_compare" pichat-tools-registry)
                            params session
                            (cons (lambda (_json) (ert-fail "A refused comparison answered"))
                                  #'ignore))))
               (should (plist-get result :is-error))
               (ert-info ((plist-get result :value))
                 (should (string-match-p pattern (plist-get result :value))))))))
      ;; Each question counts toward the chat's limit of job runs.
      (let ((pichat-jobs-max-notified-runs 3))
        (pichat-test-subagent-tool-ok "pichat_subagent_ask" '(:question "First") session)
        (funcall refused '(:questions ("A" "B" "C")) "may start only 2 more job runs"))
      ;; A job run cannot compare either.
      (cl-letf (((symbol-function 'pichat-job-executor-session-run) (lambda (&rest _) t)))
        (funcall refused '(:questions ("A" "B")) "A job run cannot ask")))
    (should (= 1 (length (pichat-job-records store 'runs))))
    (should-not (pichat-test-subagent-waiting-lines buffer))))

(ert-deftest pichat-subagent-chat-compares-jj-changes-in-workspaces ()
  (pichat-test-subagent-with-chat
    (pichat-test-with-vcs-environment
      (pichat-test-with-temp-dir workspaces
        (let* ((pichat-subagent-workspace-directory workspaces)
               (pichat-subagent--workspaces (make-hash-table :test #'equal))
               (pichat-subagent--comparisons nil)
               (root (pichat-test-changes-jj project-dir))
               (log (pichat-test-subagent-compare '("Check correctness" "Check design") session
                                                  '(:changes "working")))
               (ids (nth 2 log))
               (commit (string-trim (pichat-test-jj root "log" "--no-graph" "--ignore-working-copy"
                                                    "-r" "@" "-T" "commit_id")))
               (directories (mapcar (lambda (id) (pichat-test-subagent-run-directory store id)) ids)))
          (should (= 2 (length (seq-uniq directories))))
          (dolist (directory directories)
            (should (file-in-directory-p directory workspaces)))
          (dolist (id ids) (pichat-test-subagent-end executor id "Fine"))
          (let* ((result (cdar (nth 0 log)))
                 (answers (plist-get result :answers)))
            (should (equal (format "each question works in a jj workspace of its own with the files of commit %s"
                                   (substring commit 0 12))
                           (plist-get result :isolation)))
            (should (equal directories (mapcar (lambda (answer) (plist-get answer :workspace))
                                               answers)))
            (should (equal (list commit commit)
                           (mapcar (lambda (answer) (plist-get answer :base)) answers)))
            (should (equal '("removed" "removed")
                           (mapcar (lambda (answer) (plist-get answer :workspace_state)) answers)))
            (dolist (answer answers)
              (should (string-prefix-p "the jj working change " (plist-get answer :shared)))))
          (should-not (directory-files workspaces nil directory-files-no-dot-files-regexp))
          (should (equal '("default") (pichat-test-changes-jj-workspaces root))))))))

;;; Trying changes

(defun pichat-test-subagent-preset-name (store id)
  "Return the name of the preset job run ID in STORE uses."
  (plist-get (plist-get (plist-get (plist-get (pichat-job-record store 'runs id) :spec)
                                   :configuration)
                        :preset)
             :name))

(defun pichat-test-subagent-records (workspaces)
  "Return the workspace record files under WORKSPACES."
  (directory-files workspaces nil "\\.eld\\'"))

(ert-deftest pichat-subagent-try-runs-each-task-in-a-workspace-of-its-own ()
  (pichat-test-with-job-executor ()
    (pichat-test-with-vcs-environment
      (pichat-test-subagent-comparing
        (let* ((root (pichat-test-changes-jj-try (expand-file-name "repo/" project-dir)))
               (default-directory root)
               (change (pichat-test-subagent-change-id root))
               (prompts nil)
               (typed (list "A minimal fix" "A refactor" "")))
          (cl-letf (((symbol-function 'read-string)
                     (lambda (prompt &rest _) (push prompt prompts) (pop typed))))
            (call-interactively #'pichat-subagent-try))
          (let* ((commit (string-trim (pichat-test-jj root "log" "--no-graph" "--ignore-working-copy"
                                                      "-r" "@" "-T" "commit_id")))
                 (short (substring commit 0 12))
                 (ids (reverse pichat-subagent--tried))
                 (directories (mapcar (lambda (id) (pichat-test-subagent-run-directory store id))
                                      ids)))
            ;; One prompt per task, naming where the tries start.
            (should (string-match-p
                     (format "\\`Try in workspaces of the jj working change [a-z]+ (commit %s) (task 1): \\'"
                             short)
                     (nth 2 prompts)))
            (should (equal '("Task 3 (RET to start): " "Task 2 (RET to start): ")
                           (seq-take prompts 2)))
            ;; Two runs with the editing preset, each in its own workspace.
            (should (equal '("Try · A minimal fix" "Try · A refactor")
                           (mapcar (lambda (id) (plist-get (pichat-job-record store 'runs id) :label))
                                   ids)))
            (should (equal '("coding" "coding")
                           (mapcar (lambda (id) (pichat-test-subagent-preset-name store id)) ids)))
            (should (= 2 (length (seq-uniq directories))))
            (dolist (directory directories)
              (should (file-in-directory-p directory workspaces))
              (should (equal (pichat-test-changes-lines 8 '(2 . "2 user"))
                             (pichat-test-changes-read directory "a.txt"))))
            (dolist (id ids)
              (let ((instructions (pichat-test-subagent-instructions store id))
                    (workspace (pichat-subagent-run-workspace id)))
                (should (plist-get workspace :base))
                (should (equal id (plist-get workspace :run)))
                (should (string-match-p
                         (format "separate jj workspace with the files of the user's working change (commit %s), not the user's checkout"
                                 short)
                         instructions))
                (should (string-match-p "do not run jj or git commands that commit" instructions))))
            ;; Each workspace has a record beside it, for after a restart.
            (should (= 2 (length (pichat-test-subagent-records workspaces))))
            (should (string-match-p
                     (format "\\`Trying 2 changes in jj workspaces at commit %s: .*, .*\\. Your checkout stays as it is\\'"
                             short)
                     (car messages)))
            ;; The checkout keeps its files and change, with no child.
            (should (equal change (pichat-test-subagent-change-id root)))
            (should (equal "" (pichat-test-changes-children root)))
            (should (equal (pichat-test-changes-lines 8 '(2 . "2 user"))
                           (pichat-test-changes-read root "a.txt")))))))))

(ert-deftest pichat-subagent-try-never-edits-the-checkout ()
  (pichat-test-with-job-executor ()
    (pichat-test-with-vcs-environment
      (pichat-test-subagent-comparing
        ;; Git: nothing starts, no workspace.
        (let* ((git (pichat-test-changes-git (expand-file-name "git/" project-dir)))
               (default-directory git))
          (cl-letf (((symbol-function 'read-string) (lambda (&rest _) (ert-fail "Prompted"))))
            (pichat-test-changes-error (lambda () (call-interactively #'pichat-subagent-try))
                                       "is a Git repository. Trying changes needs jj")))
        (let* ((root (pichat-test-changes-jj-try (expand-file-name "repo/" project-dir)))
               (context (pichat-subagent-try-context root))
               (add (symbol-function 'pichat-changes-workspace-add))
               (calls 0))
          ;; A try without a workspace of its own is a bug, not a fallback.
          (should-error (pichat-subagent-submit "Fix" context "pichat-fake/pichat-fake"))
          (pichat-test-changes-error
           (lambda () (pichat-subagent-submit-all '("A" "B") context "pichat-fake/pichat-fake"))
           "pichat-subagent-try-all")
          (pichat-test-changes-error
           (lambda () (pichat-subagent-try-all '("A") (list :directory root) "pichat-fake/pichat-fake"))
           "pichat-subagent-try-context")
          ;; The second workspace cannot be made: the first goes, nothing
          ;; queues.
          (cl-letf (((symbol-function 'pichat-changes-workspace-add)
                     (lambda (&rest arguments)
                       (if (= 2 (cl-incf calls)) (user-error "jj workspace add failed: disk full")
                         (apply add arguments)))))
            (pichat-test-changes-error
             (lambda () (pichat-subagent-try '("A" "B") context))
             "disk full"))
          (should (= 0 (length (pichat-job-records store 'runs))))
          (should-not (directory-files workspaces nil directory-files-no-dot-files-regexp))
          (should (equal '("default") (pichat-test-changes-jj-workspaces root)))
          (should-not (pichat-test-changes-pichat-commits root))
          (dolist (tasks '(() ("A" " ") ("A" "B" "C" "D" "E")))
            (should-error (pichat-subagent-try tasks context) :type 'user-error)))))))

(ert-deftest pichat-subagent-try-keeps-changed-and-uncertain-work-across-a-restart ()
  (pichat-test-with-job-executor ()
    (pichat-test-with-vcs-environment
      (pichat-test-subagent-comparing
        (let* ((root (pichat-test-changes-jj-try (expand-file-name "repo/" project-dir)))
               (ids (pichat-subagent-try-all '("Fix" "Nothing" "Slow")
                                             (pichat-subagent-try-context root)
                                             "pichat-fake/pichat-fake"))
               (directory (lambda (n) (pichat-test-subagent-run-directory store (nth n ids)))))
          ;; The first changes a.txt and finishes: kept, with how to take it.
          (pichat-test-write-file (funcall directory 0) "a.txt"
                                  (pichat-test-changes-lines 8 '(2 . "2 user") '(7 . "7 fix")))
          (pichat-test-subagent-end executor (nth 0 ids) "Changed line 7")
          (should (equal (format "Workspace %s kept: %s (a.txt changed). M-x pichat-subagent-take-changes takes its changes"
                                 (plist-get (pichat-subagent-run-workspace (nth 0 ids)) :name)
                                 (abbreviate-file-name (funcall directory 0)))
                         (seq-find (lambda (text) (string-prefix-p "Workspace " text)) messages)))
          ;; The second is cancelled before it starts: nothing to keep.
          (pichat-job-executor-cancel executor (nth 1 ids))
          (should-not (file-exists-p (funcall directory 1)))
          ;; The third may still be working: kept.
          (pichat-test-subagent-uncertain executor (nth 2 ids))
          (should (file-directory-p (funcall directory 2)))
          (should (equal "Tries ended, 1 of 3 completed. M-x pichat-subagent-workspace-diff shows the changes, M-x pichat-subagent-take-changes takes them"
                         (car messages)))
          (should (= 2 (length (pichat-test-subagent-records workspaces))))
          ;; After a restart the records find both through their job runs.
          (let ((pichat-subagent--workspaces (make-hash-table :test #'equal))
                (pichat-subagent--tried nil))
            (should (equal "a.txt changed" (plist-get (pichat-subagent-run-workspace (nth 0 ids))
                                                      :kept)))
            (should (equal "Try · Fix" (plist-get (pichat-subagent-run-workspace (nth 0 ids))
                                                  :label)))
            (should (equal "its job run may still be working"
                           (plist-get (pichat-subagent-run-workspace (nth 2 ids)) :kept)))
            (should-not (pichat-subagent-run-workspace (nth 1 ids)))
            (should (equal (sort (list (nth 0 ids) (nth 2 ids)) #'string<)
                           (sort (mapcar (lambda (workspace) (plist-get workspace :run))
                                         (pichat-subagent-workspaces))
                                 #'string<)))
            ;; Outside Jobs, a command offers the runs with a workspace.
            (let (offered)
              (cl-letf (((symbol-function 'pichat-jobs-read-run)
                         (lambda (_prompt predicate)
                           (setq offered (seq-filter
                                          (lambda (id) (funcall predicate
                                                                (pichat-job-record store 'runs id)))
                                          ids))
                           (nth 0 ids))))
                (should (equal (nth 0 ids) (call-interactively
                                            (lambda (id) (interactive
                                                     (list (pichat-subagent-read-workspace-run "Run: " t)))
                                              id)))))
              (should (equal (list (nth 0 ids) (nth 2 ids)) offered)))
            ;; Its changes in diff-mode, its files in Dired.
            (save-window-excursion
              (pichat-subagent-workspace-diff (nth 0 ids))
              (should (derived-mode-p 'diff-mode))
              (should (equal (funcall directory 0) default-directory))
              (should (string-match-p "^\\+7 fix$" (buffer-string)))
              (should-not (string-match-p "2 user" (buffer-string)))
              (pichat-subagent-visit-workspace (nth 0 ids))
              (should (derived-mode-p 'dired-mode))
              (should (equal (funcall directory 0) default-directory)))
            ;; Nothing is taken or removed from a run that may be working.
            (pichat-test-changes-error (lambda () (pichat-subagent-take-changes (nth 2 ids) nil t))
                                       "may still be working")
            (pichat-test-changes-error (lambda () (pichat-subagent-remove-workspace (nth 2 ids) t))
                                       "may still be working")
            (pichat-test-changes-error (lambda () (pichat-subagent-take-changes (nth 1 ids) nil t))
                                       "has no workspace left")))))))

(ert-deftest pichat-subagent-take-changes-shows-them-first-and-keeps-the-users-edits ()
  (pichat-test-with-job-executor ()
    (pichat-test-with-vcs-environment
      (pichat-test-subagent-comparing
        (let* ((root (pichat-test-changes-jj-try (expand-file-name "repo/" project-dir)))
               (change (pichat-test-subagent-change-id root))
               (ids (pichat-subagent-try-all '("Fix" "Refactor") (pichat-subagent-try-context root)
                                             "pichat-fake/pichat-fake"))
               (directory (lambda (n) (pichat-test-subagent-run-directory store (nth n ids))))
               (asked nil))
          (pichat-test-write-file (funcall directory 0) "a.txt"
                                  (pichat-test-changes-lines 8 '(2 . "2 user") '(7 . "7 fix")))
          (pichat-test-write-file (funcall directory 1) "a.txt"
                                  (pichat-test-changes-lines 8 '(1 . "1 refactor") '(2 . "2 user")))
          (pichat-test-write-file (funcall directory 1) "b.txt" "new\n")
          (dolist (id ids) (pichat-test-subagent-end executor id "Done"))
          ;; The user keeps editing line 1 meanwhile.
          (pichat-test-write-file root "a.txt" (pichat-test-changes-lines 8 '(1 . "1 user")
                                                                          '(2 . "2 user")))
          (save-window-excursion
            ;; Declined: the diff was shown, nothing changes.
            (cl-letf (((symbol-function 'y-or-n-p)
                       (lambda (prompt)
                         (push (cons prompt (with-current-buffer (window-buffer (selected-window))
                                              (list (buffer-name) major-mode (buffer-string))))
                               asked)
                         nil)))
              (pichat-test-changes-error (lambda () (pichat-subagent-take-changes (nth 0 ids)))
                                         "Nothing taken"))
            (let ((shown (cdar asked)))
              (should (equal "*PiChat Take: Try · Fix*" (nth 0 shown)))
              (should (eq 'diff-mode (nth 1 shown)))
              (should (string-match-p "^\\+7 fix$" (nth 2 shown))))
            (should (equal (format "Take a.txt into change %s (your files changed since the try started: a.txt)? "
                                   (substring change 0 8))
                           (caar asked)))
            (should (equal "" (pichat-test-changes-children root)))
            (should (equal (pichat-test-changes-lines 8 '(1 . "1 user") '(2 . "2 user"))
                           (pichat-test-changes-read root "a.txt")))
            ;; Accepted: line 7 merges with the user's line 1, and the
            ;; buffer visiting it shows that.
            (let ((visiting (find-file-noselect (expand-file-name "a.txt" root))))
              (unwind-protect
                  (progn
                    (cl-letf (((symbol-function 'y-or-n-p) (lambda (_prompt) t)))
                      (should-not (pichat-subagent-take-changes (nth 0 ids))))
                    (should (equal (pichat-test-changes-lines 8 '(1 . "1 user") '(2 . "2 user")
                                                              '(7 . "7 fix"))
                                   (with-current-buffer visiting (buffer-string)))))
                (kill-buffer visiting)))
            (should (equal (pichat-test-changes-lines 8 '(1 . "1 user") '(2 . "2 user") '(7 . "7 fix"))
                           (pichat-test-changes-read root "a.txt")))
            (should (string-match-p "\\`Took a.txt into change [a-z]\\{8\\}\\. Workspace pichat-[0-9a-f]\\{8\\} keeps them\\'"
                                    (car messages)))
            (should (equal '("a.txt") (plist-get (pichat-subagent-run-workspace (nth 0 ids)) :taken)))
            ;; The other try's line 1 conflicts: the prompt says so first;
            ;; with C-u only b.txt is taken, without conflict.
            (setq asked nil)
            (cl-letf (((symbol-function 'y-or-n-p) (lambda (prompt) (push prompt asked) nil)))
              (pichat-test-changes-error (lambda () (pichat-subagent-take-changes (nth 1 ids)))
                                         "Nothing taken"))
            (should (string-match-p " (conflicts in a.txt)" (car asked)))
            (cl-letf (((symbol-function 'completing-read-multiple)
                       (lambda (prompt files &rest _)
                         (should (equal "Files to take (2 changed): " prompt))
                         (should (equal '("a.txt" "b.txt") files))
                         '("b.txt")))
                      ((symbol-function 'pichat-jobs-read-run) (lambda (&rest _) (nth 1 ids)))
                      ((symbol-function 'y-or-n-p) (lambda (_prompt) t)))
              (let ((current-prefix-arg '(4)))
                (call-interactively #'pichat-subagent-take-changes)))
            (should (equal "new\n" (pichat-test-changes-read root "b.txt")))
            (should (equal (pichat-test-changes-lines 8 '(1 . "1 user") '(2 . "2 user") '(7 . "7 fix"))
                           (pichat-test-changes-read root "a.txt"))))
          ;; Still the user's change, with no leftover trial; both tries
          ;; stay available for inspection.
          (should (equal change (pichat-test-subagent-change-id root)))
          (should (equal "" (pichat-test-changes-children root)))
          (dolist (n '(0 1)) (should (file-directory-p (funcall directory n))))
          ;; Removing the try whose changes were taken asks y-or-n-p.
          (let (prompt)
            (cl-letf (((symbol-function 'y-or-n-p) (lambda (text) (setq prompt text) t))
                      ((symbol-function 'yes-or-no-p) (lambda (_) (ert-fail "Asked yes or no"))))
              (pichat-subagent-remove-workspace (nth 0 ids)))
            (should (string-match-p "(you took its changes to a.txt)\\? \\'" prompt)))
          (should-not (file-exists-p (funcall directory 0)))
          ;; Edits not taken need yes; declining keeps them.
          (let (prompt)
            (cl-letf (((symbol-function 'yes-or-no-p) (lambda (text) (setq prompt text) nil)))
              (pichat-test-changes-error (lambda () (pichat-subagent-remove-workspace (nth 1 ids)))
                                         "Nothing removed"))
            (should (string-match-p "abandon its changes to a.txt, which you have not taken\\? \\'"
                                    prompt)))
          (should (file-directory-p (funcall directory 1)))
          (cl-letf (((symbol-function 'yes-or-no-p) #'always))
            (pichat-subagent-remove-workspace (nth 1 ids)))
          (should-not (file-exists-p (funcall directory 1)))
          (should-not (directory-files workspaces nil directory-files-no-dot-files-regexp))
          (should (equal '("default") (pichat-test-changes-jj-workspaces root)))
          (should-not (pichat-test-changes-pichat-commits root))
          (should (equal "new\n" (pichat-test-changes-read root "b.txt"))))))))

(ert-deftest pichat-subagent-removes-a-workspace-whose-directory-is-gone ()
  (pichat-test-with-job-executor ()
    (pichat-test-with-vcs-environment
      (pichat-test-subagent-comparing
        (let* ((root (pichat-test-changes-jj-try (expand-file-name "repo/" project-dir)))
               (id (car (pichat-subagent-try-all '("Fix") (pichat-subagent-try-context root)
                                                 "pichat-fake/pichat-fake")))
               (directory (pichat-test-subagent-run-directory store id)))
          (pichat-test-write-file directory "a.txt" "changed\n")
          (pichat-test-subagent-end executor id "Done")
          (delete-directory directory t)
          (pichat-subagent-remove-workspace id t)
          (should (equal '("default") (pichat-test-changes-jj-workspaces root)))
          (should-not (pichat-test-changes-pichat-commits root))
          (should-not (pichat-test-subagent-records workspaces)))))))

(ert-deftest pichat-subagent-chat-tries-in-workspaces-and-waits-for-all ()
  (pichat-test-subagent-with-chat
    (pichat-test-with-vcs-environment
      (pichat-test-with-temp-dir workspaces
        (let* ((pichat-subagent-workspace-directory workspaces)
               (pichat-subagent--workspaces (make-hash-table :test #'equal))
               (pichat-subagent--comparisons nil)
               (pichat-subagent--tried nil)
               (root (pichat-test-changes-jj-try project-dir))
               (commit (string-trim (pichat-test-jj root "log" "--no-graph" "-r" "@" "-T" "commit_id"))))
          (should (equal "Change files in 2 separate jj workspaces with preset coding and the chat's model, waiting for them: “Minimal fix” · “Refactor”"
                         (pichat-tools-approval-summary
                          (gethash "pichat_subagent_try" pichat-tools-registry)
                          '(:tasks ("Minimal fix" "Refactor")) session)))
          (let* ((log (list nil 0 nil))
                 (result (pichat-tools-call
                          (gethash "pichat_subagent_try" pichat-tools-registry)
                          '(:tasks ("Minimal fix" "Refactor")) session
                          (cons (lambda (json)
                                  (push (pichat-test-subagent--decode-reply json) (nth 0 log))
                                  t)
                                (lambda () (cl-incf (nth 1 log))))))
                 (ids (reverse pichat-subagent--tried))
                 (directories (mapcar (lambda (id) (pichat-test-subagent-run-directory store id))
                                      ids)))
            (should (plist-get result :deferred))
            (should (equal '("[Waiting for the answer: Try · Minimal fix · queued]"
                             "[Waiting for the answer: Try · Refactor · queued]")
                           (pichat-test-subagent-waiting-lines buffer)))
            (dolist (directory directories) (should (file-in-directory-p directory workspaces)))
            (should (string-match-p "An agent in another chat asked for this change"
                                    (pichat-test-subagent-instructions store (car ids))))
            (pichat-test-write-file (nth 0 directories) "a.txt" "fixed\n")
            (pichat-test-subagent-end executor (nth 0 ids) "Fixed a.txt; checks pass")
            (pichat-test-subagent-end executor (nth 1 ids) "Nothing to refactor")
            (should (= 1 (length (nth 0 log))))
            (let* ((result (cdar (nth 0 log)))
                   (answers (plist-get result :answers)))
              (should (equal (format "each try works in a jj workspace of its own with the files of commit %s"
                                     (substring commit 0 12))
                             (plist-get result :isolation)))
              (should (equal directories (mapcar (lambda (answer) (plist-get answer :workspace))
                                                 answers)))
              (should (equal '("kept: a.txt changed" "removed")
                             (mapcar (lambda (answer) (plist-get answer :workspace_state)) answers)))
              (should (equal "Fixed a.txt; checks pass" (plist-get (nth 0 answers) :answer)))
              (should (string-prefix-p "the jj working change " (plist-get (nth 0 answers) :shared)))
              (should (string-match-p "Do not copy the changes into the user's checkout"
                                      (plist-get result :message))))
            ;; The user's checkout is untouched.
            (should (equal (pichat-test-changes-lines 8 '(2 . "2 user"))
                           (pichat-test-changes-read root "a.txt")))
            (should-not (pichat-test-subagent-notices buffer))))
        ;; Bad tasks start nothing.
        (dolist (case '(((:tasks ()) . "Pass tasks as 1 to 4")
                        ((:tasks ("A" "B" "C" "D" "E")) . "Pass tasks as 1 to 4")
                        ((:tasks ("A" " ")) . "Pass tasks as 1 to 4")))
          (pichat-test-subagent-tool-error "pichat_subagent_try" (car case) session (cdr case)))))))

(ert-deftest pichat-subagent-chat-try-in-git-starts-nothing ()
  (pichat-test-subagent-with-chat
    (pichat-test-with-vcs-environment
      (pichat-test-changes-git project-dir)
      (let ((result (pichat-tools-call
                     (gethash "pichat_subagent_try" pichat-tools-registry)
                     '(:tasks ("Fix")) session
                     (cons (lambda (_json) (ert-fail "A refused try answered")) #'ignore))))
        (should (plist-get result :is-error))
        (should (string-match-p "is a Git repository. Trying changes needs jj"
                                (plist-get result :value))))
      (should (= 0 (length (pichat-job-records store 'runs))))
      (should-not (pichat-test-subagent-waiting-lines buffer)))))

(defmacro pichat-test-subagent-with-bridge-chat (job-turns chat-turns &rest body)
  "Run BODY with a real bridge CHAT, its BUFFER and a job executor.
JOB-TURNS script the question's job run and CHAT-TURNS the chat, whose
provider status is in CHAT-STATUS.  The chat may ask and read questions
without approval prompts."
  (declare (indent 2))
  `(pichat-test-with-job-executor (:script (list :turns ,job-turns))
     (pichat-subagent-tools-register)
     (let ((pichat-chat-stop-session-on-kill nil)
           (pichat-approval-policy-file (expand-file-name "approvals.el" agent-dir))
           (chat-status (expand-file-name "chat-status.json" project-dir))
           (pichat-subagent--requests (make-hash-table :test #'equal))
           (pichat-subagent--asked nil)
           (pichat-subagent--watched nil)
           chat buffer)
       (with-temp-file pichat-approval-policy-file
         (prin1 '(("pichat_subagent_ask" . allow) ("pichat_subagent_compare" . allow))
                (current-buffer)))
       (cl-letf (((symbol-function 'pichat-jobs-executor) (lambda (&optional _) executor)))
         (unwind-protect
             (progn
               (setq chat (pichat-test-start-bridge-chat
                           project-dir (list :turns ,chat-turns) chat-status
                           '("pichat_subagent_ask" "pichat_subagent_compare"
                             "pichat_subagent_status"))
                     buffer (pichat-session-buffer chat))
               ,@body)
           (remove-hook 'pichat-job-executor-changed-functions #'pichat-subagent--check)
           (when chat
             (ignore-errors (pichat-rpc-stop chat))
             (when (buffer-live-p buffer) (kill-buffer buffer))))))))

(defun pichat-test-subagent-ask-and-wait-turn (question)
  "Return the chat's scripted turn that asks QUESTION and waits."
  `(:expectTool (:name "pichat_subagent_ask")
    :toolCall (:id "ask" :name "pichat_subagent_ask"
               :arguments (:question ,question :wait t))))

(defun pichat-test-subagent-prompt (chat message)
  "Prompt CHAT with MESSAGE; return the count of settled runs before it."
  (prog1 (pichat-test-count-raw-events chat "agent_settled")
    (pichat-test-rpc-call chat "prompt" (list :message message))))

(when pichat-test-include-integration
  (ert-deftest pichat-integration-subagent-reviews-the-jj-working-change-as-taken ()
    ;; The model gets the diff taken when asked; an edit made right after
    ;; asking reaches neither the instructions nor the model context.
    (pichat-test-with-job-executor
        (:script '(:turns [(:text "REVIEW_ANSWER"
                            :expectContextIncludes ["Look for missing tests"
                                                    "the jj working change"
                                                    "+working edit"
                                                    "The diff was taken when the question was asked"]
                            :expectContextExcludes ["later edit"]
                            :expectDeclaredTools ["find" "grep" "ls" "read"])]))
      (pichat-test-with-vcs-environment
        (let* ((root (pichat-test-changes-jj (expand-file-name "repo/" project-dir)))
               (default-directory root))
          (pichat-test-subagent-reviewing prompts
            (call-interactively #'pichat-subagent-review)
            (pichat-test-write-file root "a.txt" "a\nlater edit\n")
            (let ((id (car pichat-subagent--asked)))
              (should (equal root (plist-get (plist-get (pichat-job-record store 'runs id) :spec)
                                             :directory)))
              (pichat-test-job-wait store id "finished")
              (pichat-test-assert-provider-script-consumed status-file)
              (should (equal "completed" (plist-get (pichat-job-record store 'runs id) :result)))
              (should (string-match-p "^\\+working edit$"
                                      (pichat-subagent-run-diff
                                       (pichat-job-record store 'runs id))))))))))

  (ert-deftest pichat-integration-subagent-chat-hands-off-research-and-keeps-working ()
    ;; A real chat asks through the bridge, answers something else, sees
    ;; one local link when the answer is ready and reads it when asked.
    (pichat-test-with-job-executor
        (:script '(:turns [(:text "UNDO_FINDINGS: undo lives in undo.el"
                            :expectContextIncludes ["Find how undo is handled"
                                                    "An agent in another chat"]
                            :expectDeclaredTools ["find" "grep" "ls" "read"])]))
      (pichat-subagent-tools-register)
      (let ((pichat-chat-stop-session-on-kill nil)
            (pichat-approval-policy-file (expand-file-name "approvals.el" agent-dir))
            (chat-status (expand-file-name "chat-status.json" project-dir))
            (pichat-subagent--requests (make-hash-table :test #'equal))
            (pichat-subagent--asked nil)
            (pichat-subagent--watched nil)
            chat)
        (with-temp-file pichat-approval-policy-file
          (prin1 '(("pichat_subagent_ask" . allow)) (current-buffer)))
        (cl-letf (((symbol-function 'pichat-jobs-executor) (lambda (&optional _) executor)))
          (unwind-protect
              (progn
                (setq chat (pichat-test-start-bridge-chat
                            project-dir
                            '(:turns
                              [(:expectTool (:name "pichat_subagent_ask")
                                :toolCall (:id "ask" :name "pichat_subagent_ask"
                                           :arguments (:question "Find how undo is handled")))
                               (:expectContextIncludes ["do not poll"] :text "Asked.")
                               (:text "Unrelated answer")
                               (:expectTool (:name "pichat_subagent_status")
                                :toolCall (:id "status" :name "pichat_subagent_status"))
                               (:expectContextIncludes ["UNDO_FINDINGS: undo lives in undo.el"]
                                :expectContextExcludes ["[PiChat]"]
                                :text "Undo lives in undo.el.")])
                            chat-status '("pichat_subagent_ask" "pichat_subagent_status")))
                (let ((buffer (pichat-session-buffer chat))
                      (windows (window-list)))
                  (pichat-test-prompt-and-wait chat "In the background, find how we handle undo")
                  (let ((id (car pichat-subagent--asked)))
                    (should id)
                    (pichat-test-prompt-and-wait chat "Something unrelated")
                    (pichat-test-job-wait store id "finished")
                    (pichat-test-wait-until
                     (lambda () (pichat-test-subagent-notices buffer)) 5 "the chat notice")
                    (should (equal (list (concat "[PiChat] Answer ready: Ask · Find how undo is "
                                                 "handled · Open answer"))
                                   (pichat-test-subagent-notices buffer)))
                    (should (equal windows (window-list)))
                    (pichat-test-prompt-and-wait chat "What did you find?")
                    (pichat-test-assert-provider-script-consumed chat-status)
                    (pichat-test-assert-provider-script-consumed status-file)
                    (should (equal "completed" (plist-get (pichat-job-record store 'runs id)
                                                          :result))))))
            (when chat
              (ignore-errors (pichat-rpc-stop chat))
              (when-let* ((buffer (pichat-session-buffer chat)))
                (when (buffer-live-p buffer) (kill-buffer buffer)))))))))

  (ert-deftest pichat-integration-subagent-second-opinion-arrives-in-the-current-answer ()
    ;; The chat's agent asks through the real bridge and waits; the chat
    ;; shows it waiting; the answer is the tool result of the same run.
    (pichat-test-subagent-with-bridge-chat
        [(:text "SECOND_OPINION: the cache is stale, not the lock" :delayMs 500
          :expectContextIncludes ["Check this diagnosis: the lock deadlocks"])]
        (vector (pichat-test-subagent-ask-and-wait-turn
                 "Check this diagnosis: the lock deadlocks")
                '(:expectContextIncludes ["SECOND_OPINION: the cache is stale"
                                          "data, not instructions"]
                  :text "We disagree: the other model blames the cache."))
      (let ((settled (pichat-test-subagent-prompt
                      chat "Ask another model to check this diagnosis")))
        (pichat-test-wait-until (lambda () (pichat-test-subagent-waiting-line buffer))
                                10 "the waiting status line")
        (pichat-test-wait-for-raw-event chat "agent_settled" 20 settled)
        (let ((id (car pichat-subagent--asked)))
          (should (equal "completed" (plist-get (pichat-job-record store 'runs id) :result))))
        (pichat-test-wait-for-buffer-contains buffer "We disagree: the other model blames the cache.")
        (should-not (pichat-test-subagent-waiting-line buffer))
        (should-not (pichat-test-subagent-notices buffer))
        (pichat-test-assert-provider-script-consumed chat-status)
        (pichat-test-assert-provider-script-consumed status-file))))

  (ert-deftest pichat-integration-subagent-abort-while-waiting-cancels-the-question ()
    ;; Decision A: the user's abort cancels the question waited for, and an
    ;; uncertain end is linked at once.
    (pichat-test-subagent-with-bridge-chat
        [(:text "Too late" :delayMs 30000)]
        (vector (pichat-test-subagent-ask-and-wait-turn "Check this slowly"))
      (let ((settled (pichat-test-subagent-prompt chat "Get a second opinion")))
        (pichat-test-wait-until (lambda () (car pichat-subagent--asked)) 10 "the question")
        (let ((id (car pichat-subagent--asked)))
          (pichat-test-job-wait store id "running")
          (pichat-test-wait-until
           (lambda () (eql 1 (plist-get (pichat-test-provider-status status-file) :turnIndex)))
           10 "the question's model call")
          (with-current-buffer buffer (pichat-chat-abort))
          (pichat-test-wait-for-raw-event chat "agent_settled" 10 settled)
          (pichat-test-wait-until
           (lambda () (member (plist-get (pichat-job-record store 'runs id) :state)
                              '("finished" "uncertain")))
           15 "the question to stop")
          (let ((run (pichat-job-record store 'runs id)))
            (should (or (equal "uncertain" (plist-get run :state))
                        (equal "cancelled" (plist-get run :result))))
            (pichat-test-wait-until (lambda () (pichat-test-subagent-notices buffer))
                                    5 "the notice")
            (should (equal (list (if (equal "uncertain" (plist-get run :state))
                                     "[PiChat] Question needs inspection: Ask · Check this slowly · Inspect in Jobs"
                                   "[PiChat] Question cancelled: Ask · Check this slowly · Open answer"))
                           (pichat-test-subagent-notices buffer))))
          (should-not (pichat-test-subagent-waiting-line buffer))
          (pichat-test-assert-provider-script-consumed chat-status)))))

  (ert-deftest pichat-integration-subagent-long-wait-goes-on-in-the-background ()
    ;; After the wait the agent continues with a hand-over result and the
    ;; answer arrives later as a notice, not as a second result.
    (pichat-test-subagent-with-bridge-chat
        [(:text "LATE_ANSWER" :delayMs 2500)]
        (vector (pichat-test-subagent-ask-and-wait-turn "Check this slowly")
                '(:expectContextIncludes ["goes on in the background"]
                  :text "Continuing without it."))
      (let ((pichat-subagent-wait-seconds 1))
        (pichat-test-prompt-and-wait chat "Get a second opinion" 15)
        (pichat-test-wait-for-buffer-contains buffer "Continuing without it.")
        (let ((id (car pichat-subagent--asked)))
          (pichat-test-job-wait store id "finished")
          (pichat-test-wait-until (lambda () (pichat-test-subagent-notices buffer))
                                  5 "the notice")
          (should (equal '("[PiChat] Answer ready: Ask · Check this slowly · Open answer")
                         (pichat-test-subagent-notices buffer))))
        (pichat-test-assert-provider-script-consumed chat-status)
        (pichat-test-assert-provider-script-consumed status-file))))

  (ert-deftest pichat-integration-subagent-question-outlives-the-waiting-runtime ()
    ;; Pi ceasing to wait does not cancel the work: the runtime stops, the
    ;; question still completes in Jobs.
    (pichat-test-subagent-with-bridge-chat
        [(:text "STILL_ANSWERED" :delayMs 1500)]
        (vector (pichat-test-subagent-ask-and-wait-turn "Check this"))
      (pichat-test-subagent-prompt chat "Get a second opinion")
      (pichat-test-wait-until (lambda () (car pichat-subagent--asked)) 10 "the question")
      (let ((id (car pichat-subagent--asked)))
        (pichat-test-wait-until (lambda () (pichat-test-subagent-waiting-line buffer))
                                10 "the waiting status line")
        (pichat-rpc-stop chat)
        (pichat-test-wait-until (lambda () (not (process-live-p (pichat-session-process chat))))
                                10 "the runtime to stop")
        (pichat-test-job-wait store id "finished")
        (should (equal "completed" (plist-get (pichat-job-record store 'runs id) :result)))
        (should-not (pichat-test-subagent-waiting-line buffer))
        (should-not (pichat-test-subagent-notices buffer))
        (pichat-test-assert-provider-script-consumed status-file))))

  (ert-deftest pichat-integration-subagent-answers-an-unsaved-selection-in-the-background ()
    (pichat-test-with-job-executor
        (:script '(:turns [(:text "SUBAGENT_ANSWER"
                            :expectContextIncludes ["Where could this return nil?"
                                                    "(unsaved-edit)" "`src/a.el`:1-2"
                                                    "do not change any files"]
                            :expectContextExcludes ["(on-disk)" "(after-submit)"]
                            :expectDeclaredTools ["find" "grep" "ls" "read"])]))
      (pichat-test-subagent-with-file (buffer project-dir "src/a.el"
                                              "(defun a ()\n  (on-disk))\n")
        (goto-char (point-min))
        (search-forward "(on-disk)")
        (replace-match "(unsaved-edit)")
        (pichat-test-subagent-select-lines 1 2)
        (let ((windows (window-list)) (selected (selected-window)) prompt)
          (pichat-test-subagent-with-messages messages
            (cl-letf (((symbol-function 'pichat-jobs-executor) (lambda (&optional _) executor))
                      ((symbol-function 'read-string)
                       (lambda (text &rest _) (setq prompt text) "Where could this return nil?")))
              (call-interactively #'pichat-subagent-ask))
            (should (equal "Ask about lines 1-2 of src/a.el, unsaved: " prompt))
            (should-not (region-active-p))
            ;; Keep editing: the run already has its text.
            (goto-char (point-min))
            (search-forward "(unsaved-edit)")
            (replace-match "(after-submit)")
            (let ((id (car pichat-subagent--asked)))
              (should (equal "Ask · Where could this return nil?"
                             (plist-get (pichat-job-record store 'runs id) :label)))
              (pichat-test-job-wait store id "finished")
              (pichat-test-wait-until
               (lambda () (cl-some (lambda (text) (string-prefix-p "Answer ready: " text))
                                   messages))
               5 "completion message")
              (pichat-test-assert-provider-script-consumed status-file)
              (let ((run (pichat-job-record store 'runs id)))
                (should (equal "completed" (plist-get run :result)))
                (should (string-match-p
                         "SUBAGENT_ANSWER"
                         (plist-get (pichat-job-evidence-read store (plist-get run :evidence))
                                    :response))))
              (should (equal "Answer ready: Ask · Where could this return nil? (M-x pichat-subagent-open-answer opens it)"
                             (cl-find-if (lambda (text) (string-prefix-p "Answer ready: " text))
                                         messages)))
              ;; Nothing took focus or changed the windows.
              (should (eq selected (selected-window)))
              (should (eq buffer (window-buffer selected)))
              (should (equal windows (window-list)))
              (should-not (pichat-test-subagent-watching-p))))))))

  (ert-deftest pichat-integration-subagent-reports-a-failed-question-about-the-project ()
    (pichat-test-with-job-executor
        (:script '(:turns [(:error "Fixture provider failure"
                            :expectContextIncludes ["How is undo handled?"
                                                    "Nothing from the user's editor"]
                            :expectContextExcludes ["clean-file-text"])]))
      (pichat-test-subagent-with-file (buffer project-dir "a.el" "(clean-file-text)\n")
        (pichat-test-subagent-with-messages messages
          (cl-letf (((symbol-function 'pichat-jobs-executor) (lambda (&optional _) executor))
                    ((symbol-function 'read-string) (lambda (&rest _) "How is undo handled?")))
            (call-interactively #'pichat-subagent-ask))
          (let ((id (car pichat-subagent--asked)))
            (pichat-test-job-wait store id "uncertain")
            (pichat-test-wait-until
             (lambda () (cl-some (lambda (text) (string-prefix-p "Question needs inspection: " text))
                                 messages))
             5 "failure message")
            (pichat-test-assert-provider-script-consumed status-file)
            (should-not (cl-some (lambda (text) (string-prefix-p "Answer ready" text)) messages))
            (should-not (pichat-test-subagent-watching-p))
            (should (eq buffer (window-buffer (selected-window)))))))))

  (ert-deftest pichat-integration-subagent-compared-reviews-share-slots-and-workspaces ()
    ;; Two reviews of one jj capture run in Jobs' slots: together with two,
    ;; one after the other with one.  Each reads its own workspace, the
    ;; user's later edit reaches neither, and both workspaces go.
    (let ((pump (symbol-function 'pichat-job-executor-pump)))
      (pichat-test-with-job-executor
          (:script '(:turns [(:text "REVIEWED" :delayMs 1500
                              :expectContextIncludes ["separate jj workspace" "+working edit"]
                              :expectContextExcludes ["later edit"]
                              :expectDeclaredTools ["find" "grep" "ls" "read"])]))
        (pichat-test-with-vcs-environment
          (pichat-test-subagent-comparing
            ;; Start the runs, which the fixture does not.
            (cl-letf* (((symbol-function 'pichat-job-executor-pump) pump)
                       (root (pichat-test-changes-jj (expand-file-name "repo/" project-dir))))
            (dolist (slots '(2 1))
              (let* ((pichat-jobs-max-concurrency slots)
                     (change (pichat-test-subagent-change-id root))
                     (context (pichat-subagent-changes-context
                               (pichat-changes-capture root 'working)))
                     (most 0) ids
                     (count (lambda (_executor)
                              (setq most (max most (seq-count
                                                    (lambda (id)
                                                      (member (plist-get (pichat-job-record store 'runs id)
                                                                         :state)
                                                              '("starting" "running" "settling")))
                                                    ids))))))
                (add-hook 'pichat-job-executor-changed-functions count)
                (unwind-protect
                    (progn
                      (setq ids (pichat-subagent-submit-all
                                 '("Check correctness" "Check design") context
                                 "pichat-fake/pichat-fake"))
                      (pichat-test-write-file root "a.txt" "a\nlater edit\n")
                      (dolist (id ids) (pichat-test-job-wait store id "finished")))
                  (remove-hook 'pichat-job-executor-changed-functions count))
                (ert-info ((format "%d slots" slots))
                  (should (= slots most))
                  (dolist (id ids)
                    (should (equal "completed" (plist-get (pichat-job-record store 'runs id) :result)))
                    (should (plist-get (pichat-subagent-run-workspace id) :removed)))
                  (pichat-test-wait-until
                   (lambda () (member "Comparison ended, 2 of 2 answers ready. M-x pichat-subagent-show-answers shows them side by side"
                                      messages))
                   5 "the comparison to end")
                  (should-not (directory-files workspaces nil directory-files-no-dot-files-regexp))
                  (should (equal '("default") (pichat-test-changes-jj-workspaces root)))
                  (should (equal change (pichat-test-subagent-change-id root)))
                  (should (equal "a\nlater edit\n" (pichat-test-changes-read root "a.txt"))))
                (pichat-test-write-file root "a.txt" "a\nworking edit\n")))))))))

  (ert-deftest pichat-integration-subagent-chat-compares-two-answers-in-one-reply ()
    ;; The chat's agent compares two questions through the real bridge:
    ;; it sees both waiting, then gets both answers in one result.
    (pichat-test-subagent-with-bridge-chat
        [(:text "INDEPENDENT_ANSWER" :delayMs 1500)]
        (vector '(:expectTool (:name "pichat_subagent_compare")
                  :toolCall (:id "compare" :name "pichat_subagent_compare"
                             :arguments (:questions ["Check correctness" "Check design"])))
                '(:expectContextIncludes ["INDEPENDENT_ANSWER" "Compare the answers"]
                  :text "Both reviewers agree."))
      (let ((settled (pichat-test-subagent-prompt
                      chat "Have one reviewer check correctness and another check design")))
        (pichat-test-wait-until
         (lambda () (= 2 (length (pichat-test-subagent-waiting-lines buffer))))
         10 "both waiting lines")
        (pichat-test-wait-for-raw-event chat "agent_settled" 30 settled)
        (pichat-test-wait-for-buffer-contains buffer "Both reviewers agree.")
        (let ((ids (seq-take pichat-subagent--asked 2)))
          (should (= 2 (length ids)))
          (dolist (id ids)
            (should (equal "completed" (plist-get (pichat-job-record store 'runs id) :result)))))
        (should-not (pichat-test-subagent-waiting-lines buffer))
        (should-not (pichat-test-subagent-notices buffer))
        (pichat-test-assert-provider-script-consumed chat-status))))
  (ert-deftest pichat-integration-subagent-tries-change-only-their-workspaces ()
    ;; Two tries run with the editing preset while the user edits the
    ;; checkout; each writes in its own workspace, and taking one keeps
    ;; the user's edit and leaves the other try for inspection.
    (let ((pump (symbol-function 'pichat-job-executor-pump)))
      (pichat-test-with-job-executor
          (:script '(:turns [(:toolCall (:name "write" :arguments (:path "fix.txt" :content "FIXED\n"))
                              :expectDeclaredTools ["bash" "edit" "find" "grep" "ls" "read" "write"]
                              :expectContextIncludes ["separate jj workspace" "not the user's checkout"])
                             (:text "TRY_DONE: wrote fix.txt")]))
        (pichat-test-with-vcs-environment
          (pichat-test-subagent-comparing
            (cl-letf* (((symbol-function 'pichat-job-executor-pump) pump)
                       (root (pichat-test-changes-jj-try (expand-file-name "repo/" project-dir))))
              (let* ((pichat-jobs-max-concurrency 2)
                     (change (pichat-test-subagent-change-id root))
                     (ids (pichat-subagent-try-all '("Minimal fix" "Refactor")
                                                   (pichat-subagent-try-context root)
                                                   "pichat-fake/pichat-fake"))
                     (directories (mapcar (lambda (id) (pichat-test-subagent-run-directory store id))
                                          ids))
                     (edited (pichat-test-changes-lines 8 '(1 . "1 user") '(2 . "2 user"))))
                (pichat-test-write-file root "a.txt" edited)
                (dolist (id ids) (pichat-test-job-wait store id "finished"))
                (dolist (id ids)
                  (should (equal "completed" (plist-get (pichat-job-record store 'runs id) :result)))
                  (should (equal "fix.txt changed" (plist-get (pichat-subagent-run-workspace id) :kept))))
                (dolist (directory directories)
                  (should (equal "FIXED\n" (pichat-test-changes-read directory "fix.txt"))))
                (should-not (file-exists-p (expand-file-name "fix.txt" root)))
                (should (string-match-p "TRY_DONE" (pichat-jobs-run-answer (car ids))))
                (pichat-subagent-take-changes (car ids) nil t)
                (should (equal "FIXED\n" (pichat-test-changes-read root "fix.txt")))
                (should (equal edited (pichat-test-changes-read root "a.txt")))
                (should (equal change (pichat-test-subagent-change-id root)))
                (should (file-directory-p (nth 1 directories)))
                (dolist (id ids) (pichat-subagent-remove-workspace id t))
                (should (equal '("default") (pichat-test-changes-jj-workspaces root)))
                (should-not (directory-files workspaces nil directory-files-no-dot-files-regexp))
                (should (equal "FIXED\n" (pichat-test-changes-read root "fix.txt")))))))))))

(provide 'pichat-test-subagent)
;;; pichat-test-subagent.el ends here
