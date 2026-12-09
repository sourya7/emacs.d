;;; pichat-test-view-lifecycle.el --- Auxiliary view window tests -*- lexical-binding: t; -*-

;;; Commentary:

;; Real multi-window coverage for the shared PiChat auxiliary-view lifecycle.

;;; Code:

(require 'pichat-test-support)

(defmacro pichat-test-view--with-windows (&rest body)
  "Run BODY with one window and restore all buffers and windows afterward."
  (declare (indent 0) (debug body))
  `(save-window-excursion
     (delete-other-windows)
     ,@body))

(defun pichat-test-view--pop-up-action ()
  "Return a display action that creates an auxiliary window."
  '((display-buffer-pop-up-window) (inhibit-same-window . t)))

(ert-deftest pichat-view-lifecycle-restores-replaced-buffer ()
  (pichat-test-view--with-windows
    (let ((origin (generate-new-buffer " *pichat-view-origin*"))
          (view (generate-new-buffer " *pichat-view-replaced*"))
          (display-buffer-overriding-action '((display-buffer-same-window))))
      (unwind-protect
          (progn
            (switch-to-buffer origin)
            (with-current-buffer view (pichat-view-mode))
            (pichat-view-display view 'pichat-details)
            (should (= 1 (count-windows)))
            (should (eq view (window-buffer)))
            (call-interactively (key-binding (kbd "q")))
            (should (= 1 (count-windows)))
            (should (eq origin (window-buffer (selected-window)))))
        (dolist (buffer (list origin view))
          (when (buffer-live-p buffer) (kill-buffer buffer)))))))

(ert-deftest pichat-view-lifecycle-removes-created-split-and-reuses-target ()
  (pichat-test-view--with-windows
    (let ((origin (generate-new-buffer " *pichat-view-origin*"))
          (view (generate-new-buffer " *pichat-view-split*"))
          (display-buffer-overriding-action
           (pichat-test-view--pop-up-action)))
      (unwind-protect
          (progn
            (switch-to-buffer origin)
            (pichat-view-display view 'pichat-details)
            (should (= 2 (count-windows)))
            (should (get-buffer-window origin))
            (pichat-view-return origin)
            (should (= 1 (count-windows)))
            (should (eq origin (window-buffer (selected-window)))))
        (dolist (buffer (list origin view))
          (when (buffer-live-p buffer) (kill-buffer buffer)))))))

(ert-deftest pichat-view-lifecycle-preserves-unrelated-later-window ()
  (pichat-test-view--with-windows
    (let ((origin (generate-new-buffer " *pichat-view-origin*"))
          (view (generate-new-buffer " *pichat-view-owned*"))
          (unrelated (generate-new-buffer " *pichat-view-unrelated*"))
          (display-buffer-overriding-action
           (pichat-test-view--pop-up-action)))
      (unwind-protect
          (progn
            (switch-to-buffer origin)
            (pichat-view-display view 'pichat-details)
            (let ((view-window (selected-window))
                  (origin-window (get-buffer-window origin)))
              (select-window origin-window)
              (set-window-buffer (split-window origin-window) unrelated)
              (should (= 3 (count-windows)))
              (select-window view-window)
              (pichat-view-return origin))
            (should (= 2 (count-windows)))
            (should (get-buffer-window unrelated))
            (should (eq origin (window-buffer (selected-window)))))
        (dolist (buffer (list origin view unrelated))
          (when (buffer-live-p buffer) (kill-buffer buffer)))))))

(ert-deftest pichat-view-lifecycle-completes-nested-chain ()
  (pichat-test-view--with-windows
    (let ((target (generate-new-buffer " *pichat-view-target*"))
          (history (generate-new-buffer " *pichat-view-history*"))
          (preview (generate-new-buffer " *pichat-view-preview*"))
          (display-buffer-overriding-action
           (pichat-test-view--pop-up-action)))
      (unwind-protect
          (progn
            (switch-to-buffer target)
            (dolist (buffer (list history preview))
              (with-current-buffer buffer (pichat-view-mode)))
            (pichat-view-display history 'pichat-details)
            (pichat-view-display preview 'pichat-preview)
            (should (= 2 (count-windows)))
            (pichat-view-complete target preview history)
            (should (= 1 (count-windows)))
            (should (eq target (window-buffer (selected-window)))))
        (dolist (buffer (list target history preview))
          (when (buffer-live-p buffer) (kill-buffer buffer)))))))

(ert-deftest pichat-view-lifecycle-does-not-reclaim-repurposed-window ()
  (pichat-test-view--with-windows
    (let ((target (generate-new-buffer " *pichat-view-target*"))
          (view (generate-new-buffer " *pichat-view-moved*"))
          (unrelated (generate-new-buffer " *pichat-view-repurposed*"))
          (display-buffer-overriding-action
           (pichat-test-view--pop-up-action)))
      (unwind-protect
          (progn
            (switch-to-buffer target)
            (with-current-buffer view (pichat-view-mode))
            (pichat-view-display view 'pichat-details)
            (set-window-buffer (selected-window) unrelated)
            (pichat-view-complete target view)
            (should (= 2 (count-windows)))
            (should (get-buffer-window unrelated))
            (should (eq target (window-buffer (selected-window)))))
        (dolist (buffer (list target view unrelated))
          (when (buffer-live-p buffer) (kill-buffer buffer)))))))

(ert-deftest pichat-view-return-redisplays-a-hidden-chat-by-category ()
  (pichat-test-view--with-windows
    (let ((chat (generate-new-buffer " *pichat-view-hidden-chat*"))
          (view (generate-new-buffer " *pichat-view-details*"))
          (origin (generate-new-buffer " *pichat-view-other-origin*")))
      (unwind-protect
          (progn
            (with-current-buffer chat (pichat-chat-mode))
            (switch-to-buffer origin)
            (pichat-view-display view 'pichat-details)
            (should-not (get-buffer-window chat t))
            (pichat-test-with-display-category 'pichat-chat
              (pichat-view-return chat))
            (should (eq chat (window-buffer))))
        (dolist (buffer (list chat view origin))
          (kill-buffer buffer))))))

(ert-deftest pichat-view-lifecycle-handles-dead-origin-and-kill-policy ()
  (pichat-test-view--with-windows
    (let ((origin (generate-new-buffer " *pichat-view-dead-origin*"))
          (view (generate-new-buffer " *pichat-view-killed*"))
          (display-buffer-overriding-action
           (pichat-test-view--pop-up-action)))
      (unwind-protect
          (progn
            (switch-to-buffer origin)
            (with-current-buffer view (pichat-view-mode))
            (pichat-view-display view 'pichat-details)
            (kill-buffer origin)
            (let ((current-prefix-arg '(4)))
              (call-interactively (key-binding (kbd "q"))))
            (should-not (buffer-live-p view))
            (should (= 1 (count-windows))))
        (dolist (buffer (list origin view))
          (when (buffer-live-p buffer) (kill-buffer buffer)))))))

(ert-deftest pichat-sessions-history-quit-does-not-redisplay-hidden-chat ()
  (pichat-test-view--with-windows
    (let* ((session (pichat-session-make))
           (chat (generate-new-buffer " *pichat-hidden-chat*"))
           (other (generate-new-buffer " *pichat-other-buffer*"))
           (history (generate-new-buffer " *pichat-history*"))
           (display-buffer-overriding-action '((display-buffer-same-window))))
      (unwind-protect
          (progn
            (setf (pichat-session-buffer session) chat)
            (with-current-buffer history
              (pichat-sessions-mode)
              (setq-local pichat-sessions-session session))
            (switch-to-buffer other)
            (pichat-view-display history 'pichat-details)
            (call-interactively (key-binding (kbd "q")))
            (should (eq other (window-buffer)))
            (should-not (get-buffer-window chat t))
            (pichat-view-display history 'pichat-details)
            (call-interactively (key-binding (kbd "t")))
            (should (eq chat (window-buffer))))
        (mapc #'kill-buffer (list chat other history))))))

(ert-deftest pichat-sessions-history-return-removes-owned-split ()
  (pichat-test-view--with-windows
    (let* ((session (pichat-session-make))
           (chat (generate-new-buffer " *pichat-view-chat*"))
           (history (generate-new-buffer " *pichat-view-history*"))
           (display-buffer-overriding-action
            (pichat-test-view--pop-up-action)))
      (unwind-protect
          (progn
            (setf (pichat-session-buffer session) chat)
            (with-current-buffer history
              (pichat-sessions-mode)
              (setq-local pichat-sessions-session session))
            (switch-to-buffer chat)
            (pichat-view-display history 'pichat-details)
            (should (= 2 (count-windows)))
            (pichat-sessions-return-to-chat)
            (should (= 1 (count-windows)))
            (should (eq chat (window-buffer (selected-window)))))
        (dolist (buffer (list chat history))
          (when (buffer-live-p buffer) (kill-buffer buffer)))))))

(ert-deftest pichat-compose-cancel-preserves-later-window-changes ()
  (pichat-test-view--with-windows
    (let ((chat (generate-new-buffer " *pichat-compose-chat*"))
          (unrelated (generate-new-buffer " *pichat-compose-unrelated*"))
          (display-buffer-overriding-action
           (pichat-test-view--pop-up-action))
          compose)
      (unwind-protect
          (progn
            (switch-to-buffer chat)
            (setq compose
                  (pichat-chat-navigation-open-compose
                   chat #'ignore "unsent draft" 0))
            (pichat-view-display compose 'pichat-compose)
            (set-window-buffer (split-window (get-buffer-window chat)) unrelated)
            (with-current-buffer compose
              (pichat-chat-compose-cancel))
            (should-not (buffer-live-p compose))
            (should (get-buffer-window unrelated))
            (should (eq chat (window-buffer (selected-window)))))
        (dolist (buffer (list chat unrelated compose))
          (when (buffer-live-p buffer) (kill-buffer buffer)))))))

(provide 'pichat-test-view-lifecycle)
;;; pichat-test-view-lifecycle.el ends here
