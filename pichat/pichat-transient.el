;;; pichat-transient.el --- Narrow-frame layout for PiChat menus -*- lexical-binding: t; -*-

;;; Commentary:

;; PiChat's prefix class stacks menu columns in narrow frames, including
;; phone terminals.  Moving through entries stops at the menu boundaries
;; and leaves the description in the menu instead of echoing it.

;;; Code:

(require 'transient)

(defcustom pichat-transient-single-column-width 80
  "Frame width, in columns, below which PiChat menus use one column.
Set to 0 to defer at every width to `transient-force-single-column'.
Other packages' menus are not affected."
  :type 'natnum
  :group 'pichat)

(defclass pichat-transient-prefix (transient-prefix)
  ((environment :initform #'pichat-transient--environment))
  "Prefix for PiChat menu layout and navigation.")

(defclass pichat-transient-draft-prefix (pichat-transient-prefix)
  ((draft :initarg :draft :initform nil :reader pichat-transient-prefix-draft))
  "Prefix with a detached draft separate from its target scope.")

(defun pichat-transient-draft (prefix)
  "Return the live draft for PREFIX, or nil outside that prefix."
  ;; When a suffix reopens its own prefix, render the replacement draft.
  (cl-loop for object in (list transient--prefix transient-current-prefix)
           when (and (cl-typep object 'pichat-transient-draft-prefix)
                     (eq (oref object command) prefix))
           return (pichat-transient-prefix-draft object)))

(defun pichat-transient--environment (setup)
  "Call SETUP with PiChat's menu navigation bindings."
  ;; Transient retains these maps as parents of the active prefix's maps.
  (let ((transient-popup-navigation-map
         (make-composed-keymap
          (define-keymap
            "<remap> <transient-forward-button>" #'pichat-transient--forward
            "<remap> <transient-backward-button>" #'pichat-transient--backward)
          transient-popup-navigation-map))
        (transient-predicate-map
         (make-composed-keymap
          (define-keymap
            "<pichat-transient--forward>" #'transient--do-move
            "<pichat-transient--backward>" #'transient--do-move)
          transient-predicate-map)))
    (funcall setup)))

(cl-defmethod transient--insert-group :around ((_group transient-columns)
                                                &optional _skip-empty)
  "Stack columns in a narrow frame when rendering a PiChat prefix."
  ;; Redisplay and in-place submenus can reuse the popup buffer.
  (let ((transient-force-single-column
         (or transient-force-single-column
             (and (cl-typep transient--prefix 'pichat-transient-prefix)
                  (< (frame-width) pichat-transient-single-column-width)))))
    (cl-call-next-method)))

(defun pichat-transient--move (n)
  "Move N entries in the menu without wrapping or echoing a summary."
  (with-selected-window transient--window
    (condition-case nil
        (forward-button n)
      (user-error (goto-char (if (< n 0) (point-min) (point-max)))))))

(defun pichat-transient--forward (n)
  "Move forward N entries, stopping at the end of the menu."
  (interactive "p")
  (pichat-transient--move n))

(defun pichat-transient--backward (n)
  "Move backward N entries, stopping at the start of the menu."
  (interactive "p")
  (pichat-transient--move (- n)))

(defun pichat-transient-check-target (current failure)
  "Return CURRENT, or signal a `user-error' with FAILURE if it is nil.
Pass the menu's ownership or identity check as CURRENT.  FAILURE names
what changed and how to reach a current target."
  (or current (user-error "%s" failure)))

(defun pichat-transient-fill (text)
  "Fill each line of TEXT to fit a menu line in the selected frame.
For headings that carry a sentence, such as a blocking reason.  The
wording is the same at every width; only where lines break differs.
A terminal keeps the last column for the continuation glyph, so lines
end one column before the frame edge."
  (mapconcat (lambda (line)
               (with-temp-buffer
                 (insert line)
                 (let ((fill-column (max 20 (1- (frame-width)))))
                   (fill-region (point-min) (point-max)))
                 (buffer-string)))
             (split-string text "\n")
             "\n"))

(defun pichat-transient-truncate-left (text width)
  "Return TEXT shortened to WIDTH columns by dropping its start.
For paths, whose end says the most."
  (let ((total (string-width text)))
    (if (<= total width) text
      (concat "…" (truncate-string-to-width text total (- total (1- width)))))))

(provide 'pichat-transient)
;;; pichat-transient.el ends here
