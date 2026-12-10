;;; pichat-test-completion.el --- Completion categories and histories -*- lexical-binding: t; -*-

;;; Commentary:

;; Domain readers declare a completion category and a history variable;
;; text prompts record their input in a history variable.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'pichat-test-support)
(require 'pichat)
(require 'pichat-completion)
(require 'pichat-jobs)

(defmacro pichat-test-completion-capture (calls result &rest body)
  "Run BODY with `completing-read' recording its calls in CALLS.
Each call is a plist of the prompt, collection, category, annotation
function, history variable and default.  The stub returns RESULT, or calls
it with the collection when it is a function."
  (declare (indent 2))
  `(cl-letf (((symbol-function 'completing-read)
              (lambda (prompt collection _predicate _require-match
                              &optional _initial history default &rest _)
                (let ((metadata (completion-metadata "" collection nil)))
                  (push (list :prompt prompt :collection collection
                              :category (completion-metadata-get metadata 'category)
                              :annotation (completion-metadata-get
                                           metadata 'annotation-function)
                              :history history :default default)
                        ,calls))
                (let ((value ,result))
                  (if (functionp value) (funcall value collection) value)))))
     ,@body))

(defun pichat-test-completion-history-of (reader command)
  "Return the history variable READER receives in COMMAND's interactive spec.
READER is `read-string' or `read-number'."
  (let (history)
    (cl-letf (((symbol-function reader)
               (lambda (_prompt &optional _initial hist &rest _)
                 (setq history hist)
                 (if (eq reader 'read-number) 1 "input"))))
      (advice-eval-interactive-spec (cadr (interactive-form command))))
    history))

(ert-deftest pichat-completing-read-declares-category-and-annotation ()
  (let (calls)
    (pichat-test-completion-capture calls "b"
      (should (equal "b" (pichat-completing-read
                          "Thing: " '("a" "b") 'pichat-thing
                          :annotation (lambda (candidate) (concat " " candidate))
                          :history 'pichat-test-history :default "a"))))
    (let ((call (car calls)))
      (should (eq 'pichat-thing (plist-get call :category)))
      (should (equal " b" (funcall (plist-get call :annotation) "b")))
      (should (eq 'pichat-test-history (plist-get call :history)))
      (should (equal "a" (plist-get call :default))))))

(ert-deftest pichat-completion-annotation-skips-blank-parts ()
  (should (equal "  a · b" (pichat-completion-annotation "a" nil "  " 'x "b")))
  (should-not (pichat-completion-annotation nil "")))

(ert-deftest pichat-model-readers-offer-the-model-category-and-history ()
  (let (calls)
    (pichat-test-completion-capture calls (lambda (choices) (caar choices))
      (should (equal "test/model"
                     (pichat--read-model-table-choice
                      "Default model: " '(("test" . "model")))))
      (should (equal "test/model"
                     (car (pichat--read-model-choice
                           '((:provider "test" :id "model" :name "Test Model"
                              :contextWindow 200000)))))))
    (dolist (call calls)
      (should (eq 'pichat-model (plist-get call :category)))
      (should (eq 'pichat-model-history (plist-get call :history))))
    (should (equal "  Test Model · 200k context"
                   (funcall (plist-get (car calls) :annotation) "test/model")))))

(ert-deftest pichat-preset-reader-offers-the-preset-category-and-history ()
  (let ((pichat-default-preset 'coding)
        calls)
    (pichat-test-completion-capture calls "default"
      (should (equal "default"
                     (pichat--read-configuration-preset "Preset: " "default" nil t))))
    (let ((call (car calls)))
      (should (eq 'pichat-preset (plist-get call :category)))
      (should (eq 'pichat-preset-history (plist-get call :history)))
      (should (equal "default" (plist-get call :default)))
      (should (equal "  Use configured default (coding)"
                     (funcall (plist-get call :annotation) "default"))))
    ;; The launcher's preset infix keeps the history Transient passes.
    (pichat-test-completion-capture calls "default"
      (pichat--read-configuration-preset "Preset: " nil nil t 'transient-test-history))
    (should (eq 'transient-test-history (plist-get (car calls) :history)))))

(ert-deftest pichat-target-reader-offers-the-target-category-and-history ()
  (let ((pichat-targets '((box :kind ssh :tramp-prefix "/ssh:box:")))
        calls)
    (pichat-test-completion-capture calls "box"
      (should (equal "box" (pichat-read-target "Target: "))))
    (let ((call (car calls)))
      (should (equal '("inferred" "local" "box") (plist-get call :collection)))
      (should (eq 'pichat-target (plist-get call :category)))
      (should (eq 'pichat-target-history (plist-get call :history)))
      (should (equal "  ssh · /ssh:box:" (funcall (plist-get call :annotation) "box")))
      (should (equal "  This Emacs host" (funcall (plist-get call :annotation) "local"))))
    (should (eq 'pichat-read-target
                (plist-get (cdr (transient-get-suffix 'pichat-launch "t")) :reader)))))

(ert-deftest pichat-reference-destination-offers-runtimes-with-annotations ()
  (let ((first (generate-new-buffer " *completion chat one*"))
        (second (generate-new-buffer " *completion chat two*"))
        calls)
    (unwind-protect
        (progn
          (dolist (buffer (list first second))
            (with-current-buffer buffer
              (setq-local major-mode 'pichat-chat-mode)))
          (with-current-buffer second
            (setq-local pichat-chat-session
                        (pichat-session-make :name "Refactor" :emacs-cwd "/tmp/project/"
                                             :model '(:provider "test" :id "model"))))
          (pichat-test-completion-capture calls (buffer-name second)
            (should (eq second (pichat-reference--read-chat-buffer
                                (list first second)))))
          (let* ((call (car calls))
                 (annotation (funcall (plist-get call :annotation) (buffer-name second))))
            (should (eq 'pichat-runtime (plist-get call :category)))
            (should (eq 'pichat-runtime-history (plist-get call :history)))
            (should (string-match-p "Refactor · test/model · /tmp/project/" annotation))
            (should-not (funcall (plist-get call :annotation) (buffer-name first)))))
      (kill-buffer first)
      (kill-buffer second))))

(ert-deftest pichat-command-picker-records-commands-and-arguments ()
  (let ((session (pichat-session-make))
        calls argument-history sent)
    (cl-letf (((symbol-function 'read-string)
               (lambda (_prompt &optional _initial history &rest _)
                 (setq argument-history history)
                 "now"))
              ((symbol-function 'pichat-session-note-user-input) #'ignore)
              ((symbol-function 'pichat-backend-submit-prompt)
               (lambda (_session message) (setq sent message))))
      (pichat-test-completion-capture calls "deploy"
        (pichat-command--prompt-and-run
         session '((:name "deploy" :source "prompt")) (lambda () t))))
    (should (equal "/deploy now" sent))
    (should (eq 'pichat-slash-command (plist-get (car calls) :category)))
    (should (eq 'pichat-command-history (plist-get (car calls) :history)))
    (should (eq 'pichat-command-arguments-history argument-history))))

(ert-deftest pichat-text-prompts-record-input-in-history-variables ()
  (let ((session (pichat-session-make :name "old")))
    (should (eq 'pichat-model-search-history
                (pichat-test-completion-history-of
                 'read-string 'pichat-select-default-model)))
    (should (eq 'pichat-session-search-history
                (pichat-test-completion-history-of 'read-string 'pichat-sessions-search)))
    (should (eq 'pichat-extension-history
                (pichat-test-completion-history-of
                 'read-string 'pichat-launch-extensions-add)))
    (should (eq 'pichat-job-age-history
                (pichat-test-completion-history-of
                 'read-number 'pichat-jobs-mark-old-runs)))
    (cl-letf (((symbol-function 'pichat-session-current) (lambda (&rest _) session)))
      (should (eq 'pichat-session-name-history
                  (pichat-test-completion-history-of
                   'read-string 'pichat-chat-set-session-name))))))

(provide 'pichat-test-completion)
;;; pichat-test-completion.el ends here
