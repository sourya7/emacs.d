;;; pichat-test-request-live-ui.el --- Opt-in terminal request checks -*- lexical-binding: t; -*-

;; Load only in a private non-batch Emacs; not part of the ordinary runner.
(require 'pichat-test-support)
(require 'pichat-session-manager-actions)

;; Fixture bindings unwind before the runner's `kill-emacs'.
(setq transient-save-history nil)

(defun pichat-test-request-live-ui--keys (keys)
  "Type KEYS in the selected window through the command loop."
  (switch-to-buffer (window-buffer (selected-window)))
  (when (and (bound-and-true-p evil-mode) (not evil-local-mode))
    (evil-local-mode 1))
  (execute-kbd-macro (kbd keys)))

(defun pichat-test-request-live-ui--panel (buffer)
  "Wait for the waiting-request panel in chat BUFFER."
  (pichat-test-wait-until
   (lambda () (string-match-p "Fixture approval: harmless"
                              (pichat-test-buffer-text buffer)))
   5 "waiting-request panel"))

(ert-deftest pichat-integration-request-live-ui-review-and-answer ()
  (should-not noninteractive)
  (pichat-test-with-integration-session
      (session :no-session t
               :extensions (list pichat-test-waiting-guard-extension)
               :script '(:turns [(:toolCall (:id "g1" :name "pichat_guarded"
                                              :arguments (:unused nil)))
                                 (:toolCall (:id "g2" :name "pichat_guarded"
                                              :arguments (:unused nil)))
                                 (:text "done")]))
    (let* ((pichat-chat-stop-session-on-kill nil)
           (evil (bound-and-true-p evil-mode))
           (chat (pichat-chat-open session))
           (other (get-buffer-create "*request-live-other*")))
      (unwind-protect
          (progn
            (delete-other-windows)
            (with-current-buffer chat (pichat-chat--set-input-text "keep draft"))
            (pichat-test-rpc-call session "prompt" (list :message "use the tool"))
            (pichat-test-request-live-ui--panel chat)
            (redisplay t)
            ;; The panel takes no focus and leaves the minibuffer free.
            (should (eq chat (window-buffer (selected-window))))
            (should-not (active-minibuffer-window))
            (should (equal "keep draft" (with-current-buffer chat
                                          (pichat-chat--input-text))))
            ;; Panel row, scrolling, searching, C-g in the choice, then q.
            (with-current-buffer chat
              (goto-char (point-min))
              (search-forward "Fixture approval")
              (set-window-point (selected-window) (point))
              (when evil (evil-local-mode 1) (evil-normal-state)))
            (pichat-test-request-live-ui--keys "RET")
            (let ((view (window-buffer (selected-window))))
              (should (eq 'pichat-chat-request-mode
                          (buffer-local-value 'major-mode view)))
              (redisplay t)
              (should-not (pos-visible-in-window-p (point-max)))
              (pichat-test-request-live-ui--keys "C-s l i n e SPC 6 0 RET")
              (should (string-suffix-p "line 60" (buffer-substring
                                                  (pos-bol) (pos-eol))))
              ;; The macro's command loop consumes the quit.
              (ignore-errors (pichat-test-request-live-ui--keys "a C-g"))
              (should-not (active-minibuffer-window))
              (should (= 1 (pichat-chat-pending-user-input-count session)))
              (should (buffer-live-p view))
              (pichat-test-request-live-ui--keys "q")
              (should (eq chat (window-buffer (selected-window))))
              (should (= 1 (pichat-chat-pending-user-input-count session))))
            ;; Another buffer stays undisturbed; the Actions menu reopens it.
            (switch-to-buffer other)
            (accept-process-output nil 0.2)
            (should (eq other (window-buffer (selected-window))))
            (switch-to-buffer chat)
            (pichat-test-request-live-ui--keys "C-c C-a v")
            (pichat-test-request-live-ui--keys "a 3")
            (pichat-test-wait-for-buffer-contains chat "guard:Deny")
            (should (eq chat (window-buffer (selected-window))))
            ;; The next request, reviewed from the runtime manager.
            (pichat-test-wait-until
             (lambda () (= 1 (pichat-chat-pending-user-input-count session)))
             5 "second request")
            (pichat-session-manager)
            (goto-char (point-min))
            (goto-char (text-property-any (point-min) (point-max) 'tabulated-list-id
                                          (pichat-session-runtime-id session)))
            (let ((manager (current-buffer)))
              (should (string-match-p "!" (buffer-string)))
              (when evil (evil-normal-state))
              (pichat-test-request-live-ui--keys (if evil "g v" "v"))
              (should (derived-mode-p 'pichat-chat-request-mode))
              (pichat-test-request-live-ui--keys "a 4")
              (should (eq manager (window-buffer (selected-window)))))
            (pichat-test-wait-for-buffer-contains chat "guard:Decline and stop")
            (pichat-test-wait-for-raw-event session "agent_settled" 5)
            ;; A short question still uses the minibuffer.
            (switch-to-buffer chat)
            (let ((setup (lambda ()
                           (setq unread-command-events
                                 (append unread-command-events
                                         (listify-key-sequence (kbd "y e s RET")))))))
              (add-hook 'minibuffer-setup-hook setup)
              (unwind-protect
                  (progn
                    (pichat-rpc-send session "prompt"
                                     (list :message "/pichat-guard-short") #'ignore)
                    (pichat-test-wait-for-buffer-contains chat "short:yes"))
                (remove-hook 'minibuffer-setup-hook setup)))
            (should (equal "keep draft" (with-current-buffer chat
                                          (pichat-chat--input-text)))))
        (when (buffer-live-p chat) (kill-buffer chat))
        (kill-buffer other)))))

(provide 'pichat-test-request-live-ui)
;;; pichat-test-request-live-ui.el ends here
