;;; pichat-view.el --- Read-only PiChat views -*- lexical-binding: t; -*-

;;; Commentary:

;; Common mode and display helpers for read-only PiChat buffers.  `quit-window'
;; leaves a view using Emacs' window history.  Explicit return and completion
;; commands name a destination because the window history need not show the
;; chat or view that owns the action.

;; A result that arrives after the command that asked for it has returned
;; (a Pi reply, a finished process) is shown only while the user is still
;; where they asked: `pichat-view-request-current-p'.  Otherwise the result
;; waits in its buffer and the echo area names it, and a question waits
;; until the user returns (`pichat-view-when-current').

;;; Code:

(require 'cl-lib)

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

(defvar pichat-view-request nil
  "Buffer the user asked from, for a result being delivered later, or nil.
Code that continues a request asynchronously binds this around the
continuation, so that `pichat-view-capture-request' returns the place of
the original command instead of wherever the user is now.")

(defun pichat-view-capture-request ()
  "Return the place the current request comes from.
This is `pichat-view-request' when non-nil, else the selected buffer
outside the minibuffer.  Pass the value to `pichat-view-request-current-p'
or `pichat-view-when-current' when the result arrives."
  (or pichat-view-request (pichat-view-origin-buffer)))

(defun pichat-view-request-current-p (request)
  "Return non-nil if the user is still at REQUEST.
REQUEST is a value of `pichat-view-capture-request'.  The user is still
there when the selected window shows REQUEST's buffer and no minibuffer
is active.  A nil REQUEST, from a Lisp caller with no selected buffer,
counts as current."
  (or (null request)
      (and (not (active-minibuffer-window))
           (eq request (window-buffer (selected-window))))))

(defun pichat-view-announce (buffer what)
  "Say in the echo area that WHAT is ready in BUFFER, without showing it."
  (message "%s is ready in buffer %s" what (buffer-name buffer)))

(defvar pichat-view--pending nil
  "Continuations waiting for the user to return, as (REQUEST . FUNCTION).")

(defvar pichat-view--resume-timer nil
  "Idle timer that runs continuations whose request became current.")

(defun pichat-view--resume ()
  "Run the oldest waiting continuation whose request is current again.
Drop continuations whose request buffer was killed.  Run only one, so
a second question cannot open while the first is being answered; the
others wait for the next command."
  (setq pichat-view--resume-timer nil)
  (setq pichat-view--pending
        (cl-remove-if-not (lambda (entry) (buffer-live-p (car entry)))
                          pichat-view--pending))
  (let ((entry (cl-find-if (lambda (entry)
                             (pichat-view-request-current-p (car entry)))
                           pichat-view--pending)))
    (when entry
      (setq pichat-view--pending (delq entry pichat-view--pending)))
    (unless pichat-view--pending
      (remove-hook 'post-command-hook #'pichat-view--check-pending))
    (when entry
      (let ((pichat-view-request nil))
        (funcall (cdr entry))))))

(defun pichat-view--check-pending ()
  "After a command, resume waiting continuations once Emacs is idle."
  (when (and pichat-view--pending
             (not pichat-view--resume-timer)
             (cl-some (lambda (entry)
                        (or (not (buffer-live-p (car entry)))
                            (pichat-view-request-current-p (car entry))))
                      pichat-view--pending))
    ;; An idle timer runs outside process output and other pending work,
    ;; so a resumed prompt cannot start inside unrelated connection code.
    (setq pichat-view--resume-timer
          (run-with-idle-timer 0 nil #'pichat-view--resume))))

(defun pichat-view--wait (request function)
  "Keep FUNCTION until the user returns to REQUEST."
  (setq pichat-view--pending
        (append pichat-view--pending (list (cons request function))))
  (add-hook 'post-command-hook #'pichat-view--check-pending))

(defun pichat-view-when-current (request function what)
  "Call FUNCTION now if the user is still at REQUEST, else when they return.
REQUEST is a value of `pichat-view-capture-request'.  Use this for a
continuation that prompts or changes windows, such as a picker that
opens once its candidates have arrived.  If the user has moved, say in
the echo area that WHAT is ready and call FUNCTION after the first command
that leaves REQUEST's buffer selected with no active minibuffer.  Drop
FUNCTION if that buffer is killed first.  FUNCTION is called with no
arguments and with `pichat-view-request' bound to nil, so it starts from
the user's place at that time."
  (if (pichat-view-request-current-p request)
      (let ((pichat-view-request nil))
        (funcall function))
    (pichat-view--wait request function)
    (message "%s is ready; it continues when you return to buffer %s"
             what (buffer-name request))))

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
