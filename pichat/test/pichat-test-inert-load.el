;;; pichat-test-inert-load.el --- Loading PiChat changes nothing -*- lexical-binding: t; -*-

;;; Commentary:

;; Loading a PiChat file defines things; observers start with the mode,
;; menu or runtime that owns them, and optional integrations start when
;; the user turns them on (Composability guideline, principle 3).  These
;; tests read the package sources, load the package in a fresh Emacs, and
;; check that each owner adds and retires its observers.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'pichat-test-support)
(require 'pichat-chat)
(require 'pichat-sessions)
(require 'pichat-jobs)
(require 'pichat-job-definition-ui)
(require 'pichat-job-tools)
(require 'pichat-subagent-tools)

(defconst pichat-test-inert-load--effects
  '(add-hook remove-hook add-to-list setq setf set push cl-pushnew
    with-eval-after-load eval-after-load advice-add dolist mapc
    kill-buffer fmakunbound makunbound define-key keymap-set
    global-set-key run-hooks)
  "Operators that change existing state when a file runs them at top level.")

(defun pichat-test-inert-load--package-files ()
  "Return the package's Lisp source files."
  (directory-files pichat-test-pichat-directory t "\\`pichat.*\\.el\\'"))

(defun pichat-test-inert-load--top-level-effects (file)
  "Return the top-level forms of FILE whose operator changes state."
  (with-temp-buffer
    (insert-file-contents file)
    (goto-char (point-min))
    (let (found)
      (condition-case nil
          (while t
            (let ((form (read (current-buffer))))
              (when (and (consp form)
                         (memq (car form) pichat-test-inert-load--effects))
                (push (list (file-name-nondirectory file) (car form)
                            (line-number-at-pos))
                      found))))
        (end-of-file nil))
      (nreverse found))))

(ert-deftest pichat-load-runs-no-top-level-effects ()
  "No package file adds hooks, sets variables or patches others at load."
  (let ((found (mapcan #'pichat-test-inert-load--top-level-effects
                       (pichat-test-inert-load--package-files))))
    (should-not found)))

(ert-deftest pichat-load-leaves-global-hooks-and-integrations-alone ()
  "Loading every non-Evil module in a fresh Emacs registers no observer."
  (pichat-test-eval-in-fresh-emacs
   `(progn
      (dolist (file (directory-files ,pichat-test-pichat-directory nil
                                     "\\`pichat.*\\.el\\'"))
        (unless (equal file "pichat-evil.el")
          (require (intern (file-name-sans-extension file)))))
      (defvar embark-keymap-alist)
      (defvar embark-target-finders)
      (let ((pichat-function-p
             (lambda (function)
               (and (symbolp function)
                    (string-prefix-p "pichat" (symbol-name function))))))
        (dolist (hook '(window-size-change-functions
                        window-configuration-change-hook
                        transient-exit-hook transient-post-exit-hook
                        pichat-diagnostics-section-functions
                        pichat-job-executor-changed-functions
                        pichat-job-executor-chain-finished-functions
                        pichat-job-executor-chain-forgotten-functions))
          (should-not (cl-some pichat-function-p
                               (and (boundp hook) (default-value hook)))))
        (should-not (and (boundp 'embark-keymap-alist)
                         (cl-some (lambda (entry) (funcall pichat-function-p (car entry)))
                                  embark-keymap-alist)))
        (should-not (and (boundp 'embark-target-finders)
                         (cl-some pichat-function-p embark-target-finders))))
      (should-not pichat-chat-render-markdown)
      (should-not pichat-sessions-use-consult))))

(ert-deftest pichat-load-defines-tools-in-the-registry ()
  "Tool modules keep their definitions as data and list them in the registry."
  (should (equal '("pichat_chats_list" "pichat_chat_read")
                 (mapcar #'pichat-tool-name pichat-chat-tools--definitions)))
  ;; Other tests reset the registry; registering again restores the group.
  (should (equal (mapcar #'pichat-tool-name pichat-chat-tools--definitions)
                 (pichat-chat-tools-register)))
  (should (equal (mapcar #'pichat-tool-name pichat-job-tools--definitions)
                 (pichat-job-tools-register)))
  (should (equal (mapcar #'pichat-tool-name pichat-subagent-tools--definitions)
                 (pichat-subagent-tools-register)))
  (dolist (tool (append pichat-chat-tools--definitions
                        pichat-job-tools--definitions
                        pichat-subagent-tools--definitions))
    (should (gethash (pichat-tool-name tool) pichat-tools-registry))))

(ert-deftest pichat-chat-mode-owns-its-resize-observers-and-diagnostics ()
  (let ((window-size-change-functions nil)
        (window-configuration-change-hook nil)
        (pichat-diagnostics-section-functions nil)
        (pichat-chat-render-markdown nil))
    (with-temp-buffer
      (pichat-chat-mode)
      (should (memq #'pichat-chat--resize-user-disclosures
                    window-size-change-functions))
      (should (memq #'pichat-chat--resize-user-disclosures
                    window-configuration-change-hook))
      (should (local-variable-p 'window-size-change-functions))
      (should-not (memq #'pichat-chat--resize-user-disclosures
                        (default-value 'window-size-change-functions)))
      (should (memq #'pichat-chat--diagnostic-sections
                    pichat-diagnostics-section-functions))
      (should-not pichat-chat-markdown-mode))
    (with-temp-buffer
      (pichat-sessions-mode)
      ;; The chat's sections come before Session History's.
      (should (equal '(pichat-chat--diagnostic-sections
                       pichat-sessions--diagnostic-sections)
                     pichat-diagnostics-section-functions)))))

(ert-deftest pichat-chat-resize-recomputes-only-its-own-buffer ()
  (let ((refreshed nil))
    (cl-letf (((symbol-function 'pichat-chat--refresh-user-disclosures)
               (lambda () (push (current-buffer) refreshed)))
              ((symbol-function 'pichat-disclosure-window) (lambda () nil)))
      (with-temp-buffer
        (pichat-chat--resize-user-disclosures (selected-window))
        (should-not refreshed))
      (let ((pichat-chat-render-markdown nil))
        (with-temp-buffer
          (pichat-chat-mode)
          (setq pichat-chat-user-ui--width 40)
          (pichat-chat--resize-user-disclosures (selected-window))
          (should (equal (list (current-buffer)) refreshed)))))))

(ert-deftest pichat-jobs-views-own-their-resize-observers ()
  (let ((window-size-change-functions nil))
    (with-temp-buffer
      (pichat-jobs-mode)
      (should (memq #'pichat-jobs--resize window-size-change-functions))
      (should (local-variable-p 'window-size-change-functions)))
    (with-temp-buffer
      (pichat-jobs-detail-mode)
      (should (memq #'pichat-jobs--resize window-size-change-functions)))
    (with-temp-buffer
      (pichat-job-definitions-mode)
      (should (memq #'pichat-job-definition-ui--resize
                    window-size-change-functions)))
    (should-not (default-value 'window-size-change-functions))))

(ert-deftest pichat-jobs-views-follow-executor-changes-once-open ()
  (let ((pichat-job-executor-changed-functions nil))
    (with-temp-buffer
      (pichat-jobs-detail-mode)
      (should (equal '(pichat-jobs--changed)
                     pichat-job-executor-changed-functions)))
    (with-temp-buffer
      (pichat-jobs-mode)
      (should (equal '(pichat-jobs--changed)
                     pichat-job-executor-changed-functions)))))

(ert-deftest pichat-job-tools-deliver-chain-finishes-once-enabled ()
  (let ((pichat-job-executor-chain-finished-functions nil)
        (pichat-job-executor-chain-forgotten-functions nil))
    (pichat-job-tools--deliver-chain-finishes)
    (pichat-job-tools--deliver-chain-finishes)
    (should (equal '(pichat-job-tools-chain-deliver)
                   pichat-job-executor-chain-finished-functions))
    (should (equal '(pichat-job-tools-chain-forget)
                   pichat-job-executor-chain-forgotten-functions))))

(ert-deftest pichat-job-composer-watches-quit-only-while-open ()
  (let ((transient-post-exit-hook nil))
    (with-temp-buffer
      (let ((scope (pichat-job--composer-create :origin (current-buffer))))
        (cl-letf (((symbol-function 'pichat-job--settings-show) #'ignore))
          (pichat-job--settings-start scope))
        (should (memq #'pichat-job--settings-abandoned transient-post-exit-hook))
        ;; Leaving the menu through a suffix keeps the open composer's watch.
        (let ((this-command 'pichat-job-edit-save))
          (pichat-job--settings-abandoned))
        (should (memq #'pichat-job--settings-abandoned transient-post-exit-hook))
        (should-not (pichat-job--composer-closed scope))
        (let ((this-command 'transient-quit-one))
          (pichat-job--settings-abandoned))
        (should (pichat-job--composer-closed scope))
        (should-not transient-post-exit-hook)))))

(ert-deftest pichat-job-definition-review-watches-quit-only-while-open ()
  (let ((transient-exit-hook nil))
    (with-temp-buffer
      (let ((session (list :origin (current-buffer) :record nil :review nil
                           :closed nil :inspector nil)))
        (setq-local pichat-job-definition-ui--session session)
        (cl-letf (((symbol-function 'transient-setup) #'ignore))
          (pichat-job-definition-ui--show session))
        (should (memq #'pichat-job-definition-ui--abandoned transient-exit-hook))
        (let ((this-command 'pichat-job-definition-inspect))
          (pichat-job-definition-ui--abandoned))
        (should (memq #'pichat-job-definition-ui--abandoned transient-exit-hook))
        (should-not (plist-get session :closed))
        (let ((this-command 'transient-quit-all))
          (pichat-job-definition-ui--abandoned))
        (should (plist-get session :closed))
        (should-not transient-exit-hook)))))

(ert-deftest pichat-event-handler-failure-is-retained-without-rpc-setup ()
  (pichat-test-with-clean-state
    (let ((session (pichat-session-make)) (seen 0))
      (pichat-on 'probe (lambda (&rest _) (error "Handler failed")) session)
      (pichat-on 'probe (lambda (&rest _) (cl-incf seen)) session)
      (pichat-emit session 'probe)
      (should (= 1 seen))
      (should (eq 'event-handler
                  (plist-get (pichat-chat-diagnostics-latest session) :origin))))))

(ert-deftest pichat-artifacts-embark-actions-need-explicit-setup ()
  (skip-unless (locate-library "embark"))
  (pichat-test-eval-in-fresh-emacs
   '(progn
      (require 'embark)
      (require 'pichat-artifacts-embark)
      (defvar embark-keymap-alist)
      (defvar embark-target-finders)
      (defvar embark-default-action-overrides)
      (should-not (alist-get 'pichat-code-block embark-keymap-alist))
      (should-not (memq #'pichat-artifacts-embark-target embark-target-finders))
      (pichat-artifacts-embark-setup)
      (pichat-artifacts-embark-setup)
      (dolist (type '(pichat-code-block pichat-link pichat-table pichat-latex))
        (should (= 1 (cl-count type embark-keymap-alist :key #'car))))
      (should (= 1 (cl-count #'pichat-artifacts-embark-target
                             embark-target-finders)))
      (should (eq 'pichat-artifacts-embark-copy-body
                  (alist-get 'pichat-code-block
                             embark-default-action-overrides))))))

(provide 'pichat-test-inert-load)
;;; pichat-test-inert-load.el ends here
