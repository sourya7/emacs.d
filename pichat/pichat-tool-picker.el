;;; pichat-tool-picker.el --- Tools list for launch drafts -*- lexical-binding: t; -*-

;;; Commentary:

;; Edit the Tools selection of a launch, restart or job draft in a marked
;; list.  Rows are grouped as built-in, extension, MCP and Emacs-defined
;; tools, and marking a heading marks the eligible tools under it.  The
;; list owns the discovery it starts: applying, cancelling or killing it
;; stops that discovery, and the owner's callback receives the result.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'pichat-buffer-name)
(require 'pichat-marked-list)
(require 'pichat-tool-selection)
(require 'pichat-mcp-discovery)
(require 'pichat-tool-discovery)
(require 'pichat-path)
(require 'pichat-tools)
(require 'pichat-view)

(defvar-local pichat-tool-picker--state nil
  "Draft owned by the current Tools list.")

(defun pichat-tool-picker--selection ()
  "Return the current Tools draft."
  (plist-get pichat-tool-picker--state :draft))

(defun pichat-tool-picker--redisplay ()
  "Reprint the current buffer if it is a Tools list."
  (when (derived-mode-p 'pichat-tool-picker-mode)
    (pichat-tool-picker--print)))

(defun pichat-tool-picker--set-selection (selection)
  "Store SELECTION without changing the launch configuration."
  (setf (plist-get pichat-tool-picker--state :draft) selection)
  (pichat-tool-picker--redisplay))

(defun pichat-tool-picker--mcp-source-p (tool)
  "Return non-nil when Pi reports TOOL as registered by its built-in MCP."
  (let ((source (plist-get tool :source)))
    (and (equal (plist-get source :source) "builtin")
         (equal (plist-get source :path) "builtin:mcp"))))

(defun pichat-tool-picker--extension-tools ()
  "Return custom tools, excluding known built-in and MCP tools.
Exact known built-in and listed MCP names are excluded, and so are tools Pi
attributes to its built-in MCP (`builtin:mcp'), which belong under MCP
servers.  Do not guess provenance from prefixes.  Tools of MCP servers that
an extension registers may consequently appear here, under that extension."
  (let ((mcp-names (cl-loop for server in (plist-get pichat-tool-picker--state :servers)
                            append (mapcar (lambda (tool)
                                             (pichat-tool-selection--name
                                              (plist-get server :name) (plist-get tool :name)))
                                           (plist-get server :tools)))))
    (when-let* ((draft (plist-get pichat-tool-picker--state :discovery)))
      (cl-remove-if
       (lambda (tool) (or (member (plist-get tool :name)
                                 (append pichat-presets--known-built-in-tools mcp-names))
                         (pichat-tool-picker--mcp-source-p tool)))
       (pichat-tool-discovery-draft-tools draft)))))

;;; Extension tool groups

(defun pichat-tool-picker--grouped-p ()
  "Return non-nil if at least one extension tool has source information."
  (cl-some (lambda (tool) (plist-get tool :source))
           (pichat-tool-picker--extension-tools)))

;; Pi reports every extension loaded with `-e' as source `cli' with the
;; resolved path of its entry file, never the spec as typed (probed against
;; Pi 1.5.1).  An `npm:' or `git:' spec is installed into Pi's temporary
;; package cache, <agent>/tmp/extensions/npm/<hash>/node_modules/<name>/
;; and <agent>/tmp/extensions/git-<host>/<hash>/<owner>/<repo>/, where
;; <hash> is eight hexadecimal digits.

(defconst pichat-tool-picker--git-shortcut-hosts
  '(("github" . "github.com") ("gitlab" . "gitlab.com") ("bitbucket" . "bitbucket.org"))
  "Hosts of the git shortcut prefixes Pi accepts.")

(defconst pichat-tool-picker--package-cache-regexp
  "/tmp/extensions/\\(?:npm\\|git-[^/]+\\)/[0-9a-f]\\{8\\}/"
  "Match a path inside Pi's cache of packages loaded with `-e'.")

(defun pichat-tool-picker-package-spec-p (spec)
  "Return non-nil when extension SPEC names a package, not a path.
Pi installs `npm:' specs with npm and treats `git:', `github:', `http:',
`https:' and `ssh:' specs as git repositories; anything else is a path."
  (string-match-p "\\`\\(?:npm\\|git\\|github\\|http\\|https\\|ssh\\):" spec))

(defun pichat-tool-picker-resolve-path (path cwd local)
  "Return PATH resolved against CWD, without a trailing slash, or nil.
LOCAL non-nil means PATH is on this host: resolve symbolic links too.  A
remote PATH is a path on the target (passed to its Pi unchanged), so
only an absolute or relative path is resolved, never `~'."
  (cond
   (local (directory-file-name (file-truename (expand-file-name path cwd))))
   ((string-prefix-p "~" path) nil)
   (t (directory-file-name (expand-file-name path cwd)))))

(defun pichat-tool-picker--npm-name (spec)
  "Return the package name of `npm:' SPEC, as Pi parses it.
The name keeps a leading @scope and drops a trailing @version."
  (let ((spec (string-trim (substring spec (length "npm:")))))
    (if (string-match "\\`\\(@?[^@]+\\)\\(?:@.+\\)?\\'" spec)
        (match-string 1 spec)
      spec)))

(defun pichat-tool-picker--git-repository (spec)
  "Return (HOST . PATH) of git SPEC as Pi installs it, or nil.
PATH is the repository path, usually OWNER/REPO, without a @ref or
#committish and without a .git suffix."
  (let ((url (string-trim (string-remove-prefix "git:" spec))) host path)
    (cond
     ((string-match "\\`git@\\([^:/]+\\):\\(.+\\)\\'" url)
      (setq host (match-string 1 url) path (match-string 2 url)))
     ((string-match "\\`[a-z][a-z0-9+.-]*://\\(?:[^@/]*@\\)?\\([^/:]+\\)\\(?::[0-9]*\\)?/\\(.+\\)\\'" url)
      (setq host (match-string 1 url) path (match-string 2 url)))
     ((string-match "\\`\\([a-z]+\\):\\(.+\\)\\'" url)
      (setq host (cdr (assoc (match-string 1 url) pichat-tool-picker--git-shortcut-hosts))
            path (match-string 2 url)))
     ((string-match "\\`\\([^/]+\\)/\\(.+\\)\\'" url)
      (setq host (match-string 1 url) path (match-string 2 url))))
    (when (and host path)
      (setq path (replace-regexp-in-string "[#@].*\\'" "" path)
            path (replace-regexp-in-string "\\.git\\'" "" path)
            path (directory-file-name (string-trim-left path "/+")))
      (when (string-match-p "[^/]/[^/]" path)
        (cons host path)))))

(defun pichat-tool-picker-added-attribution (context)
  "Return how to attribute tools to the added extensions of CONTEXT, or nil.
CONTEXT is a discovery probe context; its :extensions are the specs
loaded with `-e'.  The result is a plist: :matchers, (SPEC KIND DATA)
where KIND is `npm' (DATA the package name), `git' (DATA (HOST . PATH))
or `path' (DATA the resolved path, nil when it cannot be resolved), and
:cwd and :local for resolving the tools' paths."
  (when-let* ((specs (plist-get context :extensions)))
    (let* ((cwd (or (plist-get context :cwd) default-directory))
           (transport (plist-get context :transport))
           (local (not (and (pichat-transport-p transport)
                            (eq 'ssh (pichat-transport-kind transport))))))
      (list :cwd cwd :local local
            :matchers
            (mapcar
             (lambda (spec)
               (cond
                ((string-prefix-p "npm:" spec)
                 (list spec 'npm (pichat-tool-picker--npm-name spec)))
                ((pichat-tool-picker-package-spec-p spec)
                 (list spec 'git (pichat-tool-picker--git-repository spec)))
                (t (list spec 'path
                         (ignore-errors (pichat-tool-picker-resolve-path spec cwd local))))))
             specs)))))

(defun pichat-tool-picker--added-extension (path attribution)
  "Return the added spec of ATTRIBUTION that Pi loaded from PATH, or nil.
PATH is the entry file Pi reports for a tool loaded with `-e'.  A path
spec matches its own resolved path, or for a directory any path below
it; the most specific (longest) one wins.  An `npm:' spec matches its
node_modules/<name>/ directory in Pi's package cache, a git spec its
git-<host>/<hash>/<owner>/<repo>/ directory."
  (let* ((local (plist-get attribution :local))
         (resolved (ignore-errors
                     (pichat-tool-picker-resolve-path
                      path (plist-get attribution :cwd) local)))
         best best-length)
    (pcase-dolist (`(,spec ,kind ,data) (plist-get attribution :matchers))
      (pcase kind
        ('npm
         (when (and (not best)
                    (string-match-p (concat "/npm/[0-9a-f]\\{8\\}/node_modules/"
                                            (regexp-quote data) "/")
                                    path))
           (setq best spec best-length most-positive-fixnum)))
        ('git
         (when (and data (not best)
                    (string-match-p (concat "/git-" (regexp-quote (car data))
                                            "/[0-9a-f]\\{8\\}/" (regexp-quote (cdr data)) "/")
                                    path))
           (setq best spec best-length most-positive-fixnum)))
        ('path
         (when (and data resolved
                    (or (equal resolved data)
                        (string-prefix-p (file-name-as-directory data) resolved))
                    (> (length data) (or best-length -1)))
           (setq best spec best-length (length data))))))
    best))

(defun pichat-tool-picker--extension-group-key (tool &optional attribution)
  "Return the group identity of extension TOOL from its provenance.
The identity is `:builtin' for tools shipped with Pi (\"Pi built-in\"),
and otherwise:
- for a tool loaded with `-e' (source `cli'): the added extension's spec
  exactly as given, when ATTRIBUTION (see
  `pichat-tool-picker-added-attribution') matches the tool's path to one;
- `:unattributed' without provenance, or for an unmatched `cli' tool in
  Pi's package cache (whose path names no stable extension);
- the package directory or file path for other extensions Pi loaded from a
  path (`cli', `local', `auto', `sdk' sources);
- the package source exactly as Pi reports it (for example
  `npm:name@1.2.3' or `git:github.com/owner/repo')."
  (let* ((info (plist-get tool :source))
         (source (plist-get info :source))
         (path (plist-get info :path)))
    (cond
     ((not info) :unattributed)
     ((equal source "builtin") :builtin)
     ((and (equal source "cli") attribution
           (pichat-tool-picker--added-extension path attribution)))
     ((and (equal source "cli")
           (string-match-p pichat-tool-picker--package-cache-regexp path))
      :unattributed)
     ((member source '("cli" "local" "auto" "sdk"))
      (or (plist-get info :base-dir) path))
     (t source))))

(defun pichat-tool-picker-group-tool-names (source tools &optional attribution)
  "Return the names of the eligible extension TOOLS in the group SOURCE.
SOURCE is a preset group source: a tool belongs to it when its group
identity (`pichat-tool-picker--extension-group-key' with ATTRIBUTION)
equals SOURCE, or, for a `builtin:' SOURCE, when Pi reports that path.
Known built-ins and tools of Pi's built-in MCP are never extension tools.
This expands a (SOURCE . :all) group to the tools discovered now."
  (cl-loop for tool in tools
           for info = (plist-get tool :source)
           when (and (plist-get tool :eligible)
                     (not (member (plist-get tool :name)
                                  pichat-presets--known-built-in-tools))
                     (not (pichat-tool-picker--mcp-source-p tool))
                     (or (equal source (pichat-tool-picker--extension-group-key
                                        tool attribution))
                         (and (equal (plist-get info :source) "builtin")
                              (equal (plist-get info :path) source))))
           collect (plist-get tool :name)))

(defun pichat-tool-picker-tool-sources (names draft)
  "Return (NAME . SOURCE) for each extension tool NAME as DRAFT groups it.
DRAFT is the discovery draft the Tools picker chose NAMES from.  SOURCE
is the source used to group that tool when saving a preset: an added
extension spec, a package source or a path (including `builtin:' paths).
It is nil if the tool has no stable source, was not discovered, or
DRAFT is not ready."
  (let* ((ready (and draft (eq 'ready (pichat-tool-discovery-draft-status draft))))
         (tools (and ready (pichat-tool-discovery-draft-tools draft)))
         (attribution (and ready (pichat-tool-picker-added-attribution
                                  (pichat-tool-discovery-draft-context draft)))))
    (mapcar (lambda (name)
              (let* ((tool (cl-find name tools :key (lambda (tool) (plist-get tool :name))
                                    :test #'equal))
                     (key (and tool (pichat-tool-picker--extension-group-key
                                     tool attribution)))
                     (source (cond ((stringp key) key)
                                   ((eq key :builtin)
                                    (plist-get (plist-get tool :source) :path)))))
                (cons name (and (pichat-presets-extension-spec-p source)
                                (copy-sequence source)))))
            names)))

(defun pichat-tool-picker-expand-all (preset draft)
  "Return resolved PRESET with its :all groups expanded from DRAFT.
DRAFT is a ready discovery draft probed with the runtime's context; its
tools and added-extension attribution decide each group's current tools.
See `pichat-presets-expand-all'."
  (let ((tools (pichat-tool-discovery-draft-tools draft))
        (attribution (pichat-tool-picker-added-attribution
                      (pichat-tool-discovery-draft-context draft))))
    (pichat-presets-expand-all
     preset
     (mapcar (lambda (source)
               (cons source (pichat-tool-picker-group-tool-names
                             source tools attribution)))
             (pichat-presets-all-sources preset)))))

(defun pichat-tool-picker--extension-group-label (key)
  "Return a short label for group KEY: package or file name."
  (pcase key
    (:builtin "Pi built-in")
    (:unattributed "Unattributed")
    ((pred (lambda (key) (not (pichat-tool-picker-package-spec-p key))))
     ;; A path, absolute or as an added extension was given.
     (let* ((path (directory-file-name key))
            (base (file-name-base path)))
       (cond
        ((member base '("" "." ".." "~")) key)
        ((equal base "index")
         (let ((parent (file-name-directory path)))
           (if parent (file-name-nondirectory (directory-file-name parent)) base)))
        (t base))))
    ((pred (string-prefix-p "npm:"))
     ;; The package name as Pi parses it, without its @scope.
     (let ((name (file-name-nondirectory (pichat-tool-picker--npm-name key))))
       (if (string-empty-p name) key name)))
    ((and (pred pichat-tool-picker--git-repository)
          (app pichat-tool-picker--git-repository `(,_ . ,path)))
     (file-name-nondirectory path))
    (_
     ;; Strip a scheme, a trailing @version (not a leading npm @scope) and
     ;; a .git suffix, then keep the last path component.
     (let* ((spec (replace-regexp-in-string "\\`[a-z]+:\\(//\\)?" "" key))
            (spec (replace-regexp-in-string "\\(.\\)@[^@/]*\\'" "\\1" spec))
            (spec (replace-regexp-in-string "\\.git\\'" "" spec))
            (name (file-name-nondirectory (directory-file-name spec))))
       (if (string-empty-p name) key name)))))

(defun pichat-tool-picker--extension-groups ()
  "Return ordered (KEY LABEL . TOOLS) extension tool groups.
Extensions come in discovery order, then \"Unattributed\", then \"Pi
built-in\".  Tools of the extensions the probe added with `-e' group
under their specs.  Labels shared by several groups fall back to their
keys."
  (let ((attribution (when-let* ((draft (plist-get pichat-tool-picker--state :discovery)))
                       (pichat-tool-picker-added-attribution
                        (pichat-tool-discovery-draft-context draft))))
        groups)
    (dolist (tool (pichat-tool-picker--extension-tools))
      (let* ((key (pichat-tool-picker--extension-group-key tool attribution))
             (entry (assoc key groups)))
        (if entry (setcdr entry (append (cdr entry) (list tool)))
          (push (list key tool) groups))))
    (setq groups (nreverse groups))
    (setq groups (append (cl-remove-if (lambda (group) (keywordp (car group))) groups)
                         (cl-remove-if-not (lambda (group) (eq (car group) :unattributed)) groups)
                         (cl-remove-if-not (lambda (group) (eq (car group) :builtin)) groups)))
    (let ((labels (mapcar (lambda (group) (pichat-tool-picker--extension-group-label (car group)))
                          groups)))
      (cl-loop for (key . tools) in groups
               for label in labels
               collect (cons key (cons (if (and (stringp key) (> (cl-count label labels :test #'equal) 1))
                                           key label)
                                       tools))))))

;;; Include future tools

;; The draft's :all lists the group sources whose future tools are
;; included, (SOURCE . :all) in a preset.  Their current tools are always
;; checked in :extensions as well, so what a launch enables is visible.

(defun pichat-tool-picker--source-names (source)
  "Return the eligible extension tools discovered for group SOURCE."
  (pichat-tool-picker-group-tool-names
   source (pichat-tool-picker--extension-tools)
   (when-let* ((draft (plist-get pichat-tool-picker--state :discovery)))
     (pichat-tool-picker-added-attribution (pichat-tool-discovery-draft-context draft)))))

(defun pichat-tool-picker--future-p (key)
  "Return non-nil when the draft includes the future tools of group KEY."
  (and (stringp key) (member key (plist-get (pichat-tool-picker--selection) :all)) t))

(defun pichat-tool-picker--materialize-all ()
  "Check the discovered tools of every group whose future tools are included.
Once discovery is ready the draft holds them as exact names and is no
longer :unexpanded.  Nothing changes before that."
  (when-let* ((draft (plist-get pichat-tool-picker--state :discovery)))
    (when (eq 'ready (pichat-tool-discovery-draft-status draft))
      (let* ((selection (copy-tree (pichat-tool-picker--selection)))
             (names (plist-get selection :extensions)))
        (dolist (source (plist-get selection :all))
          (dolist (name (pichat-tool-picker--source-names source))
            (unless (member name names) (setq names (append names (list name))))))
        (setq selection (plist-put selection :extensions names))
        (setf (plist-get pichat-tool-picker--state :draft)
              (cl-loop for (key value) on selection by #'cddr
                       unless (eq key :unexpanded) append (list key value)))))))

(defun pichat-tool-picker--drop-future (selection names)
  "Return SELECTION without future tools of groups containing any of NAMES.
Unchecking a tool of such a group turns its \"Include future tools\" off."
  (plist-put selection :all
             (cl-remove-if (lambda (source)
                             (cl-intersection names (pichat-tool-picker--source-names source)
                                              :test #'equal))
                           (plist-get selection :all))))

(defun pichat-tool-picker--toggle-future (key)
  "Toggle whether the draft includes the future tools of group KEY.
Turning it on also checks every current eligible tool of the group;
turning it off keeps the checked tools as exact names."
  (let* ((selection (copy-tree (pichat-tool-picker--selection)))
         (all (plist-get selection :all)))
    (if (member key all)
        (setq selection (plist-put selection :all (remove key all)))
      (unless (eq 'ready (pichat-tool-discovery-draft-status
                          (plist-get pichat-tool-picker--state :discovery)))
        (user-error "Extension discovery is incomplete"))
      (setq selection (plist-put selection :all (append all (list key))))
      (let ((names (plist-get selection :extensions)))
        (dolist (name (pichat-tool-picker--source-names key))
          (unless (member name names) (setq names (append names (list name)))))
        (setq selection (plist-put selection :extensions names))))
    (pichat-tool-picker--set-selection selection)))

;;; MCP servers

(defun pichat-tool-picker--mcp-access (selection)
  "Validate the MCP part of SELECTION and return its launch-only route, if any."
  (when (plist-get selection :mcp)
    (let ((draft (plist-get pichat-tool-picker--state :discovery))
          (servers (plist-get pichat-tool-picker--state :servers)))
      (if (and draft (eq 'ready (pichat-tool-discovery-draft-status draft)))
          (pichat-tool-selection-mcp-access selection servers (pichat-tool-picker--extension-tools))
        (when (pichat-tool-selection-mcp-indirect-p selection servers)
          (user-error "Indirect MCP selections require successful extension discovery"))))))

;;; Emacs-defined tool groups

(defun pichat-tool-picker--emacs-groups ()
  "Return ordered (GROUP . TOOLS) from the picker's Emacs tool catalogue."
  (let (groups)
    (dolist (tool (plist-get pichat-tool-picker--state :emacs-catalogue))
      (let* ((group (plist-get tool :group))
             (entry (assoc group groups)))
        (if entry (setcdr entry (append (cdr entry) (list tool)))
          (setq groups (append groups (list (list group tool)))))))
    groups))

(defun pichat-tool-picker--emacs-missing ()
  "Return selected Emacs tool names absent from the picker catalogue."
  (let ((names (mapcar (lambda (tool) (plist-get tool :name))
                       (plist-get pichat-tool-picker--state :emacs-catalogue))))
    (cl-remove-if (lambda (name) (member name names))
                  (plist-get (pichat-tool-picker--selection) :emacs))))

;;; Discovery

(defun pichat-tool-picker--stop-discovery ()
  "Cancel pending discovery; retain completed owner-scoped results."
  (when-let* ((draft (plist-get pichat-tool-picker--state :discovery))
              (cancel (pichat-tool-discovery-draft-cancel draft)))
    (funcall cancel)
    (setf (pichat-tool-discovery-draft-cancel draft) nil)
    (when (eq 'loading (pichat-tool-discovery-draft-status draft))
      (setf (pichat-tool-discovery-draft-status draft) nil)))
  (when-let* ((cancel (plist-get pichat-tool-picker--state :cancel-extension-start)))
    (funcall cancel))
  (setf (plist-get pichat-tool-picker--state :cancel-extension-start) nil)
  (when-let* ((cancel (plist-get pichat-tool-picker--state :cancel))) (funcall cancel))
  (setf (plist-get pichat-tool-picker--state :cancel) nil))

(defun pichat-tool-picker--owner-p (buffer state)
  "Return non-nil if BUFFER is live and still owns picker STATE."
  (and (buffer-live-p buffer)
       (eq state (buffer-local-value 'pichat-tool-picker--state buffer))))

(defun pichat-tool-picker--discover-extensions (&optional force)
  "Discover extension tools, reusing the draft unless FORCE."
  (let* ((state pichat-tool-picker--state)
         (buffer (current-buffer))
         (draft (plist-get state :discovery)))
    (when (and draft (or force (not (eq 'ready (pichat-tool-discovery-draft-status draft)))))
      (pichat-tool-discovery-draft-refresh
       draft (lambda (_draft)
               (when (pichat-tool-picker--owner-p buffer state)
                 (with-current-buffer buffer
                   (pichat-tool-picker--materialize-all)
                   (pichat-tool-picker--redisplay)))))
      (pichat-tool-picker--redisplay))))

(defun pichat-tool-picker--discover (&optional force-extensions)
  "Refresh the MCP listing for the draft's target.
Non-nil FORCE-EXTENSIONS also refreshes extension discovery instead of
reusing its results.  Results update this list in place."
  (pichat-tool-picker--stop-discovery)
  (let* ((state pichat-tool-picker--state)
         (buffer (current-buffer))
         (version (1+ (or (plist-get state :version) 0)))
         (transport (plist-get state :transport))
         (ssh (eq (pichat-transport-kind transport) 'ssh)))
    (setf (plist-get state :version) version
          (plist-get state :loaded) nil
          (plist-get state :error) "Discovering MCP servers…")
    (setq pichat-tool-picker--state state)
    (pichat-tool-picker--redisplay)
    (cl-labels ((current-p ()
                  (and (pichat-tool-picker--owner-p buffer state)
                       (= version (plist-get state :version))))
                (complete (servers errors)
                  (when (current-p)
                    (with-current-buffer buffer
                      (setf (plist-get state :servers) servers
                            (plist-get state :loaded) (or servers (not errors))
                            (plist-get state :error)
                            (if errors (format "%s" errors)
                              (unless servers "No MCP servers configured")))
                      (when ssh
                        ;; Completion can precede TRAMP's stderr teardown tail.
                        (setf (plist-get state :cancel-extension-start)
                              (pichat-transport-defer
                               transport
                               (lambda ()
                                 (when (current-p)
                                   (with-current-buffer buffer
                                     (setf (plist-get state :cancel-extension-start) nil)
                                     (pichat-tool-picker--discover-extensions
                                      force-extensions)))))))
                      (pichat-tool-picker--redisplay)))))
      (let ((cancel (pichat-mcp-discovery-start
                     transport (plist-get state :runtime-cwd)
                     (or (pichat-transport-pi-executable transport) (plist-get state :executable))
                     #'complete)))
        (if (current-p)
            (progn
              (setf (plist-get state :cancel) cancel)
              (unless ssh (pichat-tool-picker--discover-extensions force-extensions)))
          (when cancel (funcall cancel)))))))

(defun pichat-tool-picker--mcp-status ()
  "Describe MCP discovery and any launch-only access requirement."
  (let* ((state pichat-tool-picker--state)
         (count (length (plist-get state :servers)))
         (note (when (plist-get state :loaded)
                 (condition-case err
                     (when-let* ((route (pichat-tool-picker--mcp-access
                                         (pichat-tool-picker--selection))))
                       (format "%s (required by MCP selection at launch)" route))
                   (user-error (propertize (error-message-string err) 'face 'warning))))))
    (string-join
     (delq nil (list (or (plist-get state :error)
                         (format "%d server%s" count (if (= count 1) "" "s")))
                     note))
     "; ")))

(defun pichat-tool-picker--extension-status ()
  "Describe extension discovery without activation jargon."
  (let ((draft (plist-get pichat-tool-picker--state :discovery)))
    (if (not draft) "not available"
      (pcase (pichat-tool-discovery-draft-status draft)
        ('loading "discovering…")
        ('ready (format "%d found" (length (pichat-tool-picker--extension-tools))))
        ('failed (propertize (format "failed: %s" (pichat-tool-discovery-draft-error draft))
                             'face 'warning))
        (_ "not available")))))

(defun pichat-tool-picker--emacs-status ()
  "Describe the Emacs-defined tools, noting why tools are unavailable."
  (let ((missing (pichat-tool-picker--emacs-missing))
        (transport (plist-get pichat-tool-picker--state :transport)))
    (cond
     ((not (pichat-rpc-bridge-p transport))
      (propertize (if (and transport (eq (pichat-transport-kind transport) 'ssh))
                      "not over SSH"
                    "no PiChat bridge")
                  'face 'warning))
     (missing
      (propertize (format "Not loaded, skipped: %s" (string-join missing ", "))
                  'face 'warning))
     (t "selecting does not approve calls"))))

;;; Rows

(defun pichat-tool-picker--text (text)
  "Return TEXT on one line."
  (replace-regexp-in-string "[[:cntrl:]]+" " " (or text "")))

(defun pichat-tool-picker--checked-p (id)
  "Return non-nil when the draft selects the tool or option of row ID."
  (let ((selection (pichat-tool-picker--selection)))
    (pcase id
      (`(builtin . ,name) (member name (plist-get selection :builtins)))
      (`(extension . ,name) (member name (plist-get selection :extensions)))
      (`(future . ,key) (pichat-tool-picker--future-p key))
      (`(mcp . ,pair) (member pair (plist-get selection :mcp)))
      (`(emacs . ,name) (member name (plist-get selection :emacs))))))

(defun pichat-tool-picker--count (ids)
  "Return how many of the tool rows IDS are selected, as N/M."
  (format "%d/%d" (cl-count-if #'pichat-tool-picker--checked-p ids) (length ids)))

(defun pichat-tool-picker--heading (id level label members choices details)
  "Return a heading row.
ID, LEVEL, LABEL and DETAILS are as in `pichat-tool-picker--rows'.
MEMBERS are the IDs of its tool rows, CHOICES the eligible ones."
  (list :id id :level level :label label :details details
        :members members :choices choices))

(defun pichat-tool-picker--tool (id level label eligible details)
  "Return a tool row; ELIGIBLE non-nil means it can be selected.
ID, LEVEL, LABEL and DETAILS are as in `pichat-tool-picker--rows'."
  (list :id id :level level :label label :details details :eligible eligible))

(defun pichat-tool-picker--extension-rows (tools level)
  "Return rows for extension TOOLS at LEVEL."
  (mapcar (lambda (tool)
            (pichat-tool-picker--tool
             (cons 'extension (plist-get tool :name)) level (plist-get tool :name)
             (plist-get tool :eligible)
             (concat (unless (plist-get tool :eligible) "unavailable · ")
                     (pichat-tool-picker--text (plist-get tool :description)))))
          tools))

(defun pichat-tool-picker--choices (rows)
  "Return the IDs of the eligible tool ROWS."
  (cl-loop for row in rows when (plist-get row :eligible) collect (plist-get row :id)))

(defun pichat-tool-picker--rows ()
  "Return the Tools list's rows in display order.
Each row is a plist with :id, :level (0 for a section, 1 for a group or
a section's tool, 2 for a group's tool), :label and :details.  Heading
IDs start with `heading' and the headings carry :members and :choices,
as `pichat-tool-picker--heading' describes.  Tool rows carry :eligible."
  (let ((state pichat-tool-picker--state) rows)
    ;; Built-in tools.
    (let ((tools (mapcar (lambda (name) (pichat-tool-picker--tool (cons 'builtin name) 1 name t ""))
                         (plist-get state :baseline))))
      (push (pichat-tool-picker--heading
             '(heading builtin) 0 "Built-in tools"
             (mapcar (lambda (row) (plist-get row :id)) tools) (pichat-tool-picker--choices tools)
             (pichat-tool-picker--count (mapcar (lambda (row) (plist-get row :id)) tools)))
            rows)
      (setq rows (append (reverse tools) rows)))
    ;; Extension tools, grouped by provenance when Pi reports it.
    (let* ((all (pichat-tool-picker--extension-tools))
           (all-rows (pichat-tool-picker--extension-rows all 1)))
      (push (pichat-tool-picker--heading
             '(heading extension) 0 "Extension tools"
             (mapcar (lambda (row) (plist-get row :id)) all-rows)
             (pichat-tool-picker--choices all-rows)
             (pichat-tool-picker--extension-status))
            rows)
      (if (not (pichat-tool-picker--grouped-p))
          (setq rows (append (reverse all-rows) rows))
        (pcase-dolist (`(,key ,label . ,tools) (pichat-tool-picker--extension-groups))
          (let* ((tool-rows (pichat-tool-picker--extension-rows tools 2))
                 (ids (mapcar (lambda (row) (plist-get row :id)) tool-rows)))
            (push (pichat-tool-picker--heading
                   (list 'heading 'extension key) 1 label ids
                   (pichat-tool-picker--choices tool-rows)
                   (concat (if (pichat-tool-picker--future-p key) "all"
                             (pichat-tool-picker--count ids))
                           (when (and (stringp key) (not (equal key label)))
                             (concat " · " key))))
                  rows)
            ;; Only an extension has a stable identity to include future tools of.
            (when (stringp key)
              (push (pichat-tool-picker--tool (cons 'future key) 2 "Include future tools" t
                                              "also tools it registers later")
                    rows))
            (setq rows (append (reverse tool-rows) rows))))))
    ;; MCP servers.
    (let* ((servers
            (mapcar
             (lambda (server)
               (let ((name (plist-get server :name)))
                 (cons server
                       (mapcar (lambda (tool)
                                 (let ((eligible (plist-get tool :eligible)))
                                   (pichat-tool-picker--tool
                                    (cons 'mcp (cons name (plist-get tool :name))) 2
                                    (plist-get tool :name) eligible
                                    (concat (or (plist-get tool :exposure) "unknown exposure")
                                            (unless eligible ", unavailable")))))
                               (plist-get server :tools)))))
             (plist-get state :servers)))
           (all-rows (apply #'append (mapcar #'cdr servers))))
      (push (pichat-tool-picker--heading
             '(heading mcp) 0 "MCP servers"
             (mapcar (lambda (row) (plist-get row :id)) all-rows)
             (pichat-tool-picker--choices all-rows)
             (pichat-tool-picker--mcp-status))
            rows)
      (pcase-dolist (`(,server . ,tool-rows) servers)
        (let ((ids (mapcar (lambda (row) (plist-get row :id)) tool-rows)))
          (push (pichat-tool-picker--heading
                 (list 'heading 'mcp (plist-get server :name)) 1 (plist-get server :name)
                 ids (pichat-tool-picker--choices tool-rows)
                 (format "%s, %s" (or (plist-get server :state) "unknown")
                         (pichat-tool-picker--count ids)))
                rows)
          (setq rows (append (reverse tool-rows) rows)))))
    ;; Emacs-defined tools.
    (let* ((groups
            (mapcar
             (lambda (group)
               (cons (car group)
                     (mapcar (lambda (tool)
                               (pichat-tool-picker--tool
                                (cons 'emacs (plist-get tool :name)) 2 (plist-get tool :name) t
                                (concat (when (plist-get tool :mutating) "approval · ")
                                        (pichat-tool-picker--text (plist-get tool :description)))))
                             (cdr group))))
             (pichat-tool-picker--emacs-groups)))
           (all-ids (mapcar (lambda (row) (plist-get row :id))
                            (apply #'append (mapcar #'cdr groups)))))
      (push (pichat-tool-picker--heading
             '(heading emacs) 0 "Emacs-defined tools" all-ids all-ids
             (pichat-tool-picker--emacs-status))
            rows)
      (pcase-dolist (`(,group . ,tool-rows) groups)
        (let ((ids (mapcar (lambda (row) (plist-get row :id)) tool-rows)))
          (push (pichat-tool-picker--heading (list 'heading 'emacs group) 1 group ids ids
                                             (pichat-tool-picker--count ids))
                rows)
          (setq rows (append (reverse tool-rows) rows)))))
    (nreverse rows)))

(defun pichat-tool-picker--row (id)
  "Return the row with ID, or nil."
  (cl-find id (pichat-tool-picker--rows) :key (lambda (row) (plist-get row :id)) :test #'equal))

(defun pichat-tool-picker--marked-p (row)
  "Return non-nil when ROW shows a mark.
A heading is marked when all of its eligible tools are selected."
  (if (eq (car (plist-get row :id)) 'heading)
      (let ((choices (plist-get row :choices)))
        (and choices (cl-every #'pichat-tool-picker--checked-p choices)))
    (pichat-tool-picker--checked-p (plist-get row :id))))

(defun pichat-tool-picker--help (row)
  "Return the whole text of ROW for `display-local-help'."
  (let ((details (substring-no-properties (plist-get row :details))))
    (if (string-empty-p details) (plist-get row :label)
      (format "%s: %s" (plist-get row :label) details))))

(defun pichat-tool-picker--print ()
  "Print the rows of the current draft, keeping point on its row."
  (let ((rows (pichat-tool-picker--rows)))
    (setq tabulated-list-entries
          (mapcar (lambda (row)
                    (let ((label (concat (make-string (* 2 (plist-get row :level)) ?\s)
                                         (plist-get row :label))))
                      (list (plist-get row :id)
                            (vector (if (eq (car (plist-get row :id)) 'heading)
                                        (propertize label 'face 'bold)
                                      label)
                                    (plist-get row :details)))))
                  rows)
          pichat-marked-list-selection
          (cl-loop for row in rows
                   when (pichat-tool-picker--marked-p row) collect (plist-get row :id))
          header-line-format
          (substitute-command-keys
           (concat "Tools · \\[pichat-tool-picker-apply] apply"
                   " · \\[pichat-tool-picker-cancel] cancel"
                   " · \\[pichat-tool-picker-refresh] discover again")))
    (pichat-marked-list-print)
    ;; Lines are truncated, so `C-h .' anywhere on a row shows all of it.
    (let ((inhibit-read-only t)
          (help (make-hash-table :test #'equal)))
      (dolist (row rows) (puthash (plist-get row :id) (pichat-tool-picker--help row) help))
      (save-excursion
        (goto-char (point-min))
        (while (not (eobp))
          (when-let* ((text (gethash (tabulated-list-get-id) help)))
            (put-text-property (line-beginning-position) (line-end-position) 'help-echo text))
          (forward-line 1))))))

;;; Selection

(defun pichat-tool-picker--set-rows (ids selected)
  "Select the tools of rows IDS when SELECTED, else deselect them.
Deselecting an extension tool also stops including future tools of its
extension."
  (let ((selection (copy-tree (pichat-tool-picker--selection))))
    (unless selected
      (setq selection (pichat-tool-picker--drop-future
                       selection (cl-loop for id in ids
                                          when (eq (car id) 'extension) collect (cdr id)))))
    (dolist (id ids)
      (when-let* ((key (pcase (car id)
                         ('builtin :builtins) ('extension :extensions)
                         ('mcp :mcp) ('emacs :emacs))))
        (let ((values (plist-get selection key)))
          (setq selection
                (plist-put selection key
                           (cond ((not selected) (cl-remove (cdr id) values :test #'equal))
                                 ((member (cdr id) values) values)
                                 (t (append values (list (cdr id))))))))))
    (pichat-tool-picker--set-selection selection)))

(defun pichat-tool-picker--mark (id selected)
  "Select row ID when SELECTED, else deselect it.
On a heading this selects the eligible tools under it, or deselects all of
them; on \"Include future tools\" it sets that option of its extension.
An unavailable tool can be deselected but not selected."
  (let ((row (or (pichat-tool-picker--row id) (user-error "Move to a tool first"))))
    (pcase id
      (`(heading ,kind . ,group)
       (when (and selected (eq kind 'mcp) (not (plist-get pichat-tool-picker--state :loaded)))
         (user-error "MCP discovery is incomplete"))
       (when (and (not selected) (eq kind 'extension))
         ;; Deselecting the extensions also stops including their future tools.
         (setf (plist-get pichat-tool-picker--state :draft)
               (let ((selection (copy-tree (pichat-tool-picker--selection))))
                 (plist-put selection :all
                            (and group
                                 (remove (car group) (plist-get selection :all)))))))
       (pichat-tool-picker--set-rows
        (plist-get row (if selected :choices :members)) selected))
      (`(future . ,key)
       (unless (eq (and (pichat-tool-picker--future-p key) t) (and selected t))
         (pichat-tool-picker--toggle-future key)))
      (_
       (when (and selected (not (plist-get row :eligible))
                  (not (pichat-tool-picker--checked-p id)))
         (user-error "%s cannot be enabled"
                     (if (eq (car id) 'mcp)
                         (format "MCP tool %s/%s" (cadr id) (cddr id))
                       (format "Tool %s" (cdr id)))))
       (pichat-tool-picker--set-rows (list id) selected)))))

(defun pichat-tool-picker--current ()
  "Return the current list's draft or ask the user to open Tools."
  (or pichat-tool-picker--state
      (user-error "Open Tools from the PiChat launcher first")))

(defun pichat-tool-picker--all ()
  "Select all eligible built-in, extension and MCP tools.
Emacs-defined tools remain explicit per-group or per-tool choices."
  (unless (plist-get pichat-tool-picker--state :loaded) (user-error "MCP discovery is incomplete"))
  (unless (eq 'ready (pichat-tool-discovery-draft-status (plist-get pichat-tool-picker--state :discovery)))
    (user-error "Extension discovery is incomplete"))
  (let ((selection (copy-tree (pichat-tool-picker--selection))))
    (setq selection
          (plist-put selection :mcp
                     (cl-loop for server in (plist-get pichat-tool-picker--state :servers)
                              append (cl-loop for tool in (plist-get server :tools)
                                              when (plist-get tool :eligible)
                                              collect (cons (plist-get server :name)
                                                            (plist-get tool :name))))))
    (setq selection (plist-put selection :builtins
                               (copy-sequence (plist-get pichat-tool-picker--state :baseline))))
    (setq selection (plist-put selection :extensions
                               (cl-loop for tool in (pichat-tool-picker--extension-tools)
                                        when (plist-get tool :eligible)
                                        collect (plist-get tool :name))))
    (pichat-tool-picker--set-selection selection)))

(defun pichat-tool-picker-mark-all ()
  "Select all eligible built-in, extension and MCP tools.
Emacs-defined tools stay as they are; mark their heading to select them."
  (interactive)
  (pichat-tool-picker--current)
  (pichat-tool-picker--all))

(defun pichat-tool-picker-unmark-all ()
  "Deselect all tools, including future tools of extensions."
  (interactive)
  (pichat-tool-picker--current)
  (pichat-tool-picker--set-selection
   (list :builtins nil :mcp nil :extensions nil :emacs nil :all nil)))

(defun pichat-tool-picker-reset ()
  "Reset tool choices to those from the preset."
  (interactive)
  (let* ((state (pichat-tool-picker--current))
         (preset (plist-get state :preset)))
    (setf (plist-get pichat-tool-picker--state :draft)
          (list :builtins (copy-sequence (plist-get state :baseline))
                :mcp (copy-tree (plist-get preset :mcp))
                :extensions (copy-sequence (plist-get preset :extensions))
                :emacs (copy-sequence (plist-get preset :emacs-tools))
                :all (pichat-presets-all-sources preset)))
    ;; The groups' current tools show checked again.
    (pichat-tool-picker--materialize-all)
    (pichat-tool-picker--redisplay)))

(defun pichat-tool-picker-refresh ()
  "Discover tools again without changing the selection.
Newly defined Emacs tools are listed, not selected."
  (interactive)
  (pichat-tool-picker--current)
  (setf (plist-get pichat-tool-picker--state :emacs-catalogue) (pichat-tools-catalogue))
  (pichat-tool-picker--redisplay)
  (pichat-tool-picker--discover t))

;;; Apply and cancel

(defun pichat-tool-picker--take-callback ()
  "Return the pending callback and clear it from this list's draft."
  (when pichat-tool-picker--state
    (prog1 (plist-get pichat-tool-picker--state :callback)
      (setf (plist-get pichat-tool-picker--state :callback) nil))))

(defun pichat-tool-picker--return (selection)
  "Close the list and give SELECTION, or :cancel, to the owner."
  (let ((callback (pichat-tool-picker--take-callback)))
    (pichat-tool-picker--stop-discovery)
    (when (derived-mode-p 'pichat-tool-picker-mode)
      (pichat-view-close (current-buffer) t))
    (when callback (funcall callback selection))))

(defun pichat-tool-picker--killed ()
  "Stop discovery and cancel a list killed without applying or cancelling."
  (let ((callback (pichat-tool-picker--take-callback)))
    (pichat-tool-picker--stop-discovery)
    (when callback
      ;; Reopen the owner's menu only after Emacs has removed this buffer
      ;; from its windows.
      (run-at-time 0 nil callback :cancel))))

(defun pichat-tool-picker-apply ()
  "Apply the tool choices to the launch, restart or job draft."
  (interactive)
  (pichat-tool-picker--current)
  (pichat-tool-picker--materialize-all)
  (let* ((state pichat-tool-picker--state)
         (selection (pichat-tool-picker--selection))
         (snapshot (pichat-tool-selection-resolve (plist-get state :preset) selection)))
    (when (plist-get snapshot :mcp)
      (unless (plist-get state :loaded) (user-error "MCP discovery has not succeeded for this target"))
      (pichat-tool-picker--mcp-access snapshot))
    ;; Future tools are applied as the exact tools discovered now.
    (when (or (plist-get snapshot :extensions) (plist-get snapshot :all)
              (plist-get snapshot :unexpanded))
      (unless (eq 'ready (pichat-tool-discovery-draft-status (plist-get state :discovery)))
        (user-error "Extension discovery has not succeeded for this target"))
      (pichat-tool-selection-check-extensions snapshot (pichat-tool-picker--extension-tools)))
    (pichat-tool-picker--return
     (unless (equal snapshot (pichat-tool-selection-resolve (plist-get state :preset))) selection))))

(defun pichat-tool-picker-cancel ()
  "Discard the tool choices and return to the draft."
  (interactive)
  (pichat-tool-picker--current)
  (pichat-tool-picker--return :cancel))

(defvar pichat-tool-picker-mode-map
  (define-keymap
    "M" #'pichat-tool-picker-mark-all
    "U" #'pichat-tool-picker-unmark-all
    "R" #'pichat-tool-picker-reset
    "r" #'pichat-tool-picker-refresh
    "RET" #'pichat-tool-picker-apply
    "<return>" #'pichat-tool-picker-apply
    "q" #'pichat-tool-picker-cancel
    "C-c C-k" #'pichat-tool-picker-cancel)
  "Keymap for the Tools list.")

(define-derived-mode pichat-tool-picker-mode pichat-marked-list-mode "PiChat Tools"
  "Choose the tools of a launch, restart or job draft.
Marking a heading selects the eligible tools under it.

\\{pichat-tool-picker-mode-map}"
  (setq tabulated-list-format [("Tool" 30 nil) ("Details" 0 nil)]
        pichat-marked-list-markable-p #'consp
        pichat-marked-list-mark-function #'pichat-tool-picker--mark
        revert-buffer-function (lambda (&rest _) (pichat-tool-picker--print)))
  (add-hook 'kill-buffer-hook #'pichat-tool-picker--killed nil t)
  (tabulated-list-init-header))

(defun pichat-tool-picker-discovery-context (preset directory transport executable
                                                   &optional model extensions)
  "Return (RUNTIME-CWD . PROBE-CONTEXT) for discovering tools of PRESET.
DIRECTORY is resolved on TRANSPORT; EXECUTABLE and MODEL qualify the probe,
which also carries the preset's prompt arguments and loads the added
EXTENSIONS (specs, each passed as `-e').  Owners reset their discovery
cache with PROBE-CONTEXT, so menus sharing one cache share results, and a
changed list of extensions invalidates them.  With EXTENSIONS, the context
also names them as :extensions, so a failed install or load fails the
probe.  Signal when discovery is unavailable there.  Start nothing."
  (let* ((cwd (file-name-as-directory (expand-file-name directory)))
         (context (pichat-transport-path-context transport (and (boundp 'pichat-path-mappings) pichat-path-mappings)))
         (runtime-cwd (or (plist-get (pichat-path-resolve-to-runtime cwd context) :path)
                          (user-error "Directory is unavailable to target %s" (pichat-transport-label transport))))
         (probe-context (pichat-tool-discovery-context
                         transport runtime-cwd
                         (or (pichat-transport-pi-executable transport) executable) model)))
    (pichat-rpc--validate-preset-args preset (plist-get probe-context :args))
    (setf (plist-get probe-context :args)
          (append (plist-get probe-context :args)
                  (pichat-rpc-extension-args extensions)
                  (when (plist-get preset :system-prompt)
                    (list "--system-prompt" (plist-get preset :system-prompt)))
                  (when (plist-get preset :append-system-prompt)
                    (list "--append-system-prompt" (plist-get preset :append-system-prompt)))))
    (when extensions
      ;; Their install and load failures then fail the probe.
      (setq probe-context (plist-put probe-context :extensions
                                     (copy-sequence extensions))))
    (cons runtime-cwd probe-context)))


(defconst pichat-tool-picker--keys
  '(:draft :callback :servers :loaded :error :version :cancel :cancel-extension-start)
  "Keys of picker state that change while the list is open.")

(defun pichat-tool-picker--setup (state)
  "Return a new Tools list buffer owning picker STATE, without discovery."
  (let ((buffer (generate-new-buffer (pichat-buffer-name "Tools"))))
    (with-current-buffer buffer
      (pichat-tool-picker-mode)
      ;; With every changing key present, updates keep the plist's identity,
      ;; by which discovery callbacks recognize the list that owns them.
      (setq pichat-tool-picker--state
            (append state (cl-loop for key in pichat-tool-picker--keys
                                   unless (plist-member state key) append (list key nil))))
      ;; A reused ready cache shows included future tools checked at once.
      (pichat-tool-picker--materialize-all)
      (pichat-tool-picker--print))
    buffer))

(defun pichat-tool-picker-open (preset selection directory transport executable callback
                                     &optional model discovery extensions)
  "Open the Tools list for PRESET with the initial tool SELECTION.
If SELECTION is nil, start with the preset's choices.  DIRECTORY is the
host working directory, TRANSPORT identifies the target, and EXECUTABLE
is the Pi command on that target.  CALLBACK receives the tool selection,
nil if unchanged from the preset, or :cancel if discarded.  Optional
MODEL and added EXTENSIONS also apply to discovery, whose results can be
reused from the owner's DISCOVERY draft.  A list already open on the same
DISCOVERY is discarded without calling its callback.  Return the buffer."
  (when (eq (plist-get preset :tools) :default)
    (user-error "Preset %s uses Pi defaults; Tools cannot customize it" (plist-get preset :name)))
  (pcase-let* ((`(,runtime-cwd . ,probe-context)
                (pichat-tool-picker-discovery-context
                 preset directory transport executable model extensions))
               (discovery (or discovery (pichat-tool-discovery-draft-create))))
    (dolist (buffer (buffer-list))
      (when (with-current-buffer buffer
              (and (derived-mode-p 'pichat-tool-picker-mode)
                   (eq discovery (plist-get pichat-tool-picker--state :discovery))
                   (progn (pichat-tool-picker--take-callback) t)))
        (kill-buffer buffer)))
    (pichat-tool-discovery-draft-reset discovery probe-context)
    (let ((buffer (pichat-tool-picker--setup
                   (list :preset preset :baseline (copy-sequence (plist-get preset :tools))
                         :draft (copy-tree (or selection (pichat-tool-selection-resolve preset)))
                         :discovery discovery :transport transport :runtime-cwd runtime-cwd
                         :emacs-catalogue (pichat-tools-catalogue)
                         :executable executable :callback callback))))
      (with-current-buffer buffer (pichat-tool-picker--discover))
      (pichat-view-display buffer 'pichat-tools t))))

(provide 'pichat-tool-picker)
;;; pichat-tool-picker.el ends here
