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

(defvar-local pichat-marked-list-mark-function nil
  "Function that marks rows whose marks the derived mode computes, or nil.
It is called with the row ID and non-nil to mark the row or nil to unmark
it, and then updates `pichat-marked-list-selection' and the display.  When
nil, marking only changes `pichat-marked-list-selection'.")

(defun pichat-marked-list--put-tag ()
  "Show the current row's selection tag."
  (tabulated-list-put-tag
   (if (member (tabulated-list-get-id) pichat-marked-list-selection) "*" " ")))

(defun pichat-marked-list-print ()
  "Print the entries and restore point and the selection tags.
Every window showing the list keeps its row, also when another window
or the minibuffer is selected while the entries change."
  (let ((rows (mapcar (lambda (window)
                        (save-excursion
                          (goto-char (window-point window))
                          (list window (tabulated-list-get-id) (current-column))))
                      (get-buffer-window-list (current-buffer) nil t))))
    (tabulated-list-print t)
    ;; Reprinting collapses the point of windows that are not selected.
    (pcase-dolist (`(,window ,id ,column) rows)
      (when (and id (not (eq window (selected-window))))
        (save-excursion
          (goto-char (point-min))
          (while (and (not (eobp)) (not (equal id (tabulated-list-get-id))))
            (forward-line 1))
          (unless (eobp)
            (move-to-column column)
            (set-window-point window (point)))))))
  (save-excursion
    (goto-char (point-min))
    (while (not (eobp))
      (when (tabulated-list-get-id)
        (pichat-marked-list--put-tag))
      (forward-line 1))))

(defun pichat-marked-list--set (operation)
  "Set the mark at point according to OPERATION."
  (let* ((id (tabulated-list-get-id))
         (marked (member id pichat-marked-list-selection))
         (mark (pcase operation ('mark t) ('unmark nil) (_ (not marked)))))
    (unless (and id (funcall pichat-marked-list-markable-p id))
      (user-error "Move to a selectable row first"))
    (cond
     (pichat-marked-list-mark-function
      (funcall pichat-marked-list-mark-function id mark))
     (mark
      (unless marked (push id pichat-marked-list-selection))
      (pichat-marked-list--put-tag))
     (t
      (setq pichat-marked-list-selection (remove id pichat-marked-list-selection))
      (pichat-marked-list--put-tag)))))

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
