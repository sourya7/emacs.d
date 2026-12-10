;;; pichat-artifacts-embark.el --- Optional typed artifact actions -*- lexical-binding: t; -*-
;;; Commentary:
;; Embark targets and actions for code blocks, links, tables and LaTeX in
;; chats.  `pichat-artifacts-embark-setup' adds them to Embark; loading this
;; file does not.  Actions take captured strings, never reread point.
;;; Code:
(require 'pichat-chat-artifacts)
(require 'pichat-artifact-runner)
(require 'pichat-response-view)
(require 'pichat-view)
(require 'pichat-buffer-name)
(require 'browse-url)

(defvar embark-keymap-alist)
(defvar embark-default-action-overrides)
(defvar embark-target-finders)
(declare-function markdown-get-lang-mode "markdown-mode" (lang))
(declare-function markdown-mode "markdown-mode" ())
(declare-function markdown-table-at-point-p "markdown-mode" ())
(declare-function markdown-table-align "markdown-mode" ())

(defvar pichat-artifacts-preview-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "q") #'quit-window)
    map)
  "Keymap for read-only PiChat artifact previews.")

(define-minor-mode pichat-artifacts-preview-mode
  "Give artifact previews PiChat's owned view lifecycle and quit binding.
A minor mode retains `markdown-mode' for aligned table previews."
  :lighter ""
  :keymap pichat-artifacts-preview-mode-map)

