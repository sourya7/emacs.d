;;; pichat-response-view.el --- Rendered assistant response views -*- lexical-binding: t; -*-

;;; Commentary:

;; Read-only, snapshot-oriented rendering for canonical assistant prose.  The
;; chat orchestration layer supplies source validation and origin resolution as
;; callbacks; this module does not require or mutate `pichat-chat'.

;;; Code:

(require 'cl-lib)
(require 'dom)
(require 'browse-url)
(require 'button)
(require 'face-remap)
(require 'shr)
(require 'subr-x)
(require 'url-parse)
(require 'pichat-chat-navigation)
(require 'pichat-view)
(require 'pichat-buffer-name)

(declare-function markdown "markdown-mode" (&optional output-buffer-name))
(declare-function markdown-mode "markdown-mode" ())

(defgroup pichat-response-view nil
  "Rendered assistant response views."
  :group 'pichat)

(defface pichat-response-view-heading-face
  '((t :inherit font-lock-function-name-face :weight bold))
  "Face used for rendered Markdown headings."
  :group 'pichat-response-view)

(defface pichat-response-view-code-face
  '((t :inherit (font-lock-string-face fixed-pitch)))
  "Face used for rendered inline and fenced code."
  :group 'pichat-response-view)

(defface pichat-response-view-blockquote-face
  '((t :inherit font-lock-doc-face :slant italic))
  "Face used for rendered block quotes."
  :group 'pichat-response-view)

(defface pichat-response-view-link-face
  '((t :inherit link))
  "Face used for rendered Markdown links."
  :group 'pichat-response-view)

(defface pichat-response-view-table-face
  '((t :inherit (font-lock-variable-name-face fixed-pitch)))
  "Face used for rendered Markdown tables."
  :group 'pichat-response-view)

(defface pichat-response-view-empty-face
  '((t :inherit shadow :slant italic))
  "Face used when a selected assistant response contains no prose."
  :group 'pichat-response-view)

(defface pichat-response-view-unsafe-link-face
  '((t :inherit shadow :underline t))
  "Face used for links whose URL scheme PiChat will not open."
  :group 'pichat-response-view)

(defface pichat-response-view-fallback-face
  '((t :inherit warning :weight bold))
  "Face used for the exact-Markdown fallback notice."
  :group 'pichat-response-view)

(defcustom pichat-response-view-safe-link-schemes '("https" "http" "mailto")
  "URL schemes that rendered response views may open explicitly."
  :type '(repeat string)
  :group 'pichat-response-view)

(defcustom pichat-response-view-convert-function
  #'pichat-response-view--markdown-to-html
  "Function converting one exact Markdown string to an HTML string."
  :type 'function
  :group 'pichat-response-view)

(defvar-local pichat-response-view-response nil
  "Canonical response identity owned by this snapshot view.")

(defvar-local pichat-response-view-source-markdown nil
  "Exact canonical Markdown owned by this snapshot view.")

(defvar-local pichat-response-view-origin-buffer nil
  "Chat buffer from which this response view was opened.")

(defvar-local pichat-response-view-refresh-function nil
  "Origin-buffer callback returning a refreshed canonical response.")

(defvar-local pichat-response-view-return-function nil
  "Origin-buffer callback returning the response's current position.")

(defvar-local pichat-response-view-adjacent-function nil
  "Origin-buffer callback selecting an adjacent canonical response.")

(defconst pichat-response-view--safe-html-tags
  '(html body main article section header footer nav aside figure div p br hr
    h1 h2 h3 h4 h5 h6 ul ol li dl dt dd blockquote pre code kbd samp var
    strong b em i del s strike mark q cite abbr table thead tbody tfoot tr th
    td caption a span sup sub details summary)
  "Inert structural HTML elements retained before SHR rendering.")

(defconst pichat-response-view--discarded-html-tags
  '(head script style iframe frame frameset object embed svg math
    video audio source track link meta base form input button textarea
    select option canvas template)
  "Active or resource-bearing HTML elements discarded with their contents.")

(defun pichat-response-view--markdown-to-html (markdown)
  "Convert MARKDOWN to an HTML fragment using `markdown-mode'."
  (unless (require 'markdown-mode nil t)
    (user-error "Install markdown-mode to view the rendered response"))
  (let ((output (generate-new-buffer " *PiChat Markdown HTML*")))
    (unwind-protect
        (with-temp-buffer
          (insert markdown)
          (markdown-mode)
          (markdown (buffer-name output))
          (with-current-buffer output
            (buffer-substring-no-properties (point-min) (point-max))))
      (when (buffer-live-p output) (kill-buffer output)))))

