;;; pichat-job-launch.el --- Captured Pi job launch configuration -*- lexical-binding: t; -*-

;;; Commentary:
;; Resolve existing launch configuration once.  Persist only data, never printed
;; structs or executable Lisp.  Environment/credentials and installed extension
;; code remain live; this is not a reproducible environment or a sandbox.

;;; Code:
(require 'pichat)
(require 'pichat-job-core)

(defun pichat-job-launch--pairs (pairs)
  "Encode string PAIRS as JSON objects."
  (vconcat (mapcar (lambda (pair) (list :from (car pair) :to (cdr pair))) pairs)))

(defun pichat-job-launch--unpairs (pairs)
  "Decode JSON PAIRS without reading Lisp."
  (mapcar (lambda (pair)
            (unless (and (stringp (plist-get pair :from))
                         (stringp (plist-get pair :to)))
              (user-error "Invalid captured path/tool pair"))
            (cons (plist-get pair :from) (plist-get pair :to))) pairs))

(defun pichat-job-launch--strings (values)
  "Return a list of captured string VALUES or reject invalid data."
  (unless (and (vectorp values) (seq-every-p #'stringp values))
    (user-error "Invalid captured argument/tool list"))
  (append values nil))

(defun pichat-job-launch--preset (preset)
  "Encode resolved PRESET."
  (append
   (list :name (symbol-name (plist-get preset :name))
         :description (plist-get preset :description)
         :inherited (if (eq (plist-get preset :tools) :default) t :false)
         :tools (vconcat (unless (eq (plist-get preset :tools) :default)
                           (plist-get preset :tools)))
         :extensions (vconcat (plist-get preset :extensions))
         :system-prompt (plist-get preset :system-prompt)
         :append-system-prompt (plist-get preset :append-system-prompt))
   ;; Omitted when empty: captures predating Emacs-defined selection match.
   (when-let* ((names (plist-get preset :emacs-tools)))
     (list :emacs-tools (vconcat names)))
   ;; Likewise for an MCP baseline.  A preset model is not captured here:
   ;; the job's own :model is authoritative.
   (when-let* ((pairs (plist-get preset :mcp)))
     (list :mcp (pichat-job-launch--pairs pairs)))
   ;; The extensions the preset loads with -e.  The captured command
   ;; already passes them; the decoded snapshot names them so the run's
   ;; startup checks refuse a runtime in which one failed to load.
   (when-let* ((specs (plist-get preset :load-extensions)))
     (list :load-extensions (vconcat specs)))))

(defun pichat-job-launch--optional-strings (values)
  "Decode optional captured string VALUES; older captures omit them."
  (and values (pichat-job-launch--strings values)))

(defun pichat-job-launch--unpreset (preset)
  "Decode captured PRESET.  Registry definitions are not consulted."
  (unless (pichat-job--text-p (plist-get preset :name))
    (user-error "Missing captured preset name"))
  (let ((result
         (list :name (intern (plist-get preset :name))
               :description (plist-get preset :description)
               :tools (if (eq (plist-get preset :inherited) t) :default
                        (pichat-job-launch--strings (plist-get preset :tools)))
               :extensions (pichat-job-launch--strings (plist-get preset :extensions))
               :system-prompt (plist-get preset :system-prompt)
               :append-system-prompt (plist-get preset :append-system-prompt)))
        (emacs (pichat-job-launch--optional-strings (plist-get preset :emacs-tools)))
        (mcp (and (plist-get preset :mcp)
                  (pichat-job-launch--unpairs (plist-get preset :mcp))))
        (load (pichat-job-launch--optional-strings
               (plist-get preset :load-extensions))))
    (setq result (append result
                         (when emacs (list :emacs-tools emacs))
                         (when mcp (list :mcp mcp))
                         (when load (list :load-extensions load))))
    (pichat-presets-validate-snapshot result)
    result))

(defun pichat-job-launch--check-extensions (preset command)
  "Signal unless captured COMMAND loads every extension of PRESET with -e.
The run's startup checks only watch the extensions the snapshot names, so
a command without them would start without what the preset loads."
  (when-let* ((extensions (pichat-presets-load-extensions preset)))
    (let ((args (pichat-rpc-extension-args extensions)))
      (unless (cl-loop for tail on command
                       thereis (equal args (seq-take tail (length args))))
        (user-error "Captured job command does not load the extensions of its preset")))))

(defun pichat-job-launch--tools (tools)
  "Encode resolved TOOLS."
  (when tools
    (append (list :builtins (vconcat (plist-get tools :builtins))
                  :mcp (pichat-job-launch--pairs (plist-get tools :mcp))
                  :extensions (vconcat (plist-get tools :extensions)))
            (when-let* ((names (plist-get tools :emacs)))
              (list :emacs (vconcat names))))))

(defun pichat-job-launch--untools (preset tools)
  "Decode TOOLS and validate against captured PRESET."
  (pichat-tool-selection-resolve
   preset (when tools
            (list :builtins (pichat-job-launch--strings (plist-get tools :builtins))
                  :mcp (pichat-job-launch--unpairs (plist-get tools :mcp))
                  :extensions (pichat-job-launch--strings (plist-get tools :extensions))
                  :emacs (pichat-job-launch--optional-strings (plist-get tools :emacs))))))

(defun pichat-job-launch--transport (transport)
  "Encode captured TRANSPORT, preserving private execution context."
  (let ((remote-path (pichat-transport-remote-path transport)))
    (unless (cl-every (lambda (entry) (or (stringp entry)
                                         (eq entry 'tramp-own-remote-path))) remote-path)
      (user-error "Job target has unsupported remote-path entries"))
    (list :id (format "%s" (pichat-transport-id transport))
          :kind (symbol-name (pichat-transport-kind transport))
          :label (pichat-transport-label transport)
          :prefix (pichat-transport-tramp-prefix transport)
          :executable (pichat-transport-pi-executable transport)
          :args (vconcat (pichat-transport-pi-args transport))
          :remote-path (vconcat (mapcar (lambda (entry)
                                         (if (stringp entry) (list :path entry)
                                           '(:own t))) remote-path))
          :home (pichat-transport-runtime-home-value transport)
          :mappings (pichat-job-launch--pairs (pichat-transport-mappings transport)))))

(defun pichat-job-launch--untransport (data)
  "Decode captured transport DATA, never resolving a changed target registry."
  (unless (and (pichat-job--text-p (plist-get data :id))
               (member (plist-get data :kind) '("local" "ssh"))
               (or (equal (plist-get data :kind) "local")
                   (and (stringp (plist-get data :prefix))
                        (file-remote-p (plist-get data :prefix)))))
    (user-error "Invalid captured job target"))
  (pichat-transport-restore
   :id (plist-get data :id) :kind (intern (plist-get data :kind))
   :label (plist-get data :label) :tramp-prefix (plist-get data :prefix)
   :pi-executable (plist-get data :executable)
   :pi-args (pichat-job-launch--strings (plist-get data :args))
   :remote-path (mapcar (lambda (entry)
                         (cond ((eq (plist-get entry :own) t) 'tramp-own-remote-path)
                               ((stringp (plist-get entry :path)) (plist-get entry :path))
                               (t (user-error "Invalid remote search path"))))
                       (plist-get data :remote-path))
   :runtime-home (plist-get data :home)
   :mappings (pichat-job-launch--unpairs (plist-get data :mappings))))

(defun pichat-job-launch-capture (title instructions directory profile)
  "Return a job spec without starting or selecting a runtime.
TITLE names the job, and INSTRUCTIONS are the prompt it sends.
DIRECTORY is the host working directory.  PROFILE supplies the launch
settings, including an optional startup thinking level.  It must select
a model, not an existing Pi session.  Complete command wrappers are not
supported."
  (when pichat-rpc-command
    (user-error "Jobs require structured Pi launch settings, not a complete wrapper"))
  (let* ((profile (pichat-normalize-launch-profile
                   (append '(:reuse new :persistence persistent) profile)))
         (model (plist-get profile :model))
         (thinking (plist-get profile :thinking)))
    (unless (stringp model)
      (user-error "Choose a concrete model before saving or running a job"))
    (when (plist-get profile :conversation)
      (user-error "Jobs always start a fresh independent Pi session"))
    (let* ((directory (file-name-as-directory (expand-file-name directory)))
           (session (pichat-prepare-session
                     directory nil
                     (list :preset (plist-get profile :preset)
                           :tools (plist-get profile :tools) :model model
                           :thinking thinking
                           :target (unless (eq (plist-get profile :target) 'inferred)
                                     (plist-get profile :target)))))
           (transport (pichat-session-transport session))
           (context (pichat-session-path-context session))
           (command (pichat-rpc-build-command session))
           (runtime-cwd (pichat-session-runtime-cwd session)))
      (dolist (arg command)
        (when (or (member arg '("--no-session" "--continue" "-c" "--resume" "-r"))
                  (string-match-p "\\`--session\\(?:=\\|\\'\\)" arg))
          (user-error "Jobs cannot disable storage or load an existing conversation")))
      (pichat-job--copy
       (pichat-job--validate-spec
        (list :title title :instructions instructions :directory directory
              :configuration
              (append (list :version 1 :command (vconcat command) :model model)
                      (when thinking (list :thinking thinking))
                      (list
                       :preset (pichat-job-launch--preset (pichat-session-preset-spec session))
                       :tools (pichat-job-launch--tools (pichat-session-tool-selection session))
                       :transport (pichat-job-launch--transport transport)
                       :runtime-directory runtime-cwd
                       :mappings (pichat-job-launch--pairs (pichat-path-context-mappings context))
                       :strict (if (pichat-path-context-strict-p context) t :false)))))))))

(defun pichat-job-launch-capture-global (title instructions root profile)
  "Capture TITLE, INSTRUCTIONS and local PROFILE for a global job.
Use the agent ROOT to resolve settings, not as the run's directory."
  (unless (eq (plist-get profile :target) 'local)
    (user-error "Global jobs require a local target"))
  (let* ((spec (pichat-job-launch-capture title instructions root profile))
         (config (plist-get spec :configuration)))
    (unless (equal (plist-get config :runtime-directory) (plist-get spec :directory))
      (user-error "Global jobs cannot use a mapped working directory"))
    (setf (plist-get spec :directory) nil
          (plist-get config :runtime-directory) nil
          (plist-get spec :configuration) (plist-put config :portable t))
    spec))

(defun pichat-job-launch-project-error (spec)
  "Return a reason to refuse portable SPEC before dispatch, or nil."
  (when (plist-get (plist-get spec :configuration) :portable)
    (condition-case err
        (progn (pichat-job-launch-prepare spec) nil)
      (error (error-message-string err)))))

(defun pichat-job-launch-prepare (spec)
  "Prepare a runtime from job SPEC without starting it or changing focus.
Return (SESSION COMMAND) using the job's stored settings, not the current
preset or target definitions."
  (pichat-job--validate-spec spec)
  (when (plist-get (plist-get spec :configuration) :mode)
    (user-error "Existing-conversation evidence is not an independent launch configuration"))
  (let* ((config (plist-get spec :configuration))
         (transport (pichat-job-launch--untransport (plist-get config :transport)))
         (preset (pichat-job-launch--unpreset (plist-get config :preset)))
         (tools (pichat-job-launch--untools preset (plist-get config :tools)))
         (directory (plist-get spec :directory))
         (runtime-directory (plist-get config :runtime-directory))
         (command (pichat-job-launch--strings (plist-get config :command)))
         (thinking (when (plist-member config :thinking)
                     (or (pichat-session-normalize-thinking-level
                          (plist-get config :thinking))
                         (user-error "Missing captured job thinking level")))))
    (unless (and (eql (plist-get config :version) 1)
                 (pichat-job--text-p runtime-directory)
                 (file-name-absolute-p runtime-directory)
                 (not (file-remote-p runtime-directory)) command)
      (user-error "Invalid captured job launch configuration"))
    (when (plist-get config :portable)
      (when-let* ((missing (pichat-tool-selection-emacs-unavailable
                            tools (pichat-rpc-bridge-p transport))))
        (user-error "Unavailable job tools: %s" (string-join missing ", ")))
      (unless (and (equal directory runtime-directory)
                   (equal (plist-get spec :project) (pichat-job-project directory))
                   (eq (pichat-transport-kind transport) 'local))
        (user-error "Project changed. Start the job again")))
    (pichat-job-launch--check-extensions preset command)
    (when (and thinking (not (equal (last command 2) (list "--thinking" thinking))))
      (user-error "Captured job command does not end with its thinking level"))
    (let* ((scope (pichat-scope-for-directory directory nil transport))
           (session (pichat-session-make
                     :cwd directory :emacs-cwd directory :runtime-cwd runtime-directory
                     :owner-directory directory :transport transport
                     :path-context (pichat-path-context-restore
                                    (pichat-transport-id transport)
                                    (pichat-job-launch--unpairs (plist-get config :mappings))
                                    (eq (plist-get config :strict) t))
                     :persistence 'persistent :startup-model (plist-get config :model)
                     :startup-thinking thinking
                     :preset-spec preset :tool-selection tools
                     :scope-key (nth 0 scope) :scope-label (nth 2 scope)
                     :owner-scope-key (nth 0 scope) :owner-scope-label (nth 2 scope))))
      (list session command))))

(provide 'pichat-job-launch)
;;; pichat-job-launch.el ends here
