;;; pichat-launch-extensions.el --- Extensions added for one launch -*- lexical-binding: t; -*-

;;; Commentary:

;; The Extensions list stages an ordered list of (SPEC . CHECKED) entries
;; independently of the launcher.  Its buffer owns any discovery it starts.
;; Pi reports only extensions that register tools or commands.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'pichat-buffer-name)
(require 'pichat-marked-list)
(require 'pichat-presets)
(require 'pichat-tool-discovery)
(require 'pichat-tool-picker)
(require 'pichat-view)

(cl-defstruct (pichat-launch-extensions--draft
               (:constructor pichat-launch-extensions--make-draft))
  specs discovery probe callback probe-error)

(defvar-local pichat-launch-extensions--state nil
  "Draft owned by the current Extensions list.")

(defvar pichat-launch-extensions--history nil
  "Minibuffer history of extensions entered with Add.")

(defun pichat-launch-extensions-checked (added)
  "Return the checked specs of ADDED, an ordered (SPEC . CHECKED) list."
  (cl-loop for (spec . checked) in added when checked collect spec))

(defun pichat-launch-extensions-discovered (draft)
  "Return the extensions of discovery DRAFT that register tools or commands.
Each element is (LABEL . DETAIL).  Extensions are grouped as in the Tools
picker (see `pichat-tool-picker--extension-group-key'): DETAIL is the
package source or path, or for \"Pi built-in\" the built-in paths, or for
\"Unattributed\" the number of tools and commands without a known source.
Items of extensions the probe added are grouped under their specs.  Core
built-in tools and tools of Pi's built-in MCP are not extensions and are
skipped.  Order: discovery order, then Unattributed, then Pi built-in."
  (let ((attribution (pichat-tool-picker-added-attribution
                      (pichat-tool-discovery-draft-context draft)))
        groups)
    (dolist (item (append
                   (cl-remove-if
                    (lambda (tool)
                      (or (member (plist-get tool :name) pichat-presets--known-built-in-tools)
                          (pichat-tool-picker--mcp-source-p tool)))
                    (pichat-tool-discovery-draft-tools draft))
                   (pichat-tool-discovery-draft-commands draft)))
      (let* ((key (pichat-tool-picker--extension-group-key item attribution))
             (entry (assoc key groups)))
        (if entry (setcdr entry (append (cdr entry) (list item)))
          (push (list key item) groups))))
    (setq groups (nreverse groups))
    (setq groups (append (cl-remove-if (lambda (group) (keywordp (car group))) groups)
                         (cl-remove-if-not (lambda (group) (eq (car group) :unattributed)) groups)
                         (cl-remove-if-not (lambda (group) (eq (car group) :builtin)) groups)))
    (let ((labels (mapcar (lambda (group) (pichat-tool-picker--extension-group-label (car group)))
                          groups)))
      (cl-loop for (key . items) in groups
               for label in labels
               collect
               (pcase key
                 (:builtin
                  (cons label (string-join
                               (delete-dups (mapcar (lambda (item)
                                                      (plist-get (plist-get item :source) :path))
                                                    items))
                               ", ")))
                 (:unattributed
                  (cons label (format "%d without a known source" (length items))))
                 (_ (cons (if (> (cl-count label labels :test #'equal) 1) key label)
                          key)))))))

(defun pichat-launch-extensions-duplicate (spec draft)
  "Return how discovery DRAFT shows that Pi already loads SPEC, or nil.
DRAFT must hold ready results of a probe without added extensions.  A
package SPEC (see `pichat-tool-picker-package-spec-p') duplicates a
matching discovered package source; a path duplicates, after resolution
against the probe's directory (and, locally, symbolic links), a
discovered extension's path or base directory.  The result is that
source or path.  Only extensions that register tools or commands are
discovered, and Pi's built-in tools are not files."
  (when (eq (pichat-tool-discovery-draft-status draft) 'ready)
    (let* ((context (pichat-tool-discovery-draft-context draft))
           (cwd (or (plist-get context :cwd) default-directory))
           (transport (plist-get context :transport))
           (local (not (and (pichat-transport-p transport)
                            (eq 'ssh (pichat-transport-kind transport)))))
           (package (pichat-tool-picker-package-spec-p spec))
           (wanted (unless package (pichat-tool-picker-resolve-path spec cwd local)))
           (sources (delq nil (mapcar (lambda (item) (plist-get item :source))
                                      (append (pichat-tool-discovery-draft-tools draft)
                                              (pichat-tool-discovery-draft-commands draft))))))
      (cl-loop for source in sources
               for kind = (plist-get source :source)
               thereis
               (cond
                ((equal kind "builtin") nil)
                (package (and (equal kind spec) kind))
                (wanted
                 (cl-loop for path in (list (plist-get source :path)
                                            (plist-get source :base-dir))
                          thereis (and path
                                       (equal wanted (pichat-tool-picker-resolve-path
                                                      path cwd local))
                                       path))))))))

(defun pichat-launch-extensions--current ()
  "Return the current list's draft or ask the user to open Extensions."
  (or pichat-launch-extensions--state
      (user-error "Open Extensions from the PiChat launcher first")))

(defun pichat-launch-extensions--added ()
  "Return the staged specs paired with their marks."
  (mapcar (lambda (spec) (cons spec (and (member spec pichat-marked-list-selection) t)))
          (pichat-launch-extensions--draft-specs pichat-launch-extensions--state)))

(defun pichat-launch-extensions--duplicates ()
  "Return (SPEC . FOUND) for marked specs already loaded by Pi."
  (let ((draft (pichat-launch-extensions--draft-discovery pichat-launch-extensions--state)))
    (cl-loop for spec in (pichat-launch-extensions-checked (pichat-launch-extensions--added))
             for found = (pichat-launch-extensions-duplicate spec draft)
             when found collect (cons spec found))))

(defun pichat-launch-extensions--duplicates-message (duplicates)
  "Return a message naming DUPLICATES, (SPEC . FOUND) pairs."
  (format "Pi already loads %s; unmark or remove %s"
          (mapconcat (lambda (pair) (format "%s (discovered as %s)" (car pair) (cdr pair)))
                     duplicates ", ")
          (if (cdr duplicates) "them" "it")))

(defun pichat-launch-extensions--print ()
  "Print the added, recent and discovered rows without starting discovery."
  (let* ((state pichat-launch-extensions--state)
         (specs (pichat-launch-extensions--draft-specs state))
         (draft (pichat-launch-extensions--draft-discovery state))
         (status (pichat-tool-discovery-draft-status draft))
         (probe-error (pichat-launch-extensions--draft-probe-error state)))
    (setq tabulated-list-entries
          (append
           (mapcar (lambda (spec) (list spec (vector "Added" spec))) specs)
           (cl-loop for spec in (pichat-presets-recent-extensions)
                    unless (member spec specs)
                    collect (list (cons 'recent spec) (vector "Recent" spec)))
           (when (and (eq status 'ready) (not probe-error))
             (cl-loop for (label . detail) in (pichat-launch-extensions-discovered draft)
                      collect (list (cons 'discovered label)
                                    (vector "Discovered" (format "%s — %s" label detail)))))))
    (setq header-line-format
          (substitute-command-keys
           (concat "Extensions · "
                   (cond (probe-error (format "Unavailable: %s" probe-error))
                         ((eq status 'loading) "Discovering…")
                         ((eq status 'failed)
                          (format "Failed: %s" (pichat-tool-discovery-draft-error draft)))
                         ((eq status 'ready) "Discovery complete")
                         (t "Not discovered"))
                   " · \\[pichat-launch-extensions-done] apply · \\[pichat-launch-extensions-cancel] cancel")))
    (pichat-marked-list-print)))

(defun pichat-launch-extensions-add (spec)
  "Add and mark extension SPEC, a path or package specification."
  (interactive (list (string-trim (read-string "Add extension (path, npm:… or git:…): "
                                              nil 'pichat-launch-extensions--history))))
  (let* ((state (pichat-launch-extensions--current))
         (specs (pichat-launch-extensions--draft-specs state)))
    (unless (pichat-presets-extension-spec-p spec)
      (user-error "Invalid extension %S: one line, not starting with `-'" spec))
    (when (member spec specs) (user-error "%s is already added" spec))
    (when-let* ((found (pichat-launch-extensions-duplicate
                       spec (pichat-launch-extensions--draft-discovery state))))
      (user-error "%s is not added: Pi already loads it (discovered as %s)" spec found))
    (setf (pichat-launch-extensions--draft-specs state) (append specs (list spec)))
    (push spec pichat-marked-list-selection)
    (pichat-launch-extensions--print)))

(defun pichat-launch-extensions-add-recent (id)
  "Add and mark the recent extension at row ID."
  (interactive (list (tabulated-list-get-id)))
  (unless (eq (car-safe id) 'recent) (user-error "Move to a recent extension first"))
  (pichat-launch-extensions-add (cdr id)))

(defun pichat-launch-extensions-remove (spec)
  "Remove added extension SPEC, defaulting interactively to the row at point."
  (interactive (list (tabulated-list-get-id)))
  (let ((state (pichat-launch-extensions--current)))
    (unless (member spec (pichat-launch-extensions--draft-specs state))
      (user-error "Move to an added extension first"))
    (setf (pichat-launch-extensions--draft-specs state)
          (remove spec (pichat-launch-extensions--draft-specs state)))
    (setq pichat-marked-list-selection (remove spec pichat-marked-list-selection))
    (pichat-launch-extensions--print)))

(defun pichat-launch-extensions--stop ()
  "Cancel discovery owned by this list, retaining completed results."
  (let* ((state pichat-launch-extensions--state)
         (draft (and state (pichat-launch-extensions--draft-discovery state))))
    (when (and draft (eq 'loading (pichat-tool-discovery-draft-status draft)))
      (pichat-tool-discovery-draft-reset draft nil))))

(defun pichat-launch-extensions-refresh ()
  "Discover the extensions Pi loads for this launch."
  (interactive)
  (let* ((state (pichat-launch-extensions--current))
         (draft (pichat-launch-extensions--draft-discovery state))
         (buffer (current-buffer)))
    (setf (pichat-launch-extensions--draft-probe-error state) nil)
    (condition-case err
        (pichat-tool-discovery-draft-reset
         draft (funcall (pichat-launch-extensions--draft-probe state)))
      (error
       (pichat-tool-discovery-draft-reset draft nil)
       (setf (pichat-launch-extensions--draft-probe-error state)
             (error-message-string err))))
    (unless (pichat-launch-extensions--draft-probe-error state)
      (pichat-tool-discovery-draft-refresh
       draft
       (lambda (_draft)
         (when (buffer-live-p buffer)
           (with-current-buffer buffer
             (when (eq state pichat-launch-extensions--state)
               (pichat-launch-extensions--print)))))))
    (pichat-launch-extensions--print)))

(defun pichat-launch-extensions--take-callback ()
  "Return the pending callback and clear it from this list's draft."
  (when-let* ((state pichat-launch-extensions--state))
    (prog1 (pichat-launch-extensions--draft-callback state)
      (setf (pichat-launch-extensions--draft-callback state) nil))))

(defun pichat-launch-extensions--killed ()
  "Stop discovery and cancel a list killed without applying or cancelling."
  (let ((callback (pichat-launch-extensions--take-callback)))
    (pichat-launch-extensions--stop)
    (when callback
      ;; Reopen the menu only after Emacs has removed the list's buffer
      ;; from its windows.
      (run-at-time 0 nil callback :cancel))))

(defun pichat-launch-extensions--return (result)
  "Close the list and give RESULT to the launch draft."
  (pichat-launch-extensions--current)
  (when-let* ((callback (pichat-launch-extensions--take-callback)))
    (pichat-view-close (current-buffer) t)
    (funcall callback result)))

(defun pichat-launch-extensions-done ()
  "Stage the marked extensions in the launch draft."
  (interactive)
  (pichat-launch-extensions--current)
  (when-let* ((duplicates (pichat-launch-extensions--duplicates)))
    (user-error "%s" (pichat-launch-extensions--duplicates-message duplicates)))
  (let ((added (pichat-launch-extensions--added)))
    (when-let* ((reason (pichat-presets-note-recent-extensions
                         (pichat-launch-extensions-checked added))))
      (message "Recent extensions kept for this session only: %s" reason))
    (pichat-launch-extensions--return added)))

(defun pichat-launch-extensions-cancel ()
  "Discard changes and return to the launch draft."
  (interactive)
  (pichat-launch-extensions--return :cancel))

(defvar pichat-launch-extensions-mode-map
  (define-keymap
    "+" #'pichat-launch-extensions-add
    "a" #'pichat-launch-extensions-add-recent
    "-" #'pichat-launch-extensions-remove
    "r" #'pichat-launch-extensions-refresh
    "RET" #'pichat-launch-extensions-done
    "<return>" #'pichat-launch-extensions-done
    "q" #'pichat-launch-extensions-cancel
    "C-c C-k" #'pichat-launch-extensions-cancel)
  "Keymap for the added extensions list.")

(define-derived-mode pichat-launch-extensions-mode pichat-marked-list-mode "PiChat Extensions"
  "Choose added extensions for this launch.

\{pichat-launch-extensions-mode-map}"
  (setq tabulated-list-format [("Group" 11 nil) ("Extension" 0 nil)]
        pichat-marked-list-markable-p #'stringp
        revert-buffer-function (lambda (&rest _) (pichat-launch-extensions--print)))
  (add-hook 'kill-buffer-hook #'pichat-launch-extensions--killed nil t)
  (tabulated-list-init-header))

(defun pichat-launch-extensions-open (added discovery probe callback)
  "Pick from a copy of ADDED, an ordered list of (SPEC . CHECKED) entries.
DISCOVERY is a discovery draft owned by this list.  PROBE returns the
launch's discovery context on explicit refresh.  CALLBACK receives the
changes on apply or `:cancel' if the list is cancelled or killed.
Opening the list neither probes nor starts Pi."
  (let ((buffer (generate-new-buffer (pichat-buffer-name "Extensions"))))
    (with-current-buffer buffer
      (pichat-launch-extensions-mode)
      (setq pichat-launch-extensions--state
            (pichat-launch-extensions--make-draft
             :specs (mapcar #'car added) :discovery discovery :probe probe :callback callback)
            pichat-marked-list-selection (pichat-launch-extensions-checked added))
      (pichat-launch-extensions--print))
    (pichat-view-display buffer 'pichat-extensions t)))

(provide 'pichat-launch-extensions)
;;; pichat-launch-extensions.el ends here
