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
  `(let ((,var nil) (pichat-subagent--asked nil) (pichat-subagent--watched nil))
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

(when pichat-test-include-integration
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
              (should (equal "Answer ready: Ask · Where could this return nil?; M-x pichat-subagent-open-answer opens it"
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
            (should (eq buffer (window-buffer (selected-window))))))))))

(provide 'pichat-test-subagent)
;;; pichat-test-subagent.el ends here
