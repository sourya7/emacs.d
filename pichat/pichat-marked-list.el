;;; pichat-marked-list.el --- Marked choices in tabulated lists -*- lexical-binding: t; -*-

;;; Commentary:

;; Shared selection keys and tags for PiChat pickers.  The derived mode
;; supplies the rows, decides which can be marked, and owns apply/cancel.

;;; Code:

(require 'tabulated-list)

(defvar-local pichat-marked-list-selection nil
  "IDs currently selected in this picker.")

(defvar-local pichat-marked-list-markable-p #'identity
  "Predicate called with the row ID to decide if it can be marked.")

(defun pichat-marked-list--put-tag ()
  "Show the current row's selection tag."
  (tabulated-list-put-tag
   (if (member (tabulated-list-get-id) pichat-marked-list-selection) "*" " ")))

(defun pichat-marked-list-print ()
  "Print the entries and restore point and the selection tags."
  (tabulated-list-print t)
  (save-excursion
    (goto-char (point-min))
    (while (not (eobp))
      (when (tabulated-list-get-id)
        (pichat-marked-list--put-tag))
      (forward-line 1))))

(defun pichat-marked-list--set (operation)
  "Set the mark at point according to OPERATION."
  (let ((id (tabulated-list-get-id)))
    (unless (and id (funcall pichat-marked-list-markable-p id))
      (user-error "Move to a selectable row first"))
    (if (or (eq operation 'mark)
            (and (eq operation 'toggle)
                 (not (member id pichat-marked-list-selection))))
        (unless (member id pichat-marked-list-selection)
          (push id pichat-marked-list-selection))
      (setq pichat-marked-list-selection (remove id pichat-marked-list-selection)))
    (pichat-marked-list--put-tag)))

(defun pichat-marked-list-mark ()
  "Select the row at point."
  (interactive)
  (pichat-marked-list--set 'mark))

(defun pichat-marked-list-unmark ()
  "Deselect the row at point."
  (interactive)
  (pichat-marked-list--set 'unmark))

(defun pichat-marked-list-toggle ()
  "Toggle selection of the row at point."
  (interactive)
  (pichat-marked-list--set 'toggle))

(defvar pichat-marked-list-mode-map
  (define-keymap
    "m" #'pichat-marked-list-mark
    "u" #'pichat-marked-list-unmark
    "t" #'pichat-marked-list-toggle
    "q" #'quit-window)
  "Keymap shared by marked pickers.")

(define-derived-mode pichat-marked-list-mode tabulated-list-mode "PiChat Choices"
  "Select entries in a PiChat list.

\{pichat-marked-list-mode-map}"
  (setq tabulated-list-padding 2))

(provide 'pichat-marked-list)
;;; pichat-marked-list.el ends here
