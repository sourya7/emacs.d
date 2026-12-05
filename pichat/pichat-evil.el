;;; pichat-evil.el --- Optional Evil bindings for PiChat -*- lexical-binding: t; -*-

;;; Commentary:

;; PiChat's ordinary mode maps remain usable without Evil.  Evil's Normal-state
;; map (and Evil Collection's read-only bindings) take precedence over those
;; maps, so Vim-style PiChat actions need explicit state-specific bindings.

;;; Code:

(require 'pichat-view)
(require 'pichat-chat)
(require 'pichat-sessions)
(require 'pichat-response-view)
(require 'pichat-chat-diagnostics)
(require 'pichat-session-manager)

(defvar pichat-job-definitions-mode-map)
(defvar pichat-job-definition-ui-mode-map)
(defvar pichat-job-definition-diagnostics-mode-map)
(defvar pichat-job-definition-inspector-mode-map)
(declare-function pichat-job-definition-inspector-quit "pichat-job-definition-ui" ())
(declare-function pichat-job-definition-ui--render-inspector "pichat-job-definition-ui" ())
(declare-function pichat-job-definition-diagnostics "pichat-job-definition-ui" ())
(declare-function pichat-job-definition-ui--render-diagnostics "pichat-job-definition-ui" ())
(declare-function pichat-job-definition-preview "pichat-job-definition-ui" (&optional record))
(declare-function pichat-job-definition-ui-refresh "pichat-job-definition-ui" ())
(defvar pichat-jobs-mode-map)
(defvar pichat-job-composer-review-mode-map)
(declare-function pichat-job-composer-inspection-return "pichat-jobs" ())
(defvar pichat-jobs-detail-mode-map)
(declare-function pichat-jobs-preview "pichat-jobs" ())
(declare-function pichat-jobs-refresh "pichat-jobs" ())
(declare-function pichat-jobs-details "pichat-jobs" ())
(declare-function pichat-jobs-toggle "pichat-jobs" ())
(declare-function pichat-jobs-run "pichat-jobs" ())
(declare-function pichat-jobs-edit "pichat-jobs" ())
(declare-function pichat-jobs-release-reservation "pichat-jobs" ())
(declare-function pichat-jobs-history "pichat-jobs" ())
(declare-function pichat-jobs-attention "pichat-jobs" ())
(declare-function pichat-jobs-mark "pichat-jobs" ())
(declare-function pichat-jobs-unmark "pichat-jobs" ())
(declare-function pichat-jobs-unmark-all "pichat-jobs" ())
(declare-function pichat-jobs-delete-marked "pichat-jobs" ())
(declare-function pichat-jobs-detail-refresh "pichat-jobs" ())
(declare-function pichat-jobs-actions "pichat-jobs" ())
(declare-function pichat-jobs-detail-tab "pichat-jobs" ())
(declare-function pichat-jobs-copy-response "pichat-jobs" ())
(defvar pichat-artifacts-preview-mode-map)
(defvar pichat-artifact-result-mode-map)
(declare-function pichat-artifact-result-share "pichat-artifact-result" ())
(declare-function pichat-artifact-result-copy-report "pichat-artifact-result" ())

(declare-function evil-set-initial-state "evil-core" (mode state))
(declare-function evil-define-key* "evil-core"
                  (state keymap key def &rest bindings))
(declare-function evil-normalize-keymaps "evil-core" ())

(declare-function evil-forward-word-begin "evil-commands" (count &optional bigword))
(declare-function evil-next-line "evil-commands" (&optional count))
(declare-function evil-get-command-properties "evil-common" (command))
(declare-function evil-set-command-properties "evil-common" (command &rest properties))

(defun pichat-evil-chat-next-line (&optional count)
  "Move COUNT logical lines down, treating a folded message as one line.
If the current logical line ends inside a collapsed submitted-message
suffix, `evil-next-line' cannot leave it: Emacs measures the next screen
line from hidden text and returns to the same place.  Continue from the
end of the hidden suffix instead, where the folded line visibly ends."
  (interactive "P")
  (setq count (if count (prefix-numeric-value count) 1))
  (if (< count 0)
      (evil-next-line count)
    ;; Fix the goal column before any jump, as one `next-line' run would.
    (let ((last-command last-command))
      (unless (memq last-command '(next-line previous-line))
        (setq temporary-goal-column (current-column)
              last-command 'next-line))
      (dotimes (_ count)
        (let ((suffix (pichat-chat-user-ui-collapsed-suffix-at
                       (line-end-position))))
          (when suffix (goto-char (overlay-end suffix))))
        (evil-next-line 1)))))

(defun pichat-evil-chat-copy-or-motion ()
  "Keep Normal/Visual word motion over a disclosure; otherwise copy its text."
  (interactive)
  (if (and (bound-and-true-p evil-local-mode)
           (memq (bound-and-true-p evil-state) '(normal visual)))
      (call-interactively #'evil-forward-word-begin)
    (pichat-chat-user-ui-copy)))

(defun pichat-evil--delete-draft-line (delete beg end type &rest args)
  "Keep linewise DELETE within the editable draft boundary.
BEG, END, TYPE and ARGS are the arguments to `evil-delete'."
  (let ((start (and (derived-mode-p 'pichat-chat-mode)
                    (markerp pichat-chat--input-start)
                    (marker-position pichat-chat--input-start))))
    (if (and start (eq type 'line)
             (>= beg (save-excursion (goto-char start)
                                    (line-beginning-position)))
             (>= end start))
        (let ((beg (max beg start)))
          ;; Keep the linewise register type, but never yank the prompt label.
          (apply #'evil-yank beg end type args)
          ;; Match Evil's final-line behavior only inside the editable draft.
          (when (and (= end (point-max)) (> beg start)
                     (eq (char-before beg) ?\n)
                     (not (eq (char-before end) ?\n)))
            (setq beg (1- beg)))
          (delete-region beg end))
      (apply delete beg end type args))))

;;;###autoload
(defun pichat-evil-setup ()
  "Use Vim navigation and PiChat-specific actions in PiChat buffers.
Keep Normal-state RET for movement in the chat transcript.  Insert-state RET
still sends the prompt; C-c C-c sends in either state.  All non-Evil bindings
remain in their original mode maps."
  (interactive)
  (unless (require 'evil nil t)
    (user-error "PiChat Evil bindings require Evil"))
  (unless (advice-member-p #'pichat-evil--delete-draft-line 'evil-delete)
    (advice-add 'evil-delete :around #'pichat-evil--delete-draft-line))
  (evil-set-initial-state 'pichat-chat-mode 'normal)
  (evil-set-initial-state 'pichat-chat-compose-mode 'normal)
  (evil-set-initial-state 'pichat-view-mode 'normal)
  (evil-set-initial-state 'pichat-artifact-result-mode 'normal)
  (evil-set-initial-state 'pichat-artifact-elisp-result-mode 'normal)
  (evil-set-initial-state 'pichat-artifact-runner-result-mode 'normal)
  (evil-set-initial-state 'pichat-session-manager-mode 'normal)
  (evil-set-initial-state 'pichat-job-definitions-mode 'normal)
  ;; The shared view close must beat Evil Collection's generic quit-window:
  ;; PiChat also owns the origin, nested displays, and snapshot kill policy.
  (evil-define-key* 'normal pichat-view-mode-map
    (kbd "q") #'pichat-view-quit)
  (define-key pichat-chat-user-ui-map (kbd "w") #'pichat-evil-chat-copy-or-motion)
  ;; Same motion type and repeat behaviour, so `dj', `yj' and Visual `j' work.
  (apply #'evil-set-command-properties 'pichat-evil-chat-next-line
         (evil-get-command-properties 'evil-next-line))
  (define-key pichat-chat-user-ui-map [remap evil-next-line]
              #'pichat-evil-chat-next-line)
  (evil-define-key* 'normal pichat-chat-mode-map
    (kbd "g y") #'pichat-chat-user-ui-copy
    (kbd "]]") #'pichat-chat-next-user-turn
    (kbd "[[") #'pichat-chat-previous-user-turn
    (kbd "]a") #'pichat-chat-next-activity
    (kbd "[a") #'pichat-chat-previous-activity
    (kbd "]t") #'pichat-chat-next-tool
    (kbd "[t") #'pichat-chat-previous-tool)
  (evil-define-key* 'normal pichat-sessions-mode-map
    (kbd "C-u") #'universal-argument
    (kbd "f") #'pichat-sessions-fork-at-point
    (kbd "q") #'pichat-sessions-return-to-chat
    (kbd "RET") #'pichat-sessions-activate-at-point
    (kbd "j") #'pichat-sessions-next-entry
    (kbd "k") #'pichat-sessions-previous-entry
    (kbd "z a") #'pichat-sessions-toggle-fold-at-point
    (kbd "z v") #'pichat-sessions-preview-branch-at-point
    (kbd "g r") #'pichat-sessions-list-refresh)
  (evil-define-key* 'normal pichat-session-manager-mode-map
    (kbd "g a") #'pichat-session-manager-actions
    (kbd "q") #'pichat-session-manager-quit
    (kbd "RET") #'pichat-session-manager-open-chat
    (kbd "z v") #'pichat-session-manager-toggle-preview
    (kbd "g r") #'pichat-session-manager-refresh
    (kbd "g c") #'pichat-session-manager-new
    (kbd "g C") #'pichat-session-manager-new-in-scope
    (kbd "g L") #'pichat-session-manager-launch
    (kbd "g b") #'pichat-session-manager-browse-saved
    (kbd "g k") #'pichat-session-manager-stop
    (kbd "g d") #'pichat-session-manager-forget
    (kbd "g m") #'pichat-session-manager-make-default
    (kbd "g D") #'pichat-session-manager-diagnostics
    (kbd "r") #'pichat-session-manager-name)
  (evil-define-key* 'normal pichat-session-manager-preview-mode-map
    (kbd "z e") #'pichat-session-manager-preview-toggle-expand
    (kbd "q") #'pichat-session-manager-preview-quit
    (kbd "g r") #'pichat-session-manager-preview-refresh)
  (evil-define-key* 'normal pichat-transcript-view-mode-map
    (kbd "z a") #'pichat-transcript-view-toggle)
  ;; Callers enable the component after their major mode has selected Normal.
  (add-hook 'pichat-transcript-view-mode-hook #'evil-normalize-keymaps)
  (evil-define-key* 'normal pichat-diagnostics-mode-map
    (kbd "g r") #'pichat-diagnostics-refresh
    (kbd "TAB") #'pichat-diagnostics-toggle-section
    (kbd "<tab>") #'pichat-diagnostics-toggle-section
    (kbd "RET") #'pichat-diagnostics-toggle-section
    (kbd "z a") #'pichat-diagnostics-toggle-section
    ;; Clear the old raw action on reload; block Evil's substitute action.
    (kbd "r") nil
    (kbd "s") #'undefined)
  ;; Reports may already be open when this optional layer is enabled.  Evil
  ;; caches their active maps, so newly added auxiliary maps need a refresh.
  (dolist (buffer (buffer-list))
    (with-current-buffer buffer
      (when (and (derived-mode-p 'pichat-diagnostics-mode)
                 (bound-and-true-p evil-local-mode))
        (evil-normalize-keymaps))))
  (evil-define-key* 'normal pichat-response-view-mode-map
    (kbd "g r") #'pichat-response-view-refresh
    (kbd "]r") #'pichat-response-view-next
    (kbd "[r") #'pichat-response-view-previous)
  (with-eval-after-load 'pichat-jobs
    (evil-set-initial-state 'pichat-jobs-mode 'normal)
    (evil-define-key* 'normal pichat-jobs-mode-map
      (kbd "RET") #'pichat-jobs-details
      (kbd "TAB") #'pichat-jobs-toggle
      (kbd "<tab>") #'pichat-jobs-toggle
      (kbd "z v") #'pichat-jobs-preview
      (kbd "g r") #'pichat-jobs-refresh
      (kbd "g c") #'pichat-job-new
      (kbd "g i") #'pichat-job-definitions
      (kbd "g x") #'pichat-jobs-run
      (kbd "g e") #'pichat-jobs-edit
      (kbd "g R") #'pichat-jobs-release-reservation
      (kbd "g h") #'pichat-jobs-history
      (kbd "g a") #'pichat-jobs-actions
      (kbd "g f") #'pichat-jobs-attention
      (kbd "d") #'pichat-jobs-mark
      (kbd "u") #'pichat-jobs-unmark
      (kbd "U") #'pichat-jobs-unmark-all
      (kbd "x") #'pichat-jobs-delete-marked
      (kbd "q") #'quit-window)
    (evil-define-key* 'normal pichat-job-composer-review-mode-map
      (kbd "q") #'pichat-job-composer-inspection-return)
    (evil-define-key* 'normal pichat-jobs-detail-mode-map
      (kbd "RET") #'push-button
      (kbd "TAB") #'pichat-jobs-detail-tab
      (kbd "<tab>") #'pichat-jobs-detail-tab
      (kbd "<backtab>") #'backward-button
      (kbd "S-TAB") #'backward-button
      (kbd "S-<tab>") #'backward-button
      (kbd "g r") #'pichat-jobs-detail-refresh
      (kbd "g a") #'pichat-jobs-actions
      (kbd "g y") #'pichat-jobs-copy-response))
  (with-eval-after-load 'pichat-job-definition-ui
    (evil-define-key* 'normal pichat-job-definitions-mode-map
      (kbd "RET") #'pichat-job-definition-preview
      (kbd "q") #'pichat-view-quit
      (kbd "g D") #'pichat-job-definition-diagnostics
      (kbd "g r") #'pichat-job-definition-ui-refresh)
    (evil-define-key* 'normal pichat-job-definition-diagnostics-mode-map
      (kbd "g r") #'pichat-job-definition-ui--render-diagnostics)
    (evil-define-key* 'normal pichat-job-definition-inspector-mode-map
      (kbd "TAB") #'pichat-jobs-detail-tab
      (kbd "<tab>") #'pichat-jobs-detail-tab
      (kbd "q") #'pichat-job-definition-inspector-quit
      (kbd "g r") #'pichat-job-definition-ui--render-inspector)
    (evil-define-key* 'normal pichat-job-definition-ui-mode-map
      (kbd "RET") #'push-button
      (kbd "TAB") #'forward-button
      (kbd "<tab>") #'forward-button
      (kbd "<backtab>") #'backward-button
      (kbd "g r") #'pichat-job-definition-ui-refresh))
  (with-eval-after-load 'pichat-artifact-result
    (evil-define-key* 'normal pichat-artifact-result-mode-map
      (kbd "s") #'pichat-artifact-result-share
      (kbd "g y") #'pichat-artifact-result-copy-report
      (kbd "q") #'pichat-view-quit))
  (with-eval-after-load 'pichat-artifacts-embark
    (evil-define-key* 'normal pichat-artifacts-preview-mode-map
      (kbd "q") #'pichat-view-quit)
    ;; Evil caches active minor-mode maps; refresh when a preview is enabled
    ;; after `markdown-mode' or `special-mode' has already selected Normal.
    (add-hook 'pichat-artifacts-preview-mode-hook #'evil-normalize-keymaps)))

(provide 'pichat-evil)
;;; pichat-evil.el ends here
