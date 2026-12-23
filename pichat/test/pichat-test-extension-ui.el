;;; pichat-test-extension-ui.el --- Pichat Test Extension Ui -*- lexical-binding: t; -*-

;;; Commentary:

;; Focused PiChat ERT tests loaded by pichat-test.el.

;;; Code:

(require 'pichat-test-support)

(ert-deftest pichat-extension-notifications-are-anchored-multiline-content ()
  (pichat-test-with-unit-session (session proc)
    (let ((pichat-chat-stop-session-on-kill nil)
          buffer)
      (unwind-protect
          (progn
            (setq buffer (pichat-chat-open session))
            (with-current-buffer buffer
              (pichat-chat--on-extension-ui-request
               session 'extension-ui-request
               '(:raw (:method "notify" :notifyType "info"
                       :message "Sandbox Configuration\n  Active mode: default")))
              (goto-char (point-min))
              (search-forward "Sandbox Configuration")
              (let ((position (match-beginning 0)))
                (should (get-text-property
                         position 'pichat-extension-notification))
                (should (eq 'shadow
                            (get-text-property position 'font-lock-face)))
                (should (get-text-property position 'read-only)))
              (should (string-match-p
                       "Sandbox Configuration\n  Active mode: default"
                       (pichat-test-buffer-text buffer)))
              (pichat-chat--on-extension-ui-request
               session 'extension-ui-request
               '(:raw (:method "notify" :notifyType "warning"
                       :message "second notice")))
              (goto-char (point-min))
              (search-forward "second notice")
              (should (eq 'warning
                          (get-text-property (match-beginning 0)
                                             'font-lock-face)))
              (let* ((transcript
                      (pichat-transcript-create
                       :nodes
                       (list
                        (pichat-transcript-node-create
                         :kind 'message :key "entry-1" :role 'assistant
                         :content
                         (list (pichat-transcript-content-create
                                :kind 'prose :index 0
                                :text "later response"))))
                       :diagnostics nil :metadata nil))
                     (context (pichat-chat--canonical-render-context transcript))
                     (fragment (pichat-render-canonical transcript context)))
                (pichat-chat--project-canonical
                 nil transcript fragment context))
              (let ((text (pichat-test-buffer-text buffer)))
                (should (< (string-match "Sandbox Configuration" text)
                           (string-match "second notice" text)
                           (string-match "later response" text)))
                ;; Notices from before the first node stay apart from it.
                (should (string-match-p "Active mode: default\n\n\\[extension warning\\]\nsecond notice\n\n"
                                        text)))
              (pichat-chat--on-extension-ui-request
               session 'extension-ui-request
               '(:raw (:method "setStatus" :statusKey "build"
                       :statusText "working")))
              (goto-char (point-min))
              (search-forward "working")
              (let ((position (match-beginning 0)))
                (should (get-text-property position 'pichat-status))
                (should (get-text-property position 'pichat-extension-status))
                (should (<= (marker-position
                             pichat-chat--extension-status-start)
                            position))
                (should (< position
                           (marker-position
                            pichat-chat--extension-status-end)))
                (should (< position
                           (marker-position pichat-chat--canonical-start))))
              (pichat-chat--on-extension-ui-request
               session 'extension-ui-request
               '(:raw (:method "setStatus" :statusKey "build"
                       :statusText nil)))
              (should-not (string-match-p "working"
                                          (pichat-test-buffer-text buffer)))))
        (when (buffer-live-p buffer) (kill-buffer buffer))))))

(ert-deftest pichat-extension-usage-updates-header-without-body-edits ()
  (pichat-test-with-unit-session (session proc)
    (let ((pichat-chat-stop-session-on-kill nil)
          buffer)
      (unwind-protect
          (progn
            (setq buffer (pichat-chat-open session))
            (setf (pichat-session-context-usage session)
                  '(:tokens 0 :contextWindow 500000 :percent 0))
            (with-current-buffer buffer
              (setq-local pichat-chat-header-show-directory nil)
              (let ((before (buffer-string)))
                (dolist (status '("checking" "codex 82% 5h 59% wk"
                                  "claude 75% 5h · 92% wk" "go 100% roll · 68% mo"
                                  "other 42%" nil))
                  (pichat-chat--on-extension-ui-request
                   session 'extension-ui-request
                   (list :raw (list :method "setStatus" :statusKey "usage"
                                    :statusText status)))
                  (should (equal before (buffer-string)))
                  (cl-letf (((symbol-function 'window-body-width)
                             (lambda (&rest _) 80)))
                    (let ((text (string-trim
                                 (pichat-chat--header-text
                                  session (selected-window)))))
                      (should (equal text
                                     (if status
                                         (concat (cond
                                                  ((string-prefix-p "codex " status) (substring status 6))
                                                  ((string-prefix-p "claude " status) (substring status 7))
                                                  ((string-prefix-p "go " status) (substring status 3))
                                                  (t status))
                                                 " · 0/500k")
                                       "0/500k")))
                      (when status
                        (should (equal status (get-text-property 0 'help-echo text))))))
                  (cl-letf (((symbol-function 'window-body-width)
                             (lambda (&rest _) 8)))
                    (should (equal "0/500k"
                                   (string-trim
                                    (pichat-chat--header-text
                                     session (selected-window))))))))))
        (when (buffer-live-p buffer) (kill-buffer buffer))))))

(ert-deftest pichat-extension-status-burst-coalesces-reprojection ()
  (pichat-test-with-unit-session (session proc)
    (let ((pichat-chat-stop-session-on-kill nil)
          buffer callback callback-args
          (timer (timer-create))
          (projections 0))
      (unwind-protect
          (progn
            (setq buffer (pichat-chat-open session))
            (cl-letf (((symbol-function 'run-with-idle-timer)
                       (lambda (_delay _repeat function &rest args)
                         (setq callback function callback-args args)
                         timer))
                      ((symbol-function 'cancel-timer) #'ignore)
                      ((symbol-function 'pichat-chat--project-extension-statuses)
                       (lambda () (cl-incf projections))))
              (with-current-buffer buffer
                (dolist (text '("usage 1" "usage 2" "usage 3"))
                  (pichat-chat--on-extension-ui-request
                   session 'extension-ui-request
                   (list :raw (list :method "setStatus"
                                    :statusKey "build"
                                    :statusText text))))
                (should (= 1 projections))
                (should (equal "usage 3"
                               (gethash "build"
                                        pichat-chat--extension-statuses))))
              (apply callback callback-args)
              (should (= 2 projections))))
        (when (buffer-live-p buffer) (kill-buffer buffer))))))

(ert-deftest pichat-extension-status-stays-below-header-as-content-grows ()
  (pichat-test-with-unit-session (session proc)
    (let ((pichat-chat-stop-session-on-kill nil)
          buffer status-position)
      (unwind-protect
          (progn
            (setq buffer (pichat-chat-open session))
            (with-current-buffer buffer
              (pichat-chat--on-extension-ui-request
               session 'extension-ui-request
               '(:raw (:method "setStatus" :statusKey "sandbox"
                       :statusText "Sandbox: default")))
              (goto-char (point-min))
              (search-forward "Sandbox: default")
              (setq status-position (match-beginning 0))
              (pichat-pi-live-draft-apply
               pichat-chat--live-draft
               '(:type "message_end"
                 :message (:role "assistant"
                           :content ((:type "text" :text "live response")))))
              (pichat-chat--project-live-tail)
              (goto-char (point-min))
              (search-forward "Sandbox: default")
              (should (= status-position (match-beginning 0)))
              (should (< (match-beginning 0)
                         (marker-position pichat-chat--canonical-start)))
              (let* ((transcript
                      (pichat-transcript-create
                       :nodes
                       (list
                        (pichat-transcript-node-create
                         :kind 'message :key "entry-1" :role 'assistant
                         :content
                         (list (pichat-transcript-content-create
                                :kind 'prose :index 0
                                :text "canonical response"))))
                       :diagnostics nil :metadata nil))
                     (context (pichat-chat--canonical-render-context transcript))
                     (fragment (pichat-render-canonical transcript context)))
                (pichat-chat--project-canonical
                 nil transcript fragment context))
              (goto-char (point-min))
              (search-forward "Sandbox: default")
              (should (= status-position (match-beginning 0)))
              (should (< (match-beginning 0)
                         (marker-position pichat-chat--canonical-start)))
              (should (string-match-p "canonical response"
                                      (pichat-test-buffer-text buffer)))))
        (when (buffer-live-p buffer) (kill-buffer buffer))))))

(ert-deftest pichat-extension-fire-and-forget-ui-updates-native-chat-state ()
  (pichat-test-with-unit-session (session proc)
    (let ((pichat-chat-stop-session-on-kill nil)
          buffer)
      (unwind-protect
          (progn
            (setq buffer (pichat-chat-open session))
            (with-current-buffer buffer
              (pichat-chat--on-extension-ui-request
               session 'extension-ui-request
               '(:raw (:method "setWidget" :widgetKey "plan"
                       :widgetLines ["Step one" "Step two"]
                       :widgetPlacement "aboveEditor")))
              (pichat-chat--on-extension-ui-request
               session 'extension-ui-request
               '(:raw (:method "setTitle" :title "Pi plan mode")))
              (pichat-chat--on-extension-ui-request
               session 'extension-ui-request
               '(:raw (:method "set_editor_text" :text "prefilled prompt")))
              (should (equal "Pi plan mode" pichat-chat--extension-title))
              (should (gethash "plan" pichat-chat--extension-widgets))
              (should (pichat-chat--prompt-live-p))
              (should (<= (marker-position pichat-chat--widget-end)
                          (marker-position pichat-chat--prompt-start)))
              (should (string-match-p "Step one" (pichat-test-buffer-text buffer)))
              (should (equal "prefilled prompt" (pichat-chat--input-text)))
              (should (string-match-p "Pi plan mode" (pichat-chat--mode-line-status)))
              (pichat-chat-set-status 'test "[status] keep")
              (let* ((transcript (pichat-transcript-create
                                  :nodes nil :diagnostics nil :metadata nil))
                     (context (pichat-chat--canonical-render-context))
                     (fragment (pichat-render-canonical transcript context)))
                (pichat-chat--project-canonical nil transcript fragment context))
              (should (pichat-chat--prompt-live-p))
              (should (string-match-p "Step one" (pichat-test-buffer-text buffer)))
              (should (string-match-p "status.*keep"
                                      (pichat-test-buffer-text buffer)))))
        (when (buffer-live-p buffer) (kill-buffer buffer))))))

(ert-deftest pichat-extension-ui-cancels-when-owning-chat-buffer-dies ()
  (pichat-test-with-unit-session (session proc)
    (let ((pichat-chat-stop-session-on-kill nil)
          buffer cancelled)
      (setq buffer (pichat-chat-open session))
      (cl-letf (((symbol-function 'run-at-time) (lambda (&rest _args) 'deferred))
                ((symbol-function 'pichat-rpc-extension-ui-cancel)
                 (lambda (_session id) (push id cancelled))))
        (with-current-buffer buffer
          (pichat-chat--on-extension-ui-request
           session 'extension-ui-request
           '(:raw (:id "dialog-1" :method "input" :title "Question")))
          (should (= 1 pichat-chat--pending-ui-count)))
        (kill-buffer buffer)
        (should (equal '("dialog-1") cancelled))))))

(ert-deftest pichat-extension-ui-clears-pending-request-when-session-dies ()
  (pichat-test-with-unit-session (session proc)
    (let ((pichat-chat-stop-session-on-kill nil)
          buffer)
      (unwind-protect
          (progn
            (setq buffer (pichat-chat-open session))
            (cl-letf (((symbol-function 'run-at-time)
                       (lambda (&rest _args) 'deferred)))
              (with-current-buffer buffer
                (pichat-chat--on-extension-ui-request
                 session 'extension-ui-request
                 '(:raw (:id "dialog-death" :method "confirm" :title "Question")))
                (should (= 1 pichat-chat--pending-ui-count))))
            (delete-process proc)
            (pichat-test-wait-until
             (lambda ()
               (with-current-buffer buffer
                 (zerop pichat-chat--pending-ui-count)))
             2 "extension dialog cleanup after process death"))
        (when (buffer-live-p buffer) (kill-buffer buffer))))))

(ert-deftest pichat-extension-ui-background-request-waits-for-owning-chat ()
  (pichat-test-with-unit-session (session proc)
    (let ((pichat-chat-stop-session-on-kill nil)
          (other (generate-new-buffer " *pichat-unrelated*"))
          buffer observed-counts)
      (unwind-protect
          (progn
            (setq buffer (pichat-chat-open session))
            (pichat-on
             'user-input-pending-changed
             (lambda (_session _event plist)
               (push (plist-get plist :count) observed-counts)))
            (switch-to-buffer other)
            (cl-letf (((symbol-function 'run-at-time)
                       (lambda (&rest _args)
                         (ert-fail "Background request must not schedule a reader"))))
              (with-current-buffer buffer
                (pichat-chat--on-extension-ui-request
                 session 'extension-ui-request
                 '(:raw (:id "background-dialog" :method "input"
                         :title "Question")))
                (should (= 1 (pichat-chat-pending-user-input-count session)))
                (should (equal '(1) observed-counts)))))
        (when (buffer-live-p buffer) (kill-buffer buffer))
        (when (buffer-live-p other) (kill-buffer other))))))

(ert-deftest pichat-extension-ui-rechecks-selection-before-reader-runs ()
  (pichat-test-with-unit-session (session proc)
    (let ((pichat-chat-stop-session-on-kill nil)
          (other (generate-new-buffer " *pichat-race-target*"))
          buffer callback callback-args
          prompts responses)
      (unwind-protect
          (progn
            (setq buffer (pichat-chat-open session))
            (cl-letf (((symbol-function 'run-at-time)
                       (lambda (_delay _repeat function &rest args)
                         (setq callback function callback-args args)
                         'deferred))
                      ((symbol-function 'yes-or-no-p)
                       (lambda (prompt) (push prompt prompts) t))
                      ((symbol-function 'pichat-rpc-extension-ui-confirm)
                       (lambda (_session id value)
                         (push (list id value) responses))))
              (with-current-buffer buffer
                (pichat-chat--on-extension-ui-request
                 session 'extension-ui-request
                 '(:raw (:id "racy-dialog" :method "confirm"
                         :title "Approve" :message "Proceed?"))))
              (should callback)
              (switch-to-buffer other)
              (apply callback callback-args)
              (should-not prompts)
              (with-current-buffer buffer
                (should (= 1 pichat-chat--pending-ui-count)))
              (switch-to-buffer buffer)
              (setq callback nil)
              (let (focused)
                (cl-letf (((symbol-function 'frame-focus-state)
                           (lambda (&optional _frame) focused)))
                  (funcall after-focus-change-function)
                  (should-not callback)
                  (setq focused t)
                  (funcall after-focus-change-function)))
              (should callback)
              (should-not prompts)
              (apply callback callback-args)
              (should (equal '("Approve: Proceed? ") prompts))
              (should (equal '(("racy-dialog" t)) responses))
              (with-current-buffer buffer
                (should (zerop pichat-chat--pending-ui-count)))))
        (when (buffer-live-p buffer) (kill-buffer buffer))
        (when (buffer-live-p other) (kill-buffer other))))))

(ert-deftest pichat-extension-ui-eligibility-requires-focus-and-free-minibuffer ()
  (pichat-test-with-unit-session (session proc)
    (let ((pichat-chat-stop-session-on-kill nil)
          buffer)
      (unwind-protect
          (progn
            (setq buffer (pichat-chat-open session))
            (with-current-buffer buffer
              (puthash "eligible" '(:id "eligible")
                       pichat-chat--pending-ui-requests)
              (let ((noninteractive nil))
                (cl-letf (((symbol-function 'frame-focus-state)
                           (lambda (&optional _frame) nil)))
                  (should-not
                   (pichat-chat--ui-request-eligible-p session "eligible"))))
              (cl-letf (((symbol-function 'active-minibuffer-window)
                         (lambda () (selected-window))))
                (should-not
                 (pichat-chat--ui-request-eligible-p session "eligible")))))
        (when (buffer-live-p buffer) (kill-buffer buffer))))))

(ert-deftest pichat-extension-ui-serializes-multiple-requests-in-arrival-order ()
  (pichat-test-with-unit-session (session proc)
    (let ((pichat-chat-stop-session-on-kill nil)
          buffer callback callback-args prompts responses)
      (unwind-protect
          (progn
            (setq buffer (pichat-chat-open session))
            (cl-letf (((symbol-function 'run-at-time)
                       (lambda (_delay _repeat function &rest args)
                         (setq callback function callback-args args)
                         'deferred))
                      ((symbol-function 'yes-or-no-p)
                       (lambda (prompt) (push prompt prompts) t))
                      ((symbol-function 'pichat-rpc-extension-ui-confirm)
                       (lambda (_session id _value) (push id responses))))
              (with-current-buffer buffer
                (pichat-chat--on-extension-ui-request
                 session 'extension-ui-request
                 '(:raw (:id "first" :method "confirm")))
                (pichat-chat--on-extension-ui-request
                 session 'extension-ui-request
                 '(:raw (:id "second" :method "confirm"
                         :title "Approve" :message "Proceed")))
                (should (= 2 pichat-chat--pending-ui-count)))
              (apply callback callback-args)
              (with-current-buffer buffer
                (should (= 1 pichat-chat--pending-ui-count)))
              (apply callback callback-args)
              (should (equal '("first" "second") (nreverse responses)))
              (should (equal '("Pi asks: Confirm? " "Approve: Proceed? ")
                             (nreverse prompts)))
              (with-current-buffer buffer
                (should (zerop pichat-chat--pending-ui-count)))))
        (when (buffer-live-p buffer) (kill-buffer buffer))))))

(ert-deftest pichat-extension-ui-retired-reader-cannot-consume-reused-id-after-stop ()
  (pichat-test-with-unit-session (session proc)
    (let ((pichat-chat-stop-session-on-kill nil)
          buffer replacement scheduled cancelled responses
          (readers 0))
      (unwind-protect
          (save-window-excursion
            (setq buffer (pichat-chat-open session))
            (cl-letf (((symbol-function 'run-at-time)
                       (lambda (_delay _repeat function &rest args)
                         (push (cons function args) scheduled)
                         'deferred))
                      ((symbol-function 'pichat-rpc-extension-ui-cancel)
                       (lambda (_session id) (push id cancelled)))
                      ((symbol-function 'yes-or-no-p)
                       (lambda (&rest _) (cl-incf readers) t))
                      ((symbol-function 'pichat-rpc-extension-ui-confirm)
                       (lambda (_session id value) (push (list id value) responses))))
              (with-current-buffer buffer
                (pichat-chat--set-input-text "keep draft")
                (pichat-chat--on-extension-ui-request
                 session 'extension-ui-request
                 '(:raw (:id "reused-id" :method "confirm" :title "Old process"))))
              (should (= 1 (length scheduled)))
              (let ((old (car scheduled)))
                (pichat-stop-session session)
                (should-not (process-live-p proc))
                (with-current-buffer buffer
                  (should (zerop pichat-chat--pending-ui-count)))
                (setq replacement (pichat-test--make-unit-process session))
                (with-current-buffer buffer
                  (pichat-chat--on-extension-ui-request
                   session 'extension-ui-request
                   '(:raw (:id "reused-id" :method "confirm" :title "New process"))))
                (should (= 2 (length scheduled)))
                (let ((before (copy-sequence cancelled)))
                  (apply (car old) (cdr old))
                  (should (equal before cancelled)))
                (should (zerop readers))
                (should-not responses)
                (with-current-buffer buffer
                  (should (= 1 pichat-chat--pending-ui-count)))
                (apply (caar scheduled) (cdar scheduled))
                (should (= 1 readers))
                (should (equal '(("reused-id" t)) responses))
                (with-current-buffer buffer
                  (should (zerop pichat-chat--pending-ui-count))
                  (should (equal "keep draft" (pichat-chat--input-text)))))))
        (when (buffer-live-p buffer) (kill-buffer buffer))
        (when (and replacement (process-live-p replacement))
          (delete-process replacement))
        (when (and replacement (buffer-live-p (process-buffer replacement)))
          (kill-buffer (process-buffer replacement)))))))

(ert-deftest pichat-extension-ui-pending-count-requires-exact-owning-chat ()
  (pichat-test-with-unit-session (session proc)
    (let ((pichat-chat-stop-session-on-kill nil)
          buffer)
      (unwind-protect
          (progn
            (setq buffer (pichat-chat-open session))
            (with-current-buffer buffer
              (puthash "one" '(:id "one") pichat-chat--pending-ui-requests)
              (setq pichat-chat--pending-ui-count 1))
            (should (= 1 (pichat-chat-pending-user-input-count session)))
            (let ((other-session (pichat-session-make)))
              (should (zerop
                       (pichat-chat-pending-user-input-count other-session)))))
        (when (buffer-live-p buffer) (kill-buffer buffer))))))

;;; Request tracking under failure

(defvar pichat-test-ui--scheduled nil
  "Callbacks that chats scheduled, newest first, as (FUNCTION . ARGS).")

(defmacro pichat-test-ui--with-chat (spec &rest body)
  "Run BODY in a selected chat with recorded replies and manual scheduling.
SPEC is (SESSION BUFFER REPLIES).  REPLIES collects (KIND ID VALUE), newest
first.  BODY starts scheduled dialogs with `pichat-test-ui--run'."
  (declare (indent 1))
  (pcase-let ((`(,session ,buffer ,replies) spec))
    `(pichat-test-with-unit-session (,session proc)
       (let ((pichat-chat-stop-session-on-kill nil)
             (pichat-test-ui--scheduled nil)
             ,buffer ,replies)
         (unwind-protect
             (save-window-excursion
               (setq ,buffer (pichat-chat-open ,session))
               (cl-letf (((symbol-function 'run-at-time)
                          (lambda (_delay _repeat function &rest args)
                            (push (cons function args) pichat-test-ui--scheduled)
                            'deferred))
                         ((symbol-function 'pichat-rpc-extension-ui-value)
                          (lambda (_session id value) (push (list 'value id value) ,replies)))
                         ((symbol-function 'pichat-rpc-extension-ui-confirm)
                          (lambda (_session id value) (push (list 'confirm id value) ,replies)))
                         ((symbol-function 'pichat-rpc-extension-ui-cancel)
                          (lambda (_session id) (push (list 'cancel id nil) ,replies))))
                 (with-current-buffer ,buffer ,@body)))
           (when (buffer-live-p ,buffer) (kill-buffer ,buffer)))))))

(defun pichat-test-ui--ask (session &rest raw)
  "Deliver dialog RAW to SESSION's chat as the event bus does."
  (pichat-emit session 'extension-ui-request
               :raw (append '(:type "extension_ui_request") raw)))

(defun pichat-test-ui--run ()
  "Run the newest scheduled dialog activation, if any."
  (when-let* ((entry (pop pichat-test-ui--scheduled)))
    (apply (car entry) (cdr entry))))

(ert-deftest pichat-extension-ui-display-error-keeps-the-request-pending ()
  (pichat-test-ui--with-chat (session buffer replies)
    (cl-letf (((symbol-function 'yes-or-no-p)
               (lambda (&rest _) (error "Display broke on rm -rf secret"))))
      (pichat-test-ui--ask session :id "one" :method "confirm" :title "Proceed")
      (pichat-test-ui--run))
    (should-not replies)
    (should (= 1 (pichat-chat-pending-user-input-count session)))
    ;; A failed prompt does not reopen by itself.
    (pichat-chat--maybe-start-next-ui-request session)
    (should-not pichat-test-ui--scheduled)))

(ert-deftest pichat-extension-ui-failed-reply-keeps-the-request-pending ()
  (pichat-test-ui--with-chat (session buffer replies)
    (let ((attempts 0))
      (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) t))
                ((symbol-function 'pichat-rpc-extension-ui-confirm)
                 (lambda (&rest _) (cl-incf attempts) (error "Broken pipe"))))
        (pichat-test-ui--ask session :id "one" :method "confirm" :title "Proceed")
        (pichat-test-ui--run)
        (pichat-chat--maybe-start-next-ui-request session)
        (pichat-test-ui--run))
      ;; Pi may have the answer: neither it nor a cancellation is sent again.
      (should (= 1 attempts))
      (should-not replies)
      (should (= 1 (pichat-chat-pending-user-input-count session))))))

(ert-deftest pichat-extension-ui-failed-cancellation-keeps-the-request-pending ()
  (pichat-test-ui--with-chat (session buffer replies)
    (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) (signal 'quit nil)))
              ((symbol-function 'pichat-rpc-extension-ui-cancel)
               (lambda (&rest _) (error "Broken pipe"))))
      (pichat-test-ui--ask session :id "one" :method "confirm" :title "Proceed")
      (ignore-errors (pichat-test-ui--run))
      (should (= 1 (pichat-chat-pending-user-input-count session))))))

(ert-deftest pichat-extension-ui-request-without-a-chat-stays-pending ()
  (pichat-test-with-unit-session (session proc)
    (let ((pichat-chat-stop-session-on-kill nil) buffer)
      (unwind-protect
          (save-window-excursion
            (pichat-rpc--dispatch-event
             session '(:type "extension_ui_request" :id "unowned" :method "select"
                       :title "Choose" :options ("a" "b")))
            (should (= 1 (pichat-chat-pending-user-input-count session)))
            (setq buffer (pichat-chat-ensure session))
            (should (= 1 (pichat-chat-pending-user-input-count session)))
            (should (gethash "unowned" (buffer-local-value
                                        'pichat-chat--pending-ui-requests buffer))))
        (when (buffer-live-p buffer) (kill-buffer buffer))))))

(ert-deftest pichat-extension-ui-duplicate-id-counts-once ()
  (pichat-test-ui--with-chat (session buffer replies)
    (dotimes (_ 2)
      (pichat-test-ui--ask session :id "same" :method "confirm" :title "Proceed"))
    (should (= 1 (pichat-chat-pending-user-input-count session)))
    (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) t)))
      (pichat-test-ui--run)
      (pichat-test-ui--run))
    (should (equal '((confirm "same" t)) replies))
    (should (zerop (pichat-chat-pending-user-input-count session)))))

(ert-deftest pichat-extension-ui-old-reader-leaves-a-reused-id-alone ()
  ;; The process is replaced while its prompt is open, and the new process
  ;; asks under the same ID.
  (pichat-test-ui--with-chat (session buffer replies)
    (cl-letf (((symbol-function 'yes-or-no-p)
               (lambda (&rest _)
                 (pichat-chat--cancel-pending-ui-requests)
                 (cl-incf (pichat-session-process-generation session))
                 (pichat-test-ui--ask session :id "same" :method "confirm"
                                      :title "New process")
                 t)))
      (setf (pichat-session-process-generation session) 1)
      (pichat-test-ui--ask session :id "same" :method "confirm" :title "Old process")
      (pichat-test-ui--run))
    (should-not (assq 'confirm replies))
    (should (= 1 (pichat-chat-pending-user-input-count session)))))

(ert-deftest pichat-extension-ui-answer-after-source-rebinding-is-not-sent ()
  (pichat-test-ui--with-chat (session buffer replies)
    (cl-letf (((symbol-function 'yes-or-no-p)
               (lambda (&rest _) (cl-incf pichat-chat--source-generation) t)))
      (pichat-test-ui--ask session :id "one" :method "confirm" :title "Proceed")
      (pichat-test-ui--run))
    (should-not replies)
    (should (= 1 (pichat-chat-pending-user-input-count session)))))

(ert-deftest pichat-extension-ui-abort-keeps-the-request-and-says-so ()
  (pichat-test-ui--with-chat (session buffer replies)
    (let (said)
      (cl-letf (((symbol-function 'pichat-backend-abort-session) #'ignore)
                ((symbol-function 'pichat-backend-clear-session-queue) #'ignore)
                ((symbol-function 'message)
                 (lambda (format &rest args)
                   (when format (push (apply #'format format args) said)))))
        (pichat-test-ui--ask session :id "one" :method "confirm" :title "Proceed")
        (pichat-chat-abort))
      (should-not replies)
      (should (= 1 (pichat-chat-pending-user-input-count session)))
      (should (cl-some (lambda (text) (string-match-p "waits for your answer" text)) said)))))

(ert-deftest pichat-extension-ui-failure-does-not-let-a-later-request-overtake ()
  (pichat-test-ui--with-chat (session buffer replies)
    (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) (error "Display broke"))))
      (pichat-test-ui--ask session :id "first" :method "confirm" :title "First")
      (pichat-test-ui--ask session :id "second" :method "confirm" :title "Second")
      (pichat-test-ui--run))
    (should (= 2 (pichat-chat-pending-user-input-count session)))
    (should-not pichat-test-ui--scheduled)))

(ert-deftest pichat-extension-ui-failure-diagnostics-omit-the-request-text ()
  (pichat-test-ui--with-chat (session buffer replies)
    (cl-letf (((symbol-function 'yes-or-no-p)
               (lambda (&rest _) (error "Broke on rm -rf secret"))))
      (pichat-test-ui--ask session :id "one" :method "confirm" :title "Proceed")
      (pichat-test-ui--run))
    (let ((record (car (pichat-session-diagnostics session))))
      (should record)
      (should-not (string-match-p "secret" (format "%S" record))))))

(ert-deftest pichat-extension-ui-request-expires-with-its-own-timeout ()
  (pichat-test-ui--with-chat (session buffer replies)
    (pichat-test-ui--ask session :id "timed" :method "confirm" :title "Proceed"
                         :timeout 5000)
    (let ((expire (cl-find #'pichat-chat--expire-ui-request
                           pichat-test-ui--scheduled :key #'car)))
      (should expire)
      (apply (car expire) (cdr expire)))
    ;; Pi resolved it already: there is nothing to answer or cancel.
    (should-not replies)
    (should (zerop (pichat-chat-pending-user-input-count session)))))

(ert-deftest pichat-extension-ui-failed-tool-call-is-not-run-again ()
  (pichat-test-ui--with-chat (session buffer replies)
    (let ((runs 0))
      (cl-letf (((symbol-function 'pichat-bridge-transport-handle)
                 (lambda (&rest _) (cl-incf runs) (error "Broken pipe"))))
        (pichat-test-ui--ask session :id "tool" :method "editor"
                             :title "__pichat_tool_call__" :prefill "{}")
        (pichat-test-ui--run)
        (should (= 1 (pichat-chat-pending-user-input-count session)))
        (pichat-chat-review-request session)
        (with-current-buffer (window-buffer (selected-window))
          (should-error (pichat-chat-request-answer) :type 'user-error)
          (should (= 1 runs))
          (cl-letf (((symbol-function 'y-or-n-p) (lambda (&rest _) t)))
            (pichat-chat-request-cancel))))
      (should (equal '((cancel "tool" nil)) replies))
      (should (zerop (pichat-chat-pending-user-input-count session))))))

(ert-deftest pichat-extension-ui-failed-close-holds-the-request-for-the-next-chat ()
  (pichat-test-ui--with-chat (session buffer replies)
    (pichat-test-ui--ask session :id "one" :method "confirm" :title "Proceed")
    (cl-letf (((symbol-function 'pichat-rpc-extension-ui-cancel)
               (lambda (&rest _) (error "Broken pipe"))))
      (kill-buffer buffer))
    (should (= 1 (pichat-chat-pending-user-input-count session)))
    (let ((next (pichat-chat-ensure session)))
      (unwind-protect
          (should (= 1 (buffer-local-value 'pichat-chat--pending-ui-count next)))
        (kill-buffer next)))))

;;; Long requests and their review

(defconst pichat-test-ui--command
  (concat "find /srv/fixture -type f \\\n"
          (mapconcat (lambda (n) (format "  -not -name 'part-%d' \\\n" n))
                     (number-sequence 1 60) "")
          "  -print")
  "Long multiline command quoted by fixture requests.")

(defconst pichat-test-ui--options
  '("Allow once" "Allow for session" "Deny" "Decline and stop"))

(defun pichat-test-ui--ask-long (session id)
  "Ask SESSION to approve the fixture command under ID."
  (pichat-test-ui--ask session :id id :method "select"
                       :title (concat "Dangerous command: fixture\n\n"
                                      pichat-test-ui--command)
                       :options pichat-test-ui--options))

(defmacro pichat-test-ui--with-review (spec &rest body)
  "Run BODY in the review view of one long select request.
SPEC is as for `pichat-test-ui--with-chat'."
  (declare (indent 1))
  `(pichat-test-ui--with-chat ,spec
     (pichat-chat--set-input-text "keep draft")
     (pichat-test-ui--ask-long ,(car spec) "long")
     (pichat-test-ui--run)
     (pichat-chat-review-request)
     (with-current-buffer (window-buffer (selected-window))
       (unwind-protect (progn ,@body)
         (when-let* ((view (get-buffer (pichat-buffer-name
                                        "Request" (pichat-session-runtime-id
                                                   ,(car spec))))))
           (kill-buffer view))))))

(ert-deftest pichat-extension-ui-long-request-boundary ()
  (cl-flet ((long-p (width &rest raw) (pichat-chat--ui-request-long-p raw width)))
    ;; "Title: " is 7 columns, and the cursor needs one more.
    (should-not (long-p 8 :method "input" :title "Title"))
    (should (long-p 7 :method "input" :title "Title"))
    (should (long-p 8 :method "input" :title "日本語"))
    (should-not (long-p 9 :method "input" :title "日本語"))
    (should (long-p 80 :method "input" :title "One\nTwo"))
    (should-not (long-p 80 :method "input" :title "One\n"))
    (should (long-p 80 :method "confirm" :title "Run" :message "a\nb"))
    (should (long-p 80 :method "select" :title "Pick" :options '("a" "b\nc")))
    (should (long-p 20 :method "select" :title "Pick"
                    :options (vector (make-string 20 ?x))))
    (should (long-p 80 :method "editor" :title "Edit" :prefill "a\nb"))))

(ert-deftest pichat-extension-ui-long-request-waits-in-a-safe-panel ()
  (pichat-test-ui--with-chat (session buffer replies)
    (let (said)
      (pichat-chat--set-input-text "keep draft")
      (cl-letf (((symbol-function 'completing-read)
                 (lambda (&rest _) (ert-fail "A long request must not prompt")))
                ((symbol-function 'message)
                 (lambda (format &rest args)
                   (when format (push (apply #'format format args) said)))))
        (pichat-test-ui--ask-long session "long")
        (pichat-test-ui--run))
      (should (eq buffer (window-buffer (selected-window))))
      (should (= 1 (pichat-chat-pending-user-input-count session)))
      (should (equal "keep draft" (pichat-chat--input-text)))
      (should-not replies)
      (dolist (text (list (pichat-test-buffer-text buffer)
                          (string-join said "\n")
                          (pichat-chat-pending-user-input-summary session)
                          (pichat-session-manager--details session)))
        (should (string-match-p "Dangerous command: fixture" text))
        (should-not (string-match-p "find /srv" text)))
      ;; The panel is above the prompt and opens the review.
      (goto-char (point-min))
      (search-forward "Dangerous command")
      (should (< (point) pichat-chat--prompt-start))
      (should (eq #'pichat-chat-review-request (key-binding (kbd "RET")))))))

(ert-deftest pichat-extension-ui-review-shows-the-full-text ()
  (pichat-test-ui--with-review (session buffer replies)
    (should (derived-mode-p 'pichat-chat-request-mode))
    (should buffer-read-only)
    (goto-char (point-min))
    (should (search-forward pichat-test-ui--command nil t))
    (dolist (option pichat-test-ui--options)
      (should (search-forward option nil t)))
    (dolist (binding '(("a" . pichat-chat-request-answer) ("g" . revert-buffer)
                       ("q" . quit-window) ("?" . describe-mode)))
      (should (eq (cdr binding) (lookup-key pichat-chat-request-mode-map
                                            (kbd (car binding))))))
    (goto-char 40)
    (revert-buffer)
    (should (= 40 (point)))
    (should-not replies)))

(ert-deftest pichat-extension-ui-leaving-a-review-sends-nothing ()
  (dolist (leave (list #'quit-window
                       (lambda () (kill-buffer (current-buffer)))
                       (lambda ()
                         (cl-letf (((symbol-function 'read-multiple-choice)
                                    (lambda (&rest _) (signal 'quit nil))))
                           (condition-case nil (pichat-chat-request-answer)
                             (quit nil))))
                       (lambda ()
                         (cl-letf (((symbol-function 'y-or-n-p) #'ignore))
                           (should-error (pichat-chat-request-cancel)
                                         :type 'user-error)))))
    (pichat-test-ui--with-review (session buffer replies)
      (funcall leave)
      (should-not replies)
      (should (= 1 (pichat-chat-pending-user-input-count session)))
      ;; It can be reviewed again.
      (pichat-chat-review-request session)
      (with-current-buffer (window-buffer (selected-window))
        (should (pichat-chat--review-target)))
      (with-current-buffer buffer
        (should (equal "keep draft" (pichat-chat--input-text)))))))

(ert-deftest pichat-extension-ui-review-answer-sends-the-original-option ()
  (pichat-test-ui--with-review (session buffer replies)
    (let ((view (current-buffer)) offered)
      (cl-letf (((symbol-function 'read-multiple-choice)
                 (lambda (_prompt choices &rest _)
                   (setq offered choices)
                   (nth 2 choices))))
        (pichat-chat-request-answer))
      (should (equal '((value "long" "Deny")) replies))
      ;; No initials: repeating `a' must not choose an approval.
      (should (equal '(?1 ?2 ?3 ?4) (mapcar #'car offered)))
      (should-not (buffer-live-p view))
      (should (zerop (pichat-chat-pending-user-input-count session)))
      (should-not (string-match-p "Dangerous command"
                                  (pichat-test-buffer-text buffer))))))

(ert-deftest pichat-extension-ui-review-reads-many-options-with-completion ()
  (let ((options '("one" "two" "three" "four" "five")) metadata)
    (cl-letf (((symbol-function 'read-multiple-choice)
               (lambda (&rest _) (ert-fail "Too many options for single keys")))
              ((symbol-function 'completing-read)
               (lambda (_prompt collection _predicate match _initial history &rest _)
                 (setq metadata completion-extra-properties)
                 (should (equal options collection))
                 (should match)
                 ;; t: the choice enters no history.
                 (should (eq t history))
                 "four")))
      (should (equal "four" (pichat-chat--choose-ui-option options)))
      (should (eq 'pichat-request-option (plist-get metadata :category))))
    ;; An empty answer is no decision.
    (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "")))
      (should-error (pichat-chat--choose-ui-option options) :type 'user-error))))

(ert-deftest pichat-extension-ui-review-cancel-tells-the-extension ()
  (pichat-test-ui--with-review (session buffer replies)
    (cl-letf (((symbol-function 'y-or-n-p) (lambda (&rest _) t)))
      (pichat-chat-request-cancel))
    (should (equal '((cancel "long" nil)) replies))
    (should (zerop (pichat-chat-pending-user-input-count session)))))

(ert-deftest pichat-extension-ui-stale-review-cannot-answer ()
  (dolist (change '(answered source generation ended))
    (ert-info ((format "change: %s" change))
      (pichat-test-ui--with-review (session buffer replies)
        (with-current-buffer buffer
          (pcase change
            ('answered (pichat-chat--retire-ui-request "long")
                       (pichat-chat--update-pending-ui-count))
            ('source (cl-incf pichat-chat--source-generation))
            ('generation (setf (pichat-session-process-generation session) 99))
            ('ended (delete-process (pichat-session-process session)))))
        (should-error (pichat-chat-request-answer) :type 'user-error)
        (should-error (pichat-chat-request-cancel) :type 'user-error)
        (should-not (assq 'value replies))
        (should (string-match-p "no longer waiting"
                                (pichat-chat--request-review-header)))))))

(ert-deftest pichat-extension-ui-change-during-the-review-prompt-sends-nothing ()
  (pichat-test-ui--with-review (session buffer replies)
    (cl-letf (((symbol-function 'read-multiple-choice)
               (lambda (_prompt choices &rest _)
                 (with-current-buffer buffer (cl-incf pichat-chat--source-generation))
                 (car choices))))
      (pichat-chat-request-answer))
    (should-not replies)
    ;; A fresh review of the still pending request can answer it.
    (should (= 1 (pichat-chat-pending-user-input-count session)))
    (pichat-chat-review-request session)
    (with-current-buffer (window-buffer (selected-window))
      (cl-letf (((symbol-function 'read-multiple-choice)
                 (lambda (_prompt choices &rest _) (nth 3 choices))))
        (pichat-chat-request-answer)))
    (should (equal '((value "long" "Decline and stop")) replies))))

(ert-deftest pichat-extension-ui-review-retries-after-a-failed-reply ()
  (pichat-test-ui--with-review (session buffer replies)
    (cl-letf (((symbol-function 'read-multiple-choice)
               (lambda (_prompt choices &rest _) (nth 2 choices))))
      (cl-letf (((symbol-function 'pichat-rpc-extension-ui-value)
                 (lambda (&rest _) (error "Broken pipe"))))
        (pichat-chat-request-answer))
      (should (= 1 (pichat-chat-pending-user-input-count session)))
      (should (string-match-p "Pi may have received it" (buffer-string)))
      (should (string-match-p "· failed" (pichat-test-buffer-text buffer)))
      (pichat-chat-request-answer))
    (should (equal '((value "long" "Deny")) replies))))

(ert-deftest pichat-extension-ui-next-request-starts-after-the-review ()
  (pichat-test-ui--with-review (session buffer replies)
    (with-current-buffer buffer
      (pichat-test-ui--ask session :id "short" :method "confirm" :title "Next"))
    (should-not pichat-test-ui--scheduled)
    (cl-letf (((symbol-function 'read-multiple-choice)
               (lambda (_prompt choices &rest _) (nth 2 choices)))
              ((symbol-function 'yes-or-no-p) (lambda (&rest _) t)))
      (pichat-chat-request-answer)
      (should (eq buffer (window-buffer (selected-window))))
      (pichat-test-ui--run))
    (should (equal '((value "long" "Deny") (confirm "short" t))
                   (nreverse replies)))))

(ert-deftest pichat-extension-ui-reviews-of-two-runtimes-stay-apart ()
  (pichat-test-ui--with-review (session buffer replies)
    (let* ((view (current-buffer))
           (other (pichat-session-make :cwd default-directory))
           (process (pichat-test--make-unit-process other))
           other-chat other-view)
      (unwind-protect
          (progn
            (setq other-chat (pichat-chat-ensure other))
            (with-current-buffer other-chat (pichat-test-ui--ask-long other "long"))
            (pichat-chat-review-request other)
            (setq other-view (window-buffer (selected-window)))
            (should-not (eq view other-view))
            (with-current-buffer other-view
              (cl-letf (((symbol-function 'read-multiple-choice)
                         (lambda (_prompt choices &rest _) (nth 2 choices))))
                (pichat-chat-request-answer)))
            (should (= 1 (length replies)))
            (should (zerop (pichat-chat-pending-user-input-count other)))
            (should (= 1 (pichat-chat-pending-user-input-count session)))
            (should (with-current-buffer view (pichat-chat--review-target))))
        (when (buffer-live-p other-view) (kill-buffer other-view))
        (when (buffer-live-p other-chat) (kill-buffer other-chat))
        (when (process-live-p process) (delete-process process))
        (when-let* ((output (process-buffer process))) (kill-buffer output))))))

(provide 'pichat-test-extension-ui)
;;; pichat-test-extension-ui.el ends here
