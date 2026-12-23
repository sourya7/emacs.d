;;; pichat-chat-actions.el --- Thin chat discovery menu -*- lexical-binding: t; -*-

;;; Commentary:

;; Discover infrequent commands without another action registry or policy layer.
;; Point-sensitive tool/artifact actions and emergency keys stay in the chat.

;;; Code:

(require 'pichat-chat)
(require 'pichat-transient)

(declare-function pichat-jobs-executor "pichat-jobs" (&optional start))
(declare-function pichat-jobs-chat-chain "pichat-jobs" ())

(defun pichat-chat-actions-target (&optional buffer)
  "Return an Actions target for chat BUFFER, defaulting to the current chat.
The target expires when the chat, Pi session or process changes."
  (with-current-buffer (or buffer (current-buffer))
    (unless (and (derived-mode-p 'pichat-chat-mode) pichat-chat-session)
      (user-error "Open a PiChat chat first"))
    (let ((session pichat-chat-session))
      (list :target (pichat-chat-draft-capture)
            :id (pichat-session-id session)
            :file (pichat-session-session-file session)
            :process (pichat-session-process session)
            :generation (pichat-session-process-generation session)))))

(defun pichat-chat-actions--buffer (scope)
  "Return SCOPE's owning chat, or reject stale menu work."
  (let* ((target (plist-get scope :target))
         (session (and target (pichat-chat-draft-target-session target))))
    (pichat-transient-check-target
     (and (pichat-chat-draft-current-p target)
          (eq (pichat-session-buffer session)
              (pichat-chat-draft-target-buffer target))
          (equal (plist-get scope :id) (pichat-session-id session))
          (equal (plist-get scope :file) (pichat-session-session-file session))
          (eq (plist-get scope :process) (pichat-session-process session))
          (equal (plist-get scope :generation)
                 (pichat-session-process-generation session)))
     "Chat or runtime changed. Reopen Actions")
    (pichat-chat-draft-target-buffer target)))

(defun pichat-chat-actions--invoke (scope command)
  "Invoke existing COMMAND in SCOPE's validated chat, not the selected chat.
COMMAND retains responsibility for its own prompts, capabilities and async work."
  (let ((buffer (pichat-chat-actions--buffer scope)))
    ;; Establish the actual view origin too: compose/diagnostics capture the
    ;; selected window, not just `current-buffer'.  Keep any resulting view.
    (pichat-view-pop-to-buffer buffer 'pichat-chat)
    (call-interactively command)))

(defun pichat-chat-actions--read-target ()
  "Return the chat Actions target or the current chat's target."
  (or (transient-scope 'pichat-chat-actions) (pichat-chat-actions-target)))

(defun pichat-chat-actions-compose (target)
  "Compose a draft for TARGET, from `pichat-chat-actions-target'."
  (interactive (list (pichat-chat-actions--read-target)))
  (pichat-chat-actions--invoke target #'pichat-chat-open-compose-buffer))

(defun pichat-chat-actions-recover (target)
  "Recover a submission in TARGET, from `pichat-chat-actions-target'."
  (interactive (list (pichat-chat-actions--read-target)))
  (pichat-chat-actions--invoke target #'pichat-chat-recover-submission))

(defun pichat-chat-actions-review-request (target)
  "Review a request waiting in TARGET, from `pichat-chat-actions-target'."
  (interactive (list (pichat-chat-actions--read-target)))
  (pichat-chat-actions--invoke target #'pichat-chat-review-request))

(defun pichat-chat-actions--request-p ()
  "Return non-nil if the chat targeted by Actions has a waiting request."
  (> (pichat-chat-pending-user-input-count
      (pichat-chat-draft-target-session (plist-get (transient-scope) :target)))
     0))

(defun pichat-chat-actions-run-command (target)
  "Pick and send a Pi command in TARGET, from `pichat-chat-actions-target'."
  (interactive (list (pichat-chat-actions--read-target)))
  (pichat-chat-actions--invoke target #'pichat-command-run))

(defun pichat-chat-actions-imenu (target)
  "Pick a settled turn in TARGET, from `pichat-chat-actions-target'."
  (interactive (list (pichat-chat-actions--read-target)))
  (pichat-chat-actions--invoke target #'imenu))

(defun pichat-chat-actions-history (target)
  "Show Session History for TARGET, from `pichat-chat-actions-target'."
  (interactive (list (pichat-chat-actions--read-target)))
  (pichat-chat-actions--invoke target #'pichat-sessions-list))

(defun pichat-chat-actions-switch (target)
  "Switch saved session in TARGET, from `pichat-chat-actions-target'."
  (interactive (list (pichat-chat-actions--read-target)))
  (pichat-chat-actions--invoke target #'pichat-sessions-switch-files))

(defun pichat-chat-actions-jobs-p ()
  "Return non-nil if Jobs has started in this Emacs, so chats may have run chains."
  (and (featurep 'pichat-jobs) (pichat-jobs-executor)))

(defun pichat-chat-actions-job-chain (target)
  "Open a run chain that TARGET started, from `pichat-chat-actions-target'."
  (interactive (list (pichat-chat-actions--read-target)))
  (pichat-chat-actions--invoke target #'pichat-jobs-chat-chain))

(defun pichat-chat-actions-repaint (target)
  "Fetch entries and repaint TARGET, from `pichat-chat-actions-target'."
  (interactive (list (pichat-chat-actions--read-target)))
  (pichat-chat-actions--invoke target #'pichat-chat-repaint))

(defun pichat-chat-actions-export (target)
  "Export the transcript of TARGET, from `pichat-chat-actions-target'."
  (interactive (list (pichat-chat-actions--read-target)))
  (pichat-chat-actions--invoke target #'pichat-chat-export-transcript-to-markdown))

(defun pichat-chat-actions-diagnostics (target)
  "Show cached diagnostics for TARGET, from `pichat-chat-actions-target'."
  (interactive (list (pichat-chat-actions--read-target)))
  (pichat-chat-actions--invoke target #'pichat-show-diagnostics))

(defun pichat-chat-actions-details (target)
  "Show header and mode-line details of TARGET.
TARGET comes from `pichat-chat-actions-target'."
  (interactive (list (pichat-chat-actions--read-target)))
  (pichat-chat-actions--invoke target #'pichat-chat-show-details))

(defun pichat-chat-actions--heading ()
  "Name the chat targeted by Actions."
  (let ((buffer (pichat-chat-draft-target-buffer
                 (plist-get (transient-scope) :target))))
    (truncate-string-to-width (or (buffer-name buffer) "Chat closed")
                              (max 1 (1- (frame-width))) nil nil "…")))

;;;###autoload (autoload 'pichat-chat-actions "pichat-chat-actions" nil t)
(transient-define-prefix pichat-chat-actions (&optional target)
  "Discover commands for TARGET, defaulting to the current chat."
  :class pichat-transient-prefix
  [:description pichat-chat-actions--heading
   ["Draft"
    ("v" "Review pending request" pichat-chat-actions-review-request
     :if pichat-chat-actions--request-p)
    ("c" "Compose draft" pichat-chat-actions-compose)
    ("y" "Recover submission" pichat-chat-actions-recover)
    ("x" "Send Pi command…" pichat-chat-actions-run-command)]
   ["Navigate"
    ("i" "Settled turns…" pichat-chat-actions-imenu)
    ("h" "Session History" pichat-chat-actions-history)
    ("b" "Switch saved session…" pichat-chat-actions-switch)
    ("j" "Job run chain" pichat-chat-actions-job-chain
     :if pichat-chat-actions-jobs-p)]
   ["Transcript"
    ("r" "Fetch and repaint" pichat-chat-actions-repaint)
    ("e" "Export Markdown" pichat-chat-actions-export)
    ("s" "Status details" pichat-chat-actions-details)
    ("D" "Diagnostics (cached)" pichat-chat-actions-diagnostics)]]
  (interactive)
  (transient-setup 'pichat-chat-actions nil nil
                   :scope (or target (pichat-chat-actions-target))))

(provide 'pichat-chat-actions)
;;; pichat-chat-actions.el ends here