(defun pichat-response-view-safe-url-p (url)
  "Return non-nil when URL has an explicitly allowed scheme."
  (and (stringp url)
       (string-match-p "\\`[[:alpha:]][[:alnum:]+.-]*:" url)
       (let* ((parsed (ignore-errors (url-generic-parse-url url)))
              (scheme (and parsed (url-type parsed))))
         (and scheme
              (member (downcase scheme)
                      pichat-response-view-safe-link-schemes)))))

(defun pichat-response-view--safe-table-attribute (name value)
  "Return a safe table attribute pair for NAME and VALUE, or nil."
  (when (and (stringp value)
             (pcase name
               ((or 'colspan 'rowspan)
                (string-match-p "\\`[1-9][0-9]*\\'" value))
               ('align (member (downcase value) '("left" "center" "right")))
               (_ nil)))
    (cons name value)))

(defun pichat-response-view--safe-attributes (tag attributes)
  "Return the inert subset of ATTRIBUTES permitted for TAG."
  (pcase tag
    ('a (delq nil
              (list (when-let* ((href (alist-get 'href attributes)))
                      (and (stringp href) (cons 'href href)))
                    (when-let* ((title (alist-get 'title attributes)))
                      (and (stringp title) (cons 'title title))))))
    ((or 'th 'td)
     (delq nil
           (mapcar (lambda (name)
                     (pichat-response-view--safe-table-attribute
                      name (alist-get name attributes)))
                   '(align colspan rowspan))))
    (_ nil)))

(defun pichat-response-view--sanitize-dom (node)
  "Return an inert, resource-free copy of parsed HTML NODE."
  (cond
   ((stringp node) node)
   ((not (consp node)) nil)
   (t
    (let ((tag (dom-tag node)))
      (cond
       ((eq tag 'img)
        (let ((alt (dom-attr node 'alt)))
          `(span nil ,(if (and (stringp alt) (not (string-empty-p alt)))
                          (format "[Image omitted: %s]" alt)
                        "[Image omitted]"))))
       ((memq tag pichat-response-view--discarded-html-tags) nil)
       ((memq tag pichat-response-view--safe-html-tags)
        (cons tag
              (cons (pichat-response-view--safe-attributes
                     tag (dom-attributes node))
                    (delq nil
                          (mapcar #'pichat-response-view--sanitize-dom
                                  (dom-children node))))))
       ;; Unknown converter extensions are omitted rather than entrusted to
       ;; SHR's evolving element handlers.
       (t nil))))))

(defun pichat-response-view--render-faced-tag (renderer dom face)
  "Render DOM with SHR RENDERER and append FACE to the inserted text."
  (let ((start (point)))
    (funcall renderer dom)
    (when (< start (point))
      (add-face-text-property start (point) face t))))

(defun pichat-response-view--render-blockquote (dom)
  "Render blockquote DOM with a PiChat-specific face."
  (pichat-response-view--render-faced-tag
   #'shr-tag-blockquote dom 'pichat-response-view-blockquote-face))

(defun pichat-response-view--render-pre (dom)
  "Render preformatted DOM with a PiChat-specific face."
  (pichat-response-view--render-faced-tag
   #'shr-tag-pre dom 'pichat-response-view-code-face))

(defun pichat-response-view--render-table (dom)
  "Render table DOM with a PiChat-specific face."
  (pichat-response-view--render-faced-tag
   #'shr-tag-table dom 'pichat-response-view-table-face))

(declare-function evil-forward-word-begin "evil-commands" (count &optional bigword))
(declare-function evil-search-backward "evil-commands" ())

(defun pichat-response-view-link-word-or-copy ()
  "Keep Vim word motion on a link, or copy its URL in Emacs state."
  (interactive)
  (if (pichat-view-evil-normal-p)
      (call-interactively #'evil-forward-word-begin)
    (pichat-response-view-copy-link-at-point)))

(defun pichat-response-view-link-search-or-describe ()
  "Keep Vim backward search on a link, or describe it in Emacs state."
  (interactive)
  (if (pichat-view-evil-normal-p)
      (call-interactively #'evil-search-backward)
    (pichat-response-view-describe-link-at-point)))

(defvar pichat-response-view-link-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map button-map)
    (define-key map (kbd "<tab>") #'forward-button)
    (define-key map (kbd "S-TAB") #'backward-button)
    (define-key map (kbd "S-<tab>") #'backward-button)
    (define-key map (kbd "RET") #'pichat-response-view-open-link-at-point)
    (define-key map (kbd "w") #'pichat-response-view-link-word-or-copy)
    (define-key map (kbd "?") #'pichat-response-view-link-search-or-describe)
    map)
  "Keymap attached to rendered response links.")

(defun pichat-response-view--render-link (dom)
  "Render link DOM while retaining only explicitly safe open behavior."
  (let ((start (point))
        (url (dom-attr dom 'href)))
    (if (pichat-response-view-safe-url-p url)
        (shr-tag-a dom)
      (shr-generic dom))
    (when (and (stringp url) (< start (point)))
      (add-text-properties
       start (point)
       `(pichat-response-view-url ,url
         help-echo ,(if (pichat-response-view-safe-url-p url)
                        "RET: open · w/?: Vim motions (Evil) or copy/describe (Emacs)"
                      "Opening disabled · w/?: Vim motions (Evil) or copy/describe (Emacs)")
         mouse-face highlight))
      ;; Use real buttons so generic navigation and Evil's RET binding retain
      ;; the same explicit, scheme-checked action as the link's native map.
      (make-text-button
       start (point) 'keymap pichat-response-view-link-map
       'action (lambda (button)
                 (goto-char (button-start button))
                 (pichat-response-view-open-link-at-point)))
      (unless (pichat-response-view-safe-url-p url)
        (remove-text-properties start (point) '(shr-url nil follow-link nil))
        (add-face-text-property
         start (point) 'pichat-response-view-unsafe-link-face t)))))

(defun pichat-response-view--html-dom (html)
  "Parse HTML into a DOM suitable for SHR."
  (unless (fboundp 'libxml-parse-html-region)
    (user-error "This Emacs lacks libxml HTML parsing support"))
  (with-temp-buffer
    (insert html)
    (pichat-response-view--sanitize-dom
     (libxml-parse-html-region (point-min) (point-max)))))

(defun pichat-response-view--fallback-string (markdown error-data)
  "Return exact MARKDOWN with a clear notice for rendering ERROR-DATA."
  (concat
   (propertize
    (format "Rendered preview unavailable (%s). Showing exact Markdown.\n\n"
            (truncate-string-to-width
             (error-message-string error-data) 160 nil nil t))
    'face 'pichat-response-view-fallback-face)
   markdown))

(defun pichat-response-view--rendered-string (markdown width)
  "Return secure propertized SHR output for MARKDOWN rendered at WIDTH.
Conversion and rendering failures return a clearly labelled exact-Markdown
fallback instead of losing the canonical response text."
  (if (string-empty-p markdown)
      (propertize "No assistant prose in this response.\n"
                  'face 'pichat-response-view-empty-face)
    (condition-case error-data
        (let* ((html (funcall pichat-response-view-convert-function markdown))
               (dom (pichat-response-view--html-dom html)))
          (unless dom (error "Markdown conversion produced no safe HTML"))
          (with-temp-buffer
            (let ((shr-width (and (integerp width) (max 20 width)))
                  (shr-max-width nil)
                  (shr-inhibit-images t)
                  (shr-use-fonts (display-graphic-p))
                  ;; Do not expose untrusted assistant DOM to unrelated SHR
                  ;; extension renderers installed in the user's environment.
                  (shr-external-rendering-functions
                   '((a . pichat-response-view--render-link)
                     (blockquote . pichat-response-view--render-blockquote)
                     (pre . pichat-response-view--render-pre)
                     (table . pichat-response-view--render-table))))
              (shr-insert-document dom))
            (when (string-blank-p (buffer-string))
              (error "Markdown rendering produced no visible content"))
            (buffer-substring (point-min) (point-max))))
      (error (pichat-response-view--fallback-string markdown error-data)))))

(defun pichat-response-view-render-markdown (markdown width)
  "Return safely rendered MARKDOWN for WIDTH, or labelled exact-source fallback.
Independent of chats, runtimes and response navigation.  No remote resources
are fetched; links retain the response view's explicit safe-scheme actions."
  (pichat-response-view--rendered-string markdown width))

(defun pichat-response-view-install-faces ()
  "Install shared theme-aware Markdown faces in the current read-only view."
  (pichat-response-view--install-face-remaps))

(defun pichat-response-view--install-face-remaps ()
  "Install theme-aware SHR face remaps in the current response view."
  (dolist (face '(shr-h1 shr-h2 shr-h3 shr-h4 shr-h5 shr-h6))
    (face-remap-add-relative face 'pichat-response-view-heading-face))
  (face-remap-add-relative 'shr-code 'pichat-response-view-code-face)
  (face-remap-add-relative 'shr-link 'pichat-response-view-link-face))

(defun pichat-response-view--replace-rendering (response width &optional preserve-point)
  "Transactionally replace this view with RESPONSE rendered at WIDTH.
When PRESERVE-POINT is non-nil, keep the approximate reading position."
  (let* ((markdown
          (copy-sequence
           (pichat-chat-navigation-response-markdown response)))
         (rendered (pichat-response-view-render-markdown markdown width))
         (fraction (and preserve-point
                        (/ (float (- (point) (point-min)))
                           (max 1 (- (point-max) (point-min))))))
         (inhibit-read-only t))
    (erase-buffer)
    (insert rendered)
    (goto-char (if fraction
                   (+ (point-min)
                      (round (* fraction (- (point-max) (point-min)))))
                 (point-min)))
    (setq-local pichat-response-view-response response)
    (setq-local pichat-response-view-source-markdown markdown)
    (set-buffer-modified-p nil)))

(defun pichat-response-view--call-origin (function response operation)
  "Call origin FUNCTION with RESPONSE or reject stale OPERATION."
  (unless (buffer-live-p pichat-response-view-origin-buffer)
    (user-error "PiChat response origin is no longer live. Snapshot preserved"))
  (unless (functionp function)
    (user-error "PiChat response view cannot %s. Snapshot preserved" operation))
  (with-current-buffer pichat-response-view-origin-buffer
    (funcall function response)))

(defun pichat-response-view-refresh ()
  "Refresh this settled response snapshot from its canonical origin."
  (interactive)
  (let* ((response
          (pichat-response-view--call-origin
           pichat-response-view-refresh-function
           pichat-response-view-response "refresh"))
         (width (window-body-width (selected-window))))
    (unless (pichat-chat-navigation-response-p response)
      (user-error "PiChat response source changed. Snapshot preserved"))
    (pichat-response-view--replace-rendering response width t)
    (message "PiChat response view refreshed")))

(defun pichat-response-view--navigate (direction)
  "Replace this snapshot with the adjacent response in DIRECTION.
Leave the current snapshot untouched on a boundary or failure."
  (let* ((origin pichat-response-view-origin-buffer)
         (function pichat-response-view-adjacent-function)
         (response pichat-response-view-response))
    (unless (buffer-live-p origin)
      (user-error "PiChat response origin is no longer live. Snapshot preserved"))
    (unless (functionp function)
      (user-error "PiChat response navigation is unavailable. Snapshot preserved"))
    (let ((adjacent (with-current-buffer origin (funcall function response direction))))
      (if (not adjacent)
          (message "No %s settled assistant response" direction)
        (unless (pichat-chat-navigation-response-p adjacent)
          (error "Invalid adjacent PiChat response"))
        (pichat-response-view--replace-rendering
         adjacent (window-body-width (selected-window)))
        (message "%s settled assistant response" (capitalize (symbol-name direction)))))))

(defun pichat-response-view-next ()
  "Show the next settled prose-bearing assistant response."
  (interactive)
  (pichat-response-view--navigate 'next))

(defun pichat-response-view-previous ()
  "Show the previous settled prose-bearing assistant response."
  (interactive)
  (pichat-response-view--navigate 'previous))

(defun pichat-response-view--url-at-point ()
  "Return the rendered response URL at point, including at its end."
  (or (get-text-property (point) 'pichat-response-view-url)
      (and (> (point) (point-min))
           (get-text-property (1- (point)) 'pichat-response-view-url))))

(defun pichat-response-view-open-link-at-point ()
  "Open the explicitly allowed rendered response link at point."
  (interactive)
  (let ((url (pichat-response-view--url-at-point)))
    (unless url (user-error "No rendered response link at point"))
    (unless (pichat-response-view-safe-url-p url)
      (user-error "PiChat will not open URL scheme: %s" url))
    (browse-url url)))

(defun pichat-response-view-copy-link-at-point ()
  "Copy the rendered response link destination at point."
  (interactive)
  (let ((url (pichat-response-view--url-at-point)))
    (unless url (user-error "No rendered response link at point"))
    (kill-new url)
    (message "Copied PiChat response link: %s" url)))

(defun pichat-response-view-describe-link-at-point ()
  "Display the rendered response link destination at point."
  (interactive)
  (let ((url (pichat-response-view--url-at-point)))
    (unless url (user-error "No rendered response link at point"))
    (message "%s" url)))

(defun pichat-response-view-copy-markdown ()
  "Copy the exact canonical Markdown owned by this response snapshot."
  (interactive)
  (unless (stringp pichat-response-view-source-markdown)
    (user-error "PiChat response view has no source Markdown"))
  (kill-new pichat-response-view-source-markdown)
  (message "Copied exact response Markdown"))

(defun pichat-response-view-return-to-origin ()
  "Validate this response identity, close the view, and return to its origin."
  (interactive)
  (let ((origin pichat-response-view-origin-buffer)
        (position
         (pichat-response-view--call-origin
          pichat-response-view-return-function
          pichat-response-view-response "return to its origin")))
    (unless (integer-or-marker-p position)
      (user-error "PiChat response source changed. Snapshot preserved"))
    (pichat-view-return origin t)
    (when (buffer-live-p origin)
      (goto-char position))))

(defvar pichat-response-view-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map pichat-view-mode-map)
    (define-key map (kbd "g") #'revert-buffer)
    (define-key map (kbd "n") #'pichat-response-view-next)
    (define-key map (kbd "p") #'pichat-response-view-previous)
    (define-key map (kbd "t") #'pichat-response-view-return-to-origin)
    (define-key map (kbd "w") #'pichat-response-view-copy-markdown)
    (define-key map (kbd "TAB") #'forward-button)
    (define-key map (kbd "<backtab>") #'backward-button)
    (define-key map (kbd "S-TAB") #'backward-button)
    map)
  "Keymap for `pichat-response-view-mode'.")

(define-derived-mode pichat-response-view-mode pichat-view-mode
  "PiChat-Response"
  "Read a rendered view of one settled assistant response.

\\<pichat-response-view-mode-map>\\[revert-buffer] refreshes the response
from its chat.  \\[forward-button] and \\[backward-button] move to the
next and previous link from anywhere in the view; on a link, RET opens it.

\\{pichat-response-view-mode-map}"
  (setq-local revert-buffer-function
              (lambda (&rest _) (pichat-response-view-refresh)))
  (setq-local truncate-lines nil)
  (visual-line-mode 1)
  (pichat-response-view-install-faces))

(defun pichat-response-view-open
    (response origin refresh-function return-function &optional source-name
              adjacent-function)
  "Open rendered RESPONSE associated with the ORIGIN buffer.
REFRESH-FUNCTION and RETURN-FUNCTION are called in ORIGIN with the response
identity.  SOURCE-NAME is used only to name the snapshot buffer.
ADJACENT-FUNCTION is called in ORIGIN with the current response and direction."
  (unless (pichat-chat-navigation-response-p response)
    (error "Invalid canonical PiChat response"))
  (let ((buffer
         (generate-new-buffer
          (pichat-buffer-name "Response" (or source-name "assistant")))))
    (condition-case error-data
        (progn
          (with-current-buffer buffer
            (pichat-response-view-mode)
            (setq-local pichat-response-view-origin-buffer origin)
            (setq-local pichat-response-view-refresh-function refresh-function)
            (setq-local pichat-response-view-return-function return-function)
            (setq-local pichat-response-view-adjacent-function adjacent-function))
          (pichat-view-display buffer 'pichat-preview t)
          (with-current-buffer buffer
            (pichat-response-view--replace-rendering
             response (window-body-width (selected-window))))
          buffer)
      (error
       (when (buffer-live-p buffer) (kill-buffer buffer))
       (signal (car error-data) (cdr error-data))))))

(provide 'pichat-response-view)
;;; pichat-response-view.el ends here