(defun pichat-artifacts-embark-target ()
  "Return a typed target for the settled PiChat artifact at point."
  (when (and (not (use-region-p)) (derived-mode-p 'pichat-chat-mode))
    (when-let* ((item (pichat-chat-artifacts-at-point))
                (artifact (car item)))
      (let ((target (copy-sequence (pichat-artifact-source artifact))))
        (put-text-property 0 (length target) 'pichat-artifact artifact target)
        ;; Embark expects (TYPE TARGET START . END), not a nested bounds pair.
        (cons (intern (format "pichat-%s%s" (pichat-artifact-type artifact)
                              (if (eq (pichat-artifact-type artifact) 'code) "-block" "")))
              (cons target (cons (nth 1 item) (nth 2 item))))))))

(defun pichat-artifacts-embark--descriptor (target)
  "Extract captured descriptor from TARGET."
  (or (get-text-property 0 'pichat-artifact target)
      (user-error "No captured PiChat artifact")))

(defun pichat-artifacts-embark-copy-body (target)
  "Copy the exact body of code TARGET."
  (kill-new (pichat-artifact-payload (pichat-artifacts-embark--descriptor target))))
(defun pichat-artifacts-embark-copy-source (target)
  "Copy exact Markdown TARGET."
  (kill-new (pichat-artifact-source (pichat-artifacts-embark--descriptor target))))
(defun pichat-artifacts-embark--code-mode (language)
  "Return a major mode for fence LANGUAGE, or `text-mode' if unknown.
Use `markdown-mode's customizable language mapping when available."
  (or (and (not (string-empty-p language))
           (require 'markdown-mode nil t)
           (markdown-get-lang-mode language))
      (pcase language
        ((or "python" "python3" "py") (and (fboundp 'python-mode) 'python-mode))
        ((or "javascript" "js" "node") (and (fboundp 'js-mode) 'js-mode))
        ((or "sh" "shell" "bash") (and (fboundp 'sh-mode) 'sh-mode))
        ((or "elisp" "emacs-lisp") 'emacs-lisp-mode))
      'text-mode))

(defun pichat-artifacts-embark-edit (target)
  "Open code TARGET in a separate buffer with its fence language's mode."
  (let* ((artifact (pichat-artifacts-embark--descriptor target))
         (language (downcase (or (pichat-artifact-metadata artifact) "")))
         (buffer (generate-new-buffer (pichat-buffer-name "Code Edit"))))
    (with-current-buffer buffer
      (insert (pichat-artifact-payload artifact))
      (funcall (pichat-artifacts-embark--code-mode language)))
    (pichat-view-pop-to-buffer buffer 'pichat-compose)))
(defun pichat-artifacts-embark--focus-result (result origin-window origin)
  "Focus RESULT if Embark restored ORIGIN in ORIGIN-WINDOW after Run.
Do not steal focus after the user has selected another window or changed the
origin window.  Direct runner calls already focus their result normally."
  (when (and (buffer-live-p result)
             (window-live-p origin-window)
             (eq (selected-window) origin-window)
             (eq (window-buffer origin-window) origin))
    (when-let* ((window (get-buffer-window result (window-frame origin-window))))
      (select-window window))))

(defun pichat-artifacts-embark-run (target)
  "Explicitly execute code TARGET outside Pi's tool permission boundary."
  (let* ((artifact (pichat-artifacts-embark--descriptor target))
         (identity (pichat-artifact-identity artifact))
         (origin (nth 0 identity))
         (session (nth 4 identity))
         (directory (nth 5 identity))
         (origin-window (selected-window)))
    (unless (eq (pichat-artifact-type artifact) 'code)
      (user-error "Only code artifacts can be run"))
    (let* ((spec (pichat-artifact-runner-select (pichat-artifact-metadata artifact)))
           (policy (plist-get (cdr spec) :context)))
      ;; Historical descriptors lacking destination provenance must never fall
      ;; back to the current chat.  Local-independent renderers need only text.
      (when (and (memq policy '(origin-host emacs))
                 (not (and session directory)))
        (user-error "Captured execution destination unavailable; select the artifact again"))
      (let ((result (pichat-artifact-runner-start
                     (pichat-artifact-payload artifact) spec directory session
                     (list origin (nth 1 identity)))))
        ;; Embark may reselect the target window after displaying the result.
        (run-at-time 0 nil #'pichat-artifacts-embark--focus-result
                     result origin-window origin)
        result))))
(defun pichat-artifacts-embark-copy-link (target)
  "Copy destination of link TARGET."
  (kill-new (pichat-artifact-payload (pichat-artifacts-embark--descriptor target))))
(defun pichat-artifacts-embark-inspect-link (target)
  "Inspect destination of link TARGET."
  (message "%s" (pichat-artifact-payload (pichat-artifacts-embark--descriptor target))))
(defun pichat-artifacts-embark--open-link (target browser)
  "Open link TARGET with BROWSER only when PiChat's scheme policy allows it."
  (let ((url (pichat-artifact-payload (pichat-artifacts-embark--descriptor target))))
    (unless (pichat-response-view-safe-url-p url)
      (user-error "PiChat will not open URL scheme: %s" url))
    (funcall browser url)))
(defun pichat-artifacts-embark-open-link (target)
  "Open link TARGET using the configured browser, subject to scheme policy."
  (pichat-artifacts-embark--open-link target #'browse-url))
(defun pichat-artifacts-embark-open-link-externally (target)
  "Open link TARGET in an external browser, subject to scheme policy."
  (pichat-artifacts-embark--open-link target #'browse-url-default-browser))
(defun pichat-artifacts-embark--prepare-table ()
  "Add outer pipes where needed so `markdown-table-align' sees the table.
Only the private preview buffer is changed; the captured source stays exact."
  (goto-char (point-min))
  (while (not (eobp))
    (unless (looking-at-p "[ \t]*|") (insert "|"))
    (end-of-line)
    (unless (save-excursion
              (skip-chars-backward " \t" (line-beginning-position))
              (eq (char-before) ?|))
      (insert "|"))
    (forward-line 1)))

(defun pichat-artifacts-embark-preview (target)
  "Open read-only TARGET preview, aligning tables with `markdown-mode'."
  (let* ((artifact (pichat-artifacts-embark--descriptor target))
         (table (eq (pichat-artifact-type artifact) 'table))
         (buffer (generate-new-buffer
                  (pichat-buffer-name "Preview" (pichat-artifact-type artifact)))))
    (with-current-buffer buffer
      (insert (pichat-artifact-source artifact))
      (if (and table (require 'markdown-mode nil t))
          (progn
            (markdown-mode)
            (condition-case error-data
                (progn
                  (pichat-artifacts-embark--prepare-table)
                  (goto-char (point-min))
                  (font-lock-ensure)
                  (unless (markdown-table-at-point-p)
                    (error "Markdown mode does not recognize this table"))
                  (markdown-table-align))
              (error
               (let ((inhibit-read-only t))
                 (erase-buffer)
                 (insert (pichat-artifact-source artifact)))
               (message "PiChat table alignment unavailable: %s"
                        (error-message-string error-data))))
            (setq buffer-read-only t))
        (special-mode))
      (pichat-artifacts-preview-mode 1)
      (goto-char (point-min))
      (set-buffer-modified-p nil))
    (pichat-view-display buffer 'pichat-preview t)))

(defvar-keymap pichat-code-block-map
  :doc "PiChat code block actions."
  "c" #'pichat-artifacts-embark-copy-body
  "f" #'pichat-artifacts-embark-copy-source
  "e" #'pichat-artifacts-embark-edit
  "r" #'pichat-artifacts-embark-run)
(defvar-keymap pichat-link-map
  :doc "PiChat link actions; no generic URL actions."
  "o" #'pichat-artifacts-embark-open-link
  "x" #'pichat-artifacts-embark-open-link-externally
  "c" #'pichat-artifacts-embark-copy-link
  "?" #'pichat-artifacts-embark-inspect-link)
(defvar-keymap pichat-table-map
  :doc "PiChat table actions."
  "c" #'pichat-artifacts-embark-copy-source
  "p" #'pichat-artifacts-embark-preview)
(defvar-keymap pichat-latex-map
  :doc "PiChat LaTeX actions (source-only preview; no TeX execution)."
  "c" #'pichat-artifacts-embark-copy-source
  "p" #'pichat-artifacts-embark-preview)

(defun pichat-artifacts-embark-setup ()
  "Offer PiChat artifact actions through Embark.
Add the artifact target finder, the action maps and the default action
to Embark.  Loading this file does not; call this once Embark is loaded.
Calling it again changes nothing."
  (require 'embark)
  (dolist (pair '((pichat-code-block . pichat-code-block-map)
                  (pichat-link . pichat-link-map)
                  (pichat-table . pichat-table-map)
                  (pichat-latex . pichat-latex-map)))
    (add-to-list 'embark-keymap-alist pair))
  (add-to-list 'embark-default-action-overrides
               '(pichat-code-block . pichat-artifacts-embark-copy-body))
  (add-hook 'embark-target-finders #'pichat-artifacts-embark-target))

(provide 'pichat-artifacts-embark)
;;; pichat-artifacts-embark.el ends here
