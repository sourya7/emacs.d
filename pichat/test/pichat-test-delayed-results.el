;;; pichat-test-delayed-results.el --- Results that arrive after their request -*- lexical-binding: t; -*-

;;; Commentary:

;; A result that arrives after the user has moved to another buffer or into
;; the minibuffer neither changes windows nor opens a prompt.  Displays are
;; announced in the echo area; prompts wait until the user returns.

;;; Code:

(require 'pichat-test-support)
(require 'pichat-test-history-support)
(require 'pichat-view)
(require 'pichat-sessions)
(require 'pichat-consult)
(require 'pichat)

(defvar pichat-test-delayed--origin nil
  "Buffer the user asks from in the current test.")

(defvar pichat-test-delayed--other nil
  "Buffer the user moves to in the current test.")

(defmacro pichat-test-delayed--with-places (&rest body)
  "Run BODY with the user in a fresh origin buffer and clean up afterwards.
`pichat-test-delayed--origin' and `pichat-test-delayed--other' are bound
to two fresh buffers; the origin is shown in the selected window."
  (declare (indent 0) (debug t))
  `(let* ((window (selected-window))
          (previous (window-buffer window))
          (pichat-test-delayed--origin
           (generate-new-buffer " *pichat-delayed-origin*"))
          (pichat-test-delayed--other
           (generate-new-buffer " *pichat-delayed-other*"))
          (pichat-view--pending nil)
          (pichat-view--resume-timer nil))
     (unwind-protect
         (progn
           (set-window-buffer window pichat-test-delayed--origin)
           ,@body)
       (remove-hook 'post-command-hook #'pichat-view--check-pending)
       (set-window-buffer window previous)
       (kill-buffer pichat-test-delayed--origin)
       (kill-buffer pichat-test-delayed--other))))

(defun pichat-test-delayed--move-away ()
  "Show the other buffer in the selected window, as if the user switched."
  (set-window-buffer (selected-window) pichat-test-delayed--other))

(defun pichat-test-delayed--return ()
  "Show the origin again and run the post-command check and idle timer."
  (set-window-buffer (selected-window) pichat-test-delayed--origin)
  (cl-letf (((symbol-function 'run-with-idle-timer)
             (lambda (_secs _repeat function &rest args)
               (apply function args)
               'timer)))
    (pichat-view--check-pending)))

(defun pichat-test-delayed--minibuffer-window ()
  "Return a non-nil stand-in for an active minibuffer window."
  (minibuffer-window))

;;;; Shared helpers

(ert-deftest pichat-view-when-current-waits-until-the-user-returns ()
  (pichat-test-delayed--with-places
    (let ((request (pichat-view-capture-request))
          calls messages)
      (should (eq pichat-test-delayed--origin request))
      (cl-letf (((symbol-function 'message)
                 (lambda (format &rest args)
                   (push (apply #'format format args) messages))))
        (pichat-test-delayed--move-away)
        (pichat-view-when-current
         request (lambda () (push pichat-view-request calls)) "Thing")
        (should-not calls)
        (should (string-match-p "Thing is ready\\. It continues when you return"
                                (car messages)))
        (should (memq #'pichat-view--check-pending post-command-hook))
        ;; Another command elsewhere leaves it waiting.
        (pichat-view--check-pending)
        (should-not pichat-view--resume-timer)
        (should-not calls)
        ;; Back in the origin, but in the minibuffer: still waiting.
        (cl-letf (((symbol-function 'active-minibuffer-window)
                   #'pichat-test-delayed--minibuffer-window))
          (pichat-test-delayed--return))
        (should-not calls)
        (pichat-test-delayed--return)
        (should (equal '(nil) calls))
        (should-not pichat-view--pending)
        (should-not (memq #'pichat-view--check-pending post-command-hook))))))

(ert-deftest pichat-view-when-current-runs-at-once-and-drops-dead-requests ()
  (pichat-test-delayed--with-places
    (let ((request (pichat-view-capture-request))
          calls)
      (pichat-view-when-current request (lambda () (push 'now calls)) "Thing")
      (should (equal '(now) calls))
      (let ((doomed (generate-new-buffer " *pichat-delayed-doomed*")))
        (cl-letf (((symbol-function 'message) #'ignore))
          (pichat-view-when-current doomed (lambda () (push 'late calls))
                                    "Thing"))
        (kill-buffer doomed))
      (pichat-test-delayed--return)
      (should (equal '(now) calls))
      (should-not pichat-view--pending))))

(ert-deftest pichat-view-request-binding-carries-the-original-place ()
  (pichat-test-delayed--with-places
    (let ((request (pichat-view-capture-request)))
      (pichat-test-delayed--move-away)
      (should (eq pichat-test-delayed--other (pichat-view-capture-request)))
      (let ((pichat-view-request request))
        (should (eq request (pichat-view-capture-request)))
        (should-not (pichat-view-request-current-p
                     (pichat-view-capture-request)))))))

;;;; Session History

(defun pichat-test-delayed--history-response ()
  "Return a one-entry get_tree response."
  (pichat-test-sessions-tree--response
   (list (pichat-test-sessions-tree--message "first" "user" "first"))
   "first"))

(ert-deftest pichat-sessions-list-reply-after-leaving-does-not-display ()
  (dolist (away '(buffer minibuffer here))
    (pichat-test-delayed--with-places
      (let ((session (pichat-session-make :id "session" :session-file "/one"))
            callback displayed messages)
        (unwind-protect
            (cl-letf (((symbol-function 'pichat-rpc-get-tree)
                       (lambda (_session success _error)
                         (setq callback success)
                         "request"))
                      ((symbol-function 'pichat-rpc-cancel-request)
                       (lambda (&rest _args) t))
                      ((symbol-function 'pop-to-buffer)
                       (lambda (buffer &rest _args) (setq displayed buffer)))
                      ((symbol-function 'message)
                       (lambda (format &rest args)
                         (push (apply #'format format args) messages))))
              (pichat-sessions-list session)
              (pcase away
                ('buffer (pichat-test-delayed--move-away))
                ('minibuffer nil))
              (cl-letf (((symbol-function 'active-minibuffer-window)
                         (if (eq away 'minibuffer)
                             #'pichat-test-delayed--minibuffer-window
                           #'ignore)))
                (funcall callback (pichat-test-delayed--history-response)
                         session))
              (let ((history (get-buffer (pichat-buffer-name "Session History"))))
                (with-current-buffer history
                  (should (equal '("first") pichat-sessions--visible-rows)))
                (if (eq away 'here)
                    (should (eq history displayed))
                  (should-not displayed)
                  (should (eq (if (eq away 'buffer)
                                  pichat-test-delayed--other
                                pichat-test-delayed--origin)
                              (window-buffer (selected-window))))
                  (should (string-match-p "Session History is ready in buffer"
                                          (car messages))))))
          (when-let* ((history (get-buffer
                                (pichat-buffer-name "Session History"))))
            (kill-buffer history)))))))

;;;; Saved sessions

(ert-deftest pichat-saved-session-open-after-leaving-creates-chat-without-display ()
  (dolist (away '(t nil))
    (pichat-test-with-clean-state
      (pichat-test-delayed--with-places
        (let ((session (pichat-session-make :cwd "/owner/"))
              (chat (generate-new-buffer " *pichat-delayed-chat*"))
              state-callback displayed ensured messages)
          (unwind-protect
              (cl-letf (((symbol-function 'pichat-start-session)
                         (lambda (&rest _args) session))
                        ((symbol-function 'pichat-session-alive-p) (lambda (_s) t))
                        ((symbol-function 'pichat-rpc-switch-session)
                         (lambda (s _file callback &optional _error)
                           (funcall callback '(:success t :data nil) s)))
                        ((symbol-function 'pichat-rpc-get-state)
                         (lambda (_s callback &optional _error)
                           (setq state-callback callback)))
                        ((symbol-function 'pichat-chat-ensure)
                         (lambda (s &rest _args) (setq ensured s) chat))
                        ((symbol-function 'message)
                         (lambda (format &rest args)
                           (push (apply #'format format args) messages))))
                (pichat-sessions-open-file-independently
                 "/saved/session.jsonl"
                 :display-function (lambda (s) (setq displayed s)))
                (when away (pichat-test-delayed--move-away))
                (funcall state-callback '(:success t :data nil) session)
                (if away
                    (progn
                      (should-not displayed)
                      (should (eq session ensured))
                      (should (eq pichat-test-delayed--other
                                  (window-buffer (selected-window))))
                      (should (cl-some (lambda (text)
                                         (string-match-p
                                          "Saved session is ready in buffer"
                                          text))
                                       messages)))
                  (should (eq session displayed))))
            (kill-buffer chat)))))))

(ert-deftest pichat-saved-session-switch-after-leaving-keeps-windows ()
  (dolist (away '(t nil))
    (pichat-test-with-clean-state
      (pichat-test-delayed--with-places
        (let ((session (pichat-session-make :id "session"))
              (chat (generate-new-buffer " *pichat-delayed-chat*"))
              switch-callback completed ready-request)
          (setf (pichat-session-buffer session) chat)
          (unwind-protect
              (cl-letf (((symbol-function 'pichat-session-alive-p) (lambda (_s) t))
                        ((symbol-function 'pichat-rpc-switch-session)
                         (lambda (_s _file callback &optional _error)
                           (setq switch-callback callback)))
                        ((symbol-function 'pichat-rpc-get-state)
                         (lambda (s callback &optional _error)
                           (funcall callback '(:success t :data nil) s)))
                        ((symbol-function 'pichat-view-complete)
                         (lambda (target &rest _sources)
                           (setq completed target)
                           (set-window-buffer (selected-window) target)))
                        ((symbol-function 'pichat-chat-update-buffer-name) #'ignore)
                        ((symbol-function 'pichat-chat-repaint) #'ignore)
                        ((symbol-function 'message) #'ignore))
                (pichat-sessions-switch-file
                 "/saved/session.jsonl" nil
                 (lambda (_s) (setq ready-request
                                    (list (pichat-view-capture-request))))
                 nil session)
                (when away (pichat-test-delayed--move-away))
                (funcall switch-callback '(:success t :data nil) session)
                (if away
                    (progn
                      (should-not completed)
                      (should (eq pichat-test-delayed--other
                                  (window-buffer (selected-window))))
                      ;; READY's own displays still compare with the request.
                      (should (equal (list pichat-test-delayed--origin)
                                     ready-request)))
                  (should (eq chat completed))
                  (should (equal (list chat) ready-request))))
            (kill-buffer chat)))))))

(ert-deftest pichat-saved-session-picker-waits-for-the-user-after-discovery ()
  (pichat-test-delayed--with-places
    (let (discovered picked)
      (cl-letf (((symbol-function 'pichat-sessions--consult-available-p)
                 (lambda () t))
                ((symbol-function 'pichat-archive-discover)
                 (lambda (_session _buffer ready _unavailable)
                   (setq discovered ready)))
                ((symbol-function 'pichat-consult-sessions)
                 (lambda (&rest _args) (setq picked t)))
                ((symbol-function 'message) #'ignore))
        (pichat-sessions-browse-files-independently)
        (pichat-test-delayed--move-away)
        (funcall discovered 'capability)
        (should-not picked)
        (pichat-test-delayed--return)
        (should picked)))))

(ert-deftest pichat-consult-project-prompt-waits-for-the-user-after-lookup ()
  (pichat-test-delayed--with-places
    (let (projects-callback prompted)
      (cl-letf (((symbol-function 'pichat-consult-available-p) (lambda () t))
                ((symbol-function 'pichat-archive-capability-current-p)
                 (lambda (_capability) t))
                ((symbol-function 'pichat-archive-request)
                 (lambda (_capability _kind _arguments success _failure)
                   (setq projects-callback success)))
                ((symbol-function 'pichat-consult--select-project)
                 (lambda (_projects) (setq prompted t) nil))
                ((symbol-function 'message) #'ignore))
        (pichat-consult-sessions 'capability)
        (pichat-test-delayed--move-away)
        (funcall projects-callback '("project"))
        (should-not prompted)
        (pichat-test-delayed--return)
        (should prompted)))))

;;;; Launcher

(ert-deftest pichat-selected-model-prompt-waits-while-user-is-away ()
  (pichat-test-with-clean-state
    (pichat-test-delayed--with-places
      (let (models-callback prompted opened)
        (cl-letf (((symbol-function 'pichat-list-models-async)
                   (lambda (_search callback)
                     (setq models-callback callback)))
                  ((symbol-function 'run-at-time)
                   (lambda (_time _repeat function &rest args)
                     (apply function args)))
                  ((symbol-function 'completing-read)
                   (lambda (&rest _args) (setq prompted t) "test/chosen"))
                  ((symbol-function 'pichat--open-launch-profile)
                   (lambda (selected _directory) (setq opened selected)))
                  ((symbol-function 'message) #'ignore))
          (pichat--select-model-before-launch
           '(:scope current :reuse new :model prompt) "/tmp/project/")
          (pichat-test-delayed--move-away)
          (funcall models-callback '(("test" . "chosen")))
          (should-not prompted)
          (pichat-test-delayed--return)
          (should prompted)
          (should (equal "test/chosen" (plist-get opened :model))))))))

(ert-deftest pichat-selected-model-ready-after-leaving-creates-chat-without-display ()
  (pichat-test-with-clean-state
    (pichat-test-delayed--with-places
      (let ((chat (generate-new-buffer " *pichat-delayed-chat*"))
            readiness session displayed ensured messages)
        (unwind-protect
            (cl-letf (((symbol-function 'pichat-project-root)
                       (lambda (&optional _directory) "/tmp/project/"))
                      ((symbol-function 'pichat-rpc-start) #'identity)
                      ((symbol-function 'pichat-session-alive-p) (lambda (_s) t))
                      ((symbol-function 'pichat-rpc-get-state)
                       (lambda (target success &optional _failure)
                         (setq session target readiness success)))
                      ((symbol-function 'pichat-chat-ensure)
                       (lambda (s &rest _args) (setq ensured s) chat))
                      ((symbol-function 'message)
                       (lambda (format &rest args)
                         (push (apply #'format format args) messages))))
              (pichat--open-launch-profile
               (list :scope 'current :reuse 'new :model "test/chosen"
                     :thinking "high"
                     :display-function (lambda (target) (setq displayed target)))
               "/tmp/project/")
              (pichat-test-delayed--move-away)
              (funcall readiness
                       '(:success t :data
                                (:model (:provider "test" :id "chosen")
                                        :thinkingLevel "off"))
                       session)
              (should-not displayed)
              (should (eq session ensured))
              (should (eq session pichat-current-session))
              (should (eq pichat-test-delayed--other
                          (window-buffer (selected-window))))
              (should (= 2 (length messages)))
              (should (equal (list "Requested high thinking. Pi reports off")
                             (cl-remove-if-not
                              (lambda (text) (string-prefix-p "Requested " text))
                              messages)))
              (should (string-match-p "PiChat runtime is ready in buffer"
                                      (car messages))))
          (kill-buffer chat))))))

(provide 'pichat-test-delayed-results)
;;; pichat-test-delayed-results.el ends here
