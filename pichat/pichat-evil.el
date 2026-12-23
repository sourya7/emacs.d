;;; pichat-evil.el --- Optional Evil bindings for PiChat -*- lexical-binding: t; -*-

;;; Commentary:

;; PiChat's ordinary mode maps remain usable without Evil.  Evil's Normal-state
;; map (and Evil Collection's read-only bindings) take precedence over those
;; maps, so Vim-style PiChat actions need explicit state-specific bindings.

;;; Code:

(require 'evil)
(require 'pichat-view)
(require 'pichat-chat)
(require 'pichat-sessions)
(require 'pichat-response-view)
(require 'pichat-chat-diagnostics)
(require 'pichat-session-manager)

(declare-function pichat-job-new "pichat-jobs" ())
(declare-function pichat-job-definitions "pichat-job-definition-ui" (&optional project-root))
(defvar pichat-job-definitions-mode-map)
(defvar pichat-job-definition-ui-mode-map)
(defvar pichat-job-definition-inspector-mode-map)
(declare-function pichat-job-definition-inspector-return "pichat-job-definition-ui" ())
(declare-function pichat-job-definition-diagnostics "pichat-job-definition-ui" ())
(declare-function pichat-job-definition-preview "pichat-job-definition-ui" (&optional record))
(defvar pichat-jobs-mode-map)
(defvar pichat-job-composer-review-mode-map)
(declare-function pichat-job-composer-inspection-return "pichat-jobs" ())
(defvar pichat-jobs-detail-mode-map)
(defvar pichat-jobs-chain-mode-map)
(declare-function pichat-jobs-chain "pichat-jobs" ())
(declare-function pichat-jobs-chain-runs "pichat-jobs" ())
(declare-function pichat-jobs-preview "pichat-jobs" ())
(declare-function pichat-jobs-details "pichat-jobs" ())
(declare-function pichat-jobs-toggle "pichat-jobs" ())
(declare-function pichat-jobs-toggle-back "pichat-jobs" ())
(declare-function pichat-jobs-goto-blocker "pichat-jobs" ())
(declare-function pichat-jobs-run "pichat-jobs" ())
(declare-function pichat-jobs-edit "pichat-jobs" ())
(declare-function pichat-jobs-release-reservation "pichat-jobs" ())
(declare-function pichat-jobs-history "pichat-jobs" ())
(declare-function pichat-jobs-attention "pichat-jobs" ())
(declare-function pichat-jobs-mark "pichat-jobs" (id))
(declare-function pichat-jobs-unmark "pichat-jobs" (id))
(declare-function pichat-jobs-unmark-all "pichat-jobs" (&optional target))
(declare-function pichat-jobs-flag "pichat-jobs" ())
(declare-function pichat-jobs-delete-flagged "pichat-jobs" (&optional target))
(declare-function pichat-jobs-copy-answers "pichat-jobs" (ids))
(declare-function pichat-jobs-open-run "pichat-jobs" (id))
(declare-function pichat-jobs-cancel "pichat-jobs" (id))
(declare-function pichat-jobs-actions "pichat-jobs" ())
(declare-function pichat-jobs-detail-tab "pichat-jobs" ())
(declare-function pichat-jobs-copy-response "pichat-jobs" ())
(defvar pichat-artifacts-preview-mode-map)
(defvar pichat-artifact-result-mode-map)
(declare-function pichat-artifact-result-share "pichat-artifact-result" ())
(declare-function pichat-artifact-result-copy-report "pichat-artifact-result" ())
(defvar pichat-artifact-runner-result-mode-map)
(declare-function pichat-artifact-mermaid-download-image "pichat-artifact-mermaid" ())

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

(defun pichat-evil--draft-line-start (beg end type)
  "Return the draft boundary if the linewise range BEG to END is editable.
TYPE is the Evil range type.  The range may include the prompt label."
  (when-let* (((eq type 'line))
              (start (pichat-chat-draft-start))
              ((>= end start))
              ((>= beg (save-excursion (goto-char start)
                                       (line-beginning-position)))))
    start))

(evil-define-operator pichat-evil-chat-delete (beg end type register yank-handler)
  "Delete text from BEG to END with TYPE, leaving the draft prompt intact.
Save the deleted text in REGISTER or the kill ring with YANK-HANDLER.
Linewise deletion on the first draft line saves only editable text."
  (interactive "<R><x><y>")
  (let ((start (pichat-evil--draft-line-start beg end type)))
    (if start
        (let ((beg (max beg start)))
          ;; Keep the linewise register type, but never yank the prompt label.
          (evil-yank beg end type register yank-handler)
          ;; Match Evil's final-line behavior only inside the editable draft.
          (when (and (= end (point-max)) (> beg start)
                     (eq (char-before beg) ?\n)
                     (not (eq (char-before end) ?\n)))
            (setq beg (1- beg)))
          (delete-region beg end))
      ;; Preserve Evil's native whole-line promotion for character motions.
      (let ((evil-this-operator (if (eq evil-this-operator 'pichat-evil-chat-delete)
                                    'evil-delete
                                  evil-this-operator)))
        (evil-delete beg end type register yank-handler)))))

(evil-define-operator pichat-evil-chat-delete-line (beg end type register)
  "Delete the selected lines between BEG and END without the draft prompt.
TYPE is the Evil range type.  Save deleted text in REGISTER or the kill ring."
  :motion evil-end-of-line-or-visual-line
  (interactive "<R><x>")
  (pcase-let ((`(,first ,last ,kind)
               (evil-expand-line-for-line-based-operators beg end type)))
    (if (pichat-evil--draft-line-start first last kind)
        (pichat-evil-chat-delete first last kind register)
      (evil-delete-line first last kind register))))

(evil-define-operator pichat-evil-chat-change (beg end type register yank-handler)
  "Change text from BEG to END with TYPE, leaving the draft prompt intact.
Save the changed text in REGISTER or the kill ring with YANK-HANDLER."
  (interactive
   (let ((evil-change-commands (cons this-command evil-change-commands)))
     (evil-operator-range t))
   "<x><y>")
  (let ((start (pichat-evil--draft-line-start beg end type)))
    (if (and start (<= beg start))
        ;; The prompt keeps the first physical line alive.  Insert on that
        ;; line rather than asking `evil-change' to open a separate line.
        (let ((keep-next-line (< end (point-max))))
          (evil-exit-visual-state)
          (evil-change start end 'exclusive register yank-handler
                       (lambda (first last _type reg handler)
                         (pichat-evil-chat-delete first last 'line reg handler)
                         (goto-char first)
                         (when keep-next-line (save-excursion (insert "\n"))))))
      (evil-change beg end type register yank-handler))))

(evil-define-operator pichat-evil-chat-change-whole-line (beg end register)
  "Change lines from BEG to END without changing the draft prompt.
Save the changed text in REGISTER or the kill ring."
  :motion evil-line-or-visual-line
  :type line
  (interactive "<r><x>")
  (pichat-evil-chat-change beg end 'line register))

(evil-define-operator pichat-evil-chat-change-line (beg end type register yank-handler)
  "Change the selected lines from BEG to END without changing the prompt.
TYPE is the Evil range type.  Save the changed text in REGISTER or the
kill ring with YANK-HANDLER."
  :motion evil-end-of-line-or-visual-line
  (interactive "<R><x><y>")
  (pcase-let ((`(,first ,last ,kind)
               (evil-expand-line-for-line-based-operators beg end type)))
    (if (pichat-evil--draft-line-start first last kind)
        (pichat-evil-chat-change first last kind register yank-handler)
      (evil-change-line beg end type register yank-handler))))

(evil-define-operator pichat-evil-chat-ex-delete (beg end type register count yank-handler)
  "Delete the Ex range from BEG to END without deleting the draft prompt.
TYPE is the Evil range type.  With COUNT, delete that many lines starting
at the last addressed line.  Save the deleted text in REGISTER or the
kill ring with YANK-HANDLER."
  (interactive "<R><xc/><y>")
  ;; Ex's shared delete/yank dispatcher applies COUNT before deleting.
  (when count
    (save-excursion
      (goto-char end)
      (setq beg (line-beginning-position 0)
            end (line-beginning-position count)
            type 'line)))
  (pichat-evil-chat-delete beg end type register yank-handler))

;;;###autoload
(defun pichat-evil-setup ()
  "Use Vim navigation and PiChat actions in PiChat buffers.
Start chats in Normal state for transcript navigation.  Switch to Insert
state to edit the draft, and use \\<pichat-chat-mode-map>\\[pichat-chat-send-input] to send it."
  (interactive)
  (evil-define-key* '(normal visual) pichat-chat-mode-map
    [remap evil-delete] #'pichat-evil-chat-delete
    [remap evil-change] #'pichat-evil-chat-change
    [remap evil-change-whole-line] #'pichat-evil-chat-change-whole-line
    [remap evil-ex-delete] #'pichat-evil-chat-ex-delete)
  (evil-define-key* 'visual pichat-chat-mode-map
    [remap evil-delete-line] #'pichat-evil-chat-delete-line
    [remap evil-change-line] #'pichat-evil-chat-change-line)
  (evil-set-initial-state 'pichat-chat-mode 'normal)
  (evil-set-initial-state 'pichat-chat-compose-mode 'normal)
  (evil-set-initial-state 'pichat-view-mode 'normal)
  (evil-set-initial-state 'pichat-artifact-result-mode 'normal)
  (evil-set-initial-state 'pichat-artifact-elisp-result-mode 'normal)
  (evil-set-initial-state 'pichat-artifact-runner-result-mode 'normal)
  (evil-set-initial-state 'pichat-session-manager-mode 'normal)
  (evil-set-initial-state 'pichat-job-definitions-mode 'normal)
  ;; Marks use m/u/t, which are editing commands in Normal state.
  (evil-set-initial-state 'pichat-marked-list-mode 'emacs)
  (evil-set-initial-state 'pichat-launch-extensions-mode 'emacs)
  (evil-set-initial-state 'pichat-tool-picker-mode 'emacs)
  (evil-define-key* 'normal pichat-view-mode-map
    (kbd "q") #'quit-window)
  (define-key pichat-chat-user-ui-map (kbd "w") #'pichat-evil-chat-copy-or-motion)
  ;; Same motion type and repeat behaviour, so `dj', `yj' and Visual `j' work.
  (apply #'evil-set-command-properties 'pichat-evil-chat-next-line
         (evil-command-properties 'evil-next-line))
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
    (kbd "q") #'quit-window
    (kbd "t") #'pichat-sessions-return-to-chat
    (kbd "RET") #'pichat-sessions-activate-at-point
    (kbd "j") #'pichat-sessions-next-entry
    (kbd "k") #'pichat-sessions-previous-entry
    (kbd "z a") #'pichat-sessions-toggle-fold-at-point
    (kbd "z v") #'pichat-sessions-preview-branch-at-point
    (kbd "g r") #'revert-buffer)
  (evil-define-key* 'normal pichat-session-manager-mode-map
    (kbd "g a") #'pichat-session-manager-actions
    (kbd "q") #'quit-window
    (kbd "RET") #'pichat-session-manager-open-chat
    (kbd "z v") #'pichat-session-manager-toggle-preview
    (kbd "g r") #'revert-buffer
    (kbd "g c") #'pichat-session-manager-new
    (kbd "g C") #'pichat-session-manager-new-in-scope
    (kbd "g L") #'pichat-session-manager-launch
    (kbd "g b") #'pichat-session-manager-browse-saved
    (kbd "g k") #'pichat-session-manager-stop
    (kbd "g d") #'pichat-session-manager-forget
    (kbd "g m") #'pichat-session-manager-make-default
    (kbd "g D") #'pichat-session-manager-diagnostics
    (kbd "g i") #'pichat-session-manager-show-details
    (kbd "g v") #'pichat-session-manager-review-request
    (kbd "r") #'pichat-session-manager-name)
  (evil-define-key* 'normal pichat-chat-request-mode-map
    (kbd "a") #'pichat-chat-request-answer
    (kbd "g k") #'pichat-chat-request-cancel
    (kbd "g r") #'revert-buffer)
  (evil-define-key* 'normal pichat-session-manager-preview-mode-map
    (kbd "z e") #'pichat-session-manager-preview-toggle-expand
    (kbd "q") #'quit-window
    (kbd "g r") #'revert-buffer)
  (evil-define-key* 'normal pichat-transcript-view-mode-map
    (kbd "z a") #'pichat-transcript-view-toggle)
  ;; Callers enable the component after their major mode has selected Normal.
  (add-hook 'pichat-transcript-view-mode-hook #'evil-normalize-keymaps)
  (evil-define-key* 'normal pichat-diagnostics-mode-map
    (kbd "g r") #'revert-buffer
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
    (kbd "g r") #'revert-buffer
    (kbd "]r") #'pichat-response-view-next
    (kbd "[r") #'pichat-response-view-previous
    (kbd "TAB") #'forward-button
    (kbd "<tab>") #'forward-button
    (kbd "<backtab>") #'backward-button
    (kbd "S-TAB") #'backward-button
    (kbd "S-<tab>") #'backward-button)
  (with-eval-after-load 'pichat-jobs
    (evil-set-initial-state 'pichat-jobs-mode 'normal)
    (evil-define-key* 'normal pichat-jobs-mode-map
      (kbd "RET") #'pichat-jobs-details
      (kbd "TAB") #'pichat-jobs-toggle
      (kbd "<tab>") #'pichat-jobs-toggle
      (kbd "<backtab>") #'pichat-jobs-toggle-back
      (kbd "S-TAB") #'pichat-jobs-toggle-back
      (kbd "S-<tab>") #'pichat-jobs-toggle-back
      (kbd "g b") #'pichat-jobs-goto-blocker
      (kbd "g l") #'pichat-jobs-chain
      (kbd "z v") #'pichat-jobs-preview
      (kbd "g r") #'revert-buffer
      (kbd "g c") #'pichat-job-new
      (kbd "g i") #'pichat-job-definitions
      (kbd "g x") #'pichat-jobs-run
      (kbd "g e") #'pichat-jobs-edit
      (kbd "g R") #'pichat-jobs-release-reservation
      (kbd "g h") #'pichat-jobs-history
      (kbd "g a") #'pichat-jobs-actions
      (kbd "g f") #'pichat-jobs-attention
      (kbd "m") #'pichat-jobs-mark
      (kbd "d") #'pichat-jobs-flag
      (kbd "u") #'pichat-jobs-unmark
      (kbd "U") #'pichat-jobs-unmark-all
      (kbd "x") #'pichat-jobs-delete-flagged
      (kbd "g y") #'pichat-jobs-copy-answers
      (kbd "g j") #'pichat-jobs-open-run
      (kbd "g k") #'pichat-jobs-cancel
      (kbd "q") #'quit-window)
    (evil-define-key* 'normal pichat-job-composer-review-mode-map
      (kbd "q") #'quit-window
      (kbd "t") #'pichat-job-composer-inspection-return)
    (evil-define-key* 'normal pichat-jobs-detail-mode-map
      (kbd "RET") #'push-button
      (kbd "TAB") #'pichat-jobs-detail-tab
      (kbd "<tab>") #'pichat-jobs-detail-tab
      (kbd "<backtab>") #'backward-button
      (kbd "S-TAB") #'backward-button
      (kbd "S-<tab>") #'backward-button
      (kbd "g r") #'revert-buffer
      (kbd "g a") #'pichat-jobs-actions
      (kbd "g l") #'pichat-jobs-chain
      (kbd "g y") #'pichat-jobs-copy-response
      (kbd "g m") #'pichat-jobs-mark
      (kbd "g u") #'pichat-jobs-unmark
      (kbd "g j") #'pichat-jobs-open-run
      (kbd "g k") #'pichat-jobs-cancel)
    (evil-define-key* 'normal pichat-jobs-chain-mode-map
      (kbd "RET") #'push-button
      (kbd "TAB") #'forward-button
      (kbd "<tab>") #'forward-button
      (kbd "<backtab>") #'backward-button
      (kbd "S-TAB") #'backward-button
      (kbd "S-<tab>") #'backward-button
      (kbd "g r") #'revert-buffer
      (kbd "g h") #'pichat-jobs-chain-runs
      (kbd "g m") #'pichat-jobs-mark
      (kbd "g u") #'pichat-jobs-unmark
      (kbd "g j") #'pichat-jobs-open-run))
  (with-eval-after-load 'pichat-job-definition-ui
    (evil-define-key* 'normal pichat-job-definitions-mode-map
      (kbd "RET") #'pichat-job-definition-preview
      (kbd "q") #'quit-window
      (kbd "g D") #'pichat-job-definition-diagnostics
      (kbd "g r") #'revert-buffer)
    (evil-define-key* 'normal pichat-job-definition-inspector-mode-map
      (kbd "TAB") #'pichat-jobs-detail-tab
      (kbd "<tab>") #'pichat-jobs-detail-tab
      (kbd "q") #'quit-window
      (kbd "t") #'pichat-job-definition-inspector-return)
    (evil-define-key* 'normal pichat-job-definition-ui-mode-map
      (kbd "RET") #'push-button
      (kbd "TAB") #'forward-button
      (kbd "<tab>") #'forward-button
      (kbd "<backtab>") #'backward-button
      (kbd "g r") #'revert-buffer))
  (with-eval-after-load 'pichat-artifact-result
    (evil-define-key* 'normal pichat-artifact-result-mode-map
      (kbd "s") #'pichat-artifact-result-share
      (kbd "g y") #'pichat-artifact-result-copy-report
      (kbd "q") #'quit-window))
  (with-eval-after-load 'pichat-artifact-runner
    (evil-define-key* 'normal pichat-artifact-runner-result-mode-map
      (kbd "P") #'pichat-artifact-mermaid-download-image))
  (with-eval-after-load 'pichat-artifacts-embark
    (evil-define-key* 'normal pichat-artifacts-preview-mode-map
      (kbd "q") #'quit-window)
    ;; Evil caches active minor-mode maps; refresh when a preview is enabled
    ;; after `markdown-mode' or `special-mode' has already selected Normal.
    (add-hook 'pichat-artifacts-preview-mode-hook #'evil-normalize-keymaps)))

(provide 'pichat-evil)
;;; pichat-evil.el ends here
