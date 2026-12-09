;;; pichat-view.el --- Read-only PiChat views -*- lexical-binding: t; -*-

;;; Commentary:

;; Common mode and display helpers for read-only PiChat buffers.  `quit-window'
;; leaves a view using Emacs' window history.  Explicit return and completion
;; commands name a destination because the window history need not show the
;; chat or view that owns the action.

;;; Code:

(defun pichat-view-evil-normal-p ()
  "Return non-nil if the current buffer uses Evil Normal state."
  (and (bound-and-true-p evil-local-mode)
       (boundp 'evil-state)
       (eq evil-state 'normal)))

(defun pichat-view-origin-buffer ()
  "Return the selected buffer outside the minibuffer."
  (let* ((selected (selected-window))
         (window (if (window-minibuffer-p selected)
                     (minibuffer-selected-window)
                   selected)))
    (when (window-live-p window)
      (window-buffer window))))

(defvar-local pichat-view-display-category nil
  "Category to use when PiChat redisplays this buffer.")

(defun pichat-view-pop-to-buffer (buffer &optional category)
  "Select a window for BUFFER using CATEGORY, or its recorded category.
Remember an explicit CATEGORY for later displays of BUFFER."
  (let ((category
         (with-current-buffer buffer
           (when category (setq pichat-view-display-category category))
           pichat-view-display-category)))
    (pop-to-buffer buffer (and category `(nil (category . ,category))))))

(defun pichat-view-display (buffer category &optional ephemeral)
  "Show BUFFER with CATEGORY and return BUFFER.
If EPHEMERAL is non-nil, let `quit-window' discard BUFFER on Emacs
versions that support `quit-window-kill-buffer'."
  (when (and ephemeral (boundp 'quit-window-kill-buffer))
    (with-current-buffer buffer
      (setq-local quit-window-kill-buffer t)))
  (pichat-view-pop-to-buffer buffer category)
  buffer)

(defun pichat-view-focus (buffer)
  "Select live BUFFER, preferring an existing window."
  (when (buffer-live-p buffer)
    (if-let* ((window (get-buffer-window buffer t)))
        (select-window window)
      (pichat-view-pop-to-buffer buffer))))

(defun pichat-view-close (buffer &optional kill)
  "Quit a window showing BUFFER, or discard BUFFER if KILL is non-nil.
Prefer the selected window if it shows BUFFER."
  (when (buffer-live-p buffer)
    (if-let* ((window (if (eq buffer (window-buffer))
                          (selected-window)
                        (get-buffer-window buffer t))))
        (quit-window kill window)
      (when kill (kill-buffer buffer)))))

(defun pichat-view-return (target &optional kill)
  "Close the current view and select TARGET if live.
If KILL is non-nil, discard the view rather than burying it."
  (pichat-view-close (current-buffer) kill)
  (pichat-view-focus target))

(defun pichat-view-complete (target source &rest related)
  "Close SOURCE and RELATED read-only views and select TARGET.
RELATED names any parent views the action explicitly leaves."
  (dolist (buffer (cons source related))
    (when (and (buffer-live-p buffer)
               (not (eq buffer target))
               (with-current-buffer buffer (derived-mode-p 'pichat-view-mode)))
      (pichat-view-close buffer)))
  (pichat-view-focus target))

(defvar pichat-view-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map special-mode-map)
    (define-key map (kbd "q") #'quit-window)
    map)
  "Base keymap for read-only PiChat views.")

(define-derived-mode pichat-view-mode special-mode "PiChat-View"
  "Base major mode for read-only PiChat views.

\\{pichat-view-mode-map}")

(provide 'pichat-view)
;;; pichat-view.el ends here
