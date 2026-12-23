;;; pichat-rpc.el --- Pi JSONL RPC client -*- lexical-binding: t; -*-

;;; Commentary:

;; Strict LF-delimited JSONL client for `pi --mode rpc'.  This module owns
;; process startup, request/response correlation, and raw event normalization.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'subr-x)
(require 'pichat-session)
(require 'pichat-presets)
(require 'pichat-tool-selection)
(require 'pichat-events)
(require 'pichat-hooks)
(require 'pichat-path)
(require 'pichat-transport)
(require 'pichat-pi-environment)
(require 'pichat-chat-diagnostics)
(require 'pichat-chat-notices)

(defconst pichat-rpc-job-authoring-skill
  (expand-file-name "skills/pichat-jobs/SKILL.md"
                    (file-name-directory (or load-file-name buffer-file-name)))
  "Bundled authoring skill, injected only at actual structured startup.")

(define-error 'pichat-rpc-invalid-record "Invalid Pi RPC record")

(defcustom pichat-pi-executable "pi"
  "Pi executable used when `pichat-rpc-command' is nil."
  :type 'string
  :group 'pichat)

(defcustom pichat-pi-default-args '("--mode" "rpc")
  "Default arguments for starting Pi RPC."
  :type '(repeat string)
  :group 'pichat)

(defcustom pichat-default-model nil
  "Default Pi model passed to plain Pi RPC processes at startup.
The value is passed as the argument to `--model'.  A provider-qualified value,
such as `anthropic/claude-sonnet-4-5', avoids ambiguous model matches.

This setting is ignored when `pichat-rpc-command' is non-nil because that
variable supplies the complete process command.  A later `--model' in
`pichat-pi-extra-args' takes precedence according to Pi's argument parsing.
It is also not passed to a runtime that restores a saved session's model,
such as a job run's Continue in chat, since `--model' would replace that model."
  :type '(choice (const :tag "Use Pi's configured default" nil)
                 (string :tag "Provider/model"))
  :group 'pichat)

(defcustom pichat-pi-session-dir nil
  "Optional Pi session directory."
  :type '(choice (const :tag "Default" nil) directory)
  :group 'pichat)

(defcustom pichat-pi-extra-args nil
  "Additional arguments passed to Pi after `pichat-pi-default-args'."
  :type '(repeat string)
  :group 'pichat)

(defconst pichat-rpc-bundled-bridge
  (expand-file-name "bridge/pichat-bridge.ts"
                    (file-name-directory (or load-file-name buffer-file-name)))
  "Bundled PiChat bridge, loaded automatically when Emacs tools are selected.")

(defvar pichat-rpc-command)

(defun pichat-rpc--bridge-configured-p ()
  "Return non-nil if configured Pi arguments load a PiChat bridge."
  (cl-some (lambda (arg) (and (stringp arg) (string-match-p "pichat-bridge" arg)))
           (append pichat-rpc-command pichat-pi-default-args
                   (bound-and-true-p pichat-pi-extra-args))))

(defun pichat-rpc-bridge-file (transport &optional snapshot)
  "Return the bridge file to load for TRANSPORT and tool SNAPSHOT, or nil.
`pichat-bridge-extension-file' always wins.  Otherwise the bundled bridge is
loaded when SNAPSHOT selects Emacs-defined tools and no configured Pi
argument already loads one.  The bridge is local-only."
  (unless (and transport (eq (pichat-transport-kind transport) 'ssh))
    (or (bound-and-true-p pichat-bridge-extension-file)
        (and (plist-get snapshot :emacs)
             (not (pichat-rpc--bridge-configured-p))
             (file-exists-p pichat-rpc-bundled-bridge)
             pichat-rpc-bundled-bridge))))

(defun pichat-rpc-bridge-p (transport)
  "Return non-nil if a runtime on TRANSPORT can load the PiChat bridge."
  (and (not (and transport (eq (pichat-transport-kind transport) 'ssh)))
       (or (pichat-rpc-bridge-file transport '(:emacs t))
           (pichat-rpc--bridge-configured-p))
       t))

(defcustom pichat-bridge-extension-file nil
  "Optional path to the PiChat bridge extension loaded with `-e'."
  :type '(choice (const :tag "Disabled" nil) file)
  :group 'pichat)

(defcustom pichat-rpc-command nil
  "Complete argv list used to start Pi RPC.
When non-nil, this overrides `pichat-pi-executable' and related Pi argument
customizations.  This is a legacy hook for Docker and custom local wrappers;
use `pichat-targets' for SSH/TRAMP runtimes.

Example value:
  docker run --rm -i -v HOST:CONTAINER -w /workspace IMAGE pi --mode rpc.

Do not allocate a TTY for JSONL transports."
  :type '(choice (const :tag "Build from Pi settings" nil)
                 (repeat string))
  :group 'pichat)

(defvar pichat-rpc-operation-token nil
  "Token of the restart operation that owns the RPC calls being sent.
While a runtime restarts, `pichat-rpc-send' refuses input unless this is
bound to the token of the runtime's restart operation.  Bind it with
`let' around the calls; never set it globally.")

(defun pichat-rpc-command-intent (command)
  "Classify COMMAND for pending continuation intent; unknowns invalidate.
This does not grant permission to bypass a runtime's input guard."
  (cond
   ((member command '("get_state" "get_entries" "get_messages" "get_session_stats"
                      "get_available_models" "get_commands" "get_tree"
                      "get_last_assistant_text" "get_fork_messages")) 'inspection)
   ((member command '("set_session_name" "set_model" "cycle_model")) 'pending-setting)
   (t 'input)))

(defun pichat-rpc-require-operation-ownership (session &optional command)
  "Signal a `user-error' unless the caller may send COMMAND to SESSION now.
SESSION's input guard decides first.  While SESSION restarts, only calls
made with `pichat-rpc-operation-token' bound to the restart's token may
send.  COMMAND, an RPC command name, lets the guard tell inspection from
input; input commands also count as user input for SESSION."
  (when-let* ((guard (pichat-session-input-guard session)))
    (funcall guard command))
  (when-let* ((operation (pichat-session-restart-operation session)))
    (unless (and (plist-get operation :token)
                 (eq pichat-rpc-operation-token (plist-get operation :token)))
      (user-error "PiChat runtime is restarting. RPC input is temporarily unavailable")))
  (when (and (stringp command)
             (not (eq (pichat-rpc-command-intent command) 'inspection)))
    ;; Record submitted-input intent even if Pi later rejects or handles it.
    ;; Renaming/model selection remains observable but does not consume intent.
    (when (eq (pichat-rpc-command-intent command) 'input)
      (cl-incf (pichat-session-input-generation session)))
    (pichat-emit session 'rpc-input-sending :command command)))

(defcustom pichat-rpc-request-timeout nil
  "Optional timeout in seconds for Pi RPC command responses.
When nil or zero, requests do not time out.  Timed-out requests are removed
from the pending table and dispatch their error callback, or emit an error
event when no error callback was supplied."
  :type '(choice (const :tag "No timeout" nil)
                 (number :tag "Seconds" :match-alternatives
                         ((lambda (v) (and (numberp v) (>= v 0))))))
  :group 'pichat)

(defcustom pichat-rpc-remote-startup-delay 0.75
  "Maximum grace period before sending queued RPC input to a new SSH process.
The shared-shell TRAMP process handler can return just before the remote `exec'
is consuming stdin.  Any earlier process output releases the queue immediately.
Zero adds no grace period."
  :type '(number :tag "Seconds" :match-alternatives
                 ((lambda (v) (and (numberp v) (>= v 0)))))
  :group 'pichat)

(defcustom pichat-rpc-event-log-limit 500
  "Maximum number of recent bounded raw Pi event snapshots per session.
Nil disables this user count limit, not the independent safety ceiling of
512 snapshots (32 MiB string bytes plus bounded structural/marker overhead).
Consumers still receive the complete event, not the diagnostic snapshot."
  :type '(choice (const :tag "Safety ceiling only" nil)
                 (integer :tag "Positive event count" :value 1
                          :match-alternatives
                          ((lambda (v) (and (integerp v) (> v 0))))))
  :group 'pichat)

(defconst pichat-rpc--event-map
  '(("agent_start" . agent-start)
    ("agent_end" . agent-end)
    ("agent_settled" . agent-settled)
    ("turn_start" . turn-start)
    ("turn_end" . turn-end)
    ("message_start" . message-start)
    ("message_update" . message-update)
    ("message_end" . message-end)
    ("tool_execution_start" . tool-start)
    ("tool_execution_update" . tool-update)
    ("tool_execution_end" . tool-end)
    ("queue_update" . queue-update)
    ("compaction_start" . compaction-start)
    ("compaction_end" . compaction-end)
    ("auto_retry_start" . retry-start)
    ("auto_retry_end" . retry-end)
    ("extension_ui_request" . extension-ui-request)
    ("extension_error" . extension-error))
  "Mapping from Pi RPC event type strings to PiChat event symbols.")

(defun pichat-rpc-validate-preset-args (preset args)
  "Reject conflicting generic Pi ARGS for configured PRESET."
  (when (pichat-presets-overrides-p preset)
    (let ((tools (plist-get preset :tools)))
      (dolist (arg args)
        (when (or (and (not (eq tools :default))
                       (or (member arg '("--tools" "-t" "--no-tools" "-nt"
                                         "--no-builtin-tools" "-nbt"
                                         "--exclude-tools" "-xt" "--no-mcp"))
                           (string-prefix-p "--tools=" arg)
                           (string-prefix-p "--exclude-tools=" arg)))
                  (and (plist-get preset :system-prompt)
                       (string-prefix-p "--system-prompt" arg))
                  (and (plist-get preset :append-system-prompt)
                       (string-prefix-p "--append-system-prompt" arg)))
          (user-error "Pi arguments conflict with preset %s: %s"
                      (plist-get preset :name) arg))))))

(defun pichat-rpc-session-extensions (session)
  "Return the extensions SESSION loads with -e, in order.
Those of its preset snapshot come first, then its added extensions."
  (pichat-presets-load-extensions (pichat-session-preset-spec session)
                                  (pichat-session-extensions session)))

(defun pichat-rpc-process-extensions (session process)
  "Return the extensions started in PROCESS, not SESSION's restart baseline."
  (if-let* ((process process)
            (entry (plist-member (process-plist process) 'pichat-loaded-extensions)))
      (cadr entry)
    (pichat-rpc-session-extensions session)))

(defun pichat-rpc-extension-args (extensions)
  "Return Pi arguments loading added EXTENSIONS, a list of specs, in order."
  (mapcan (lambda (spec) (list "-e" spec)) extensions))

(defun pichat-rpc-extension-failure (stderr extensions)
  "Return the line of Pi STDERR that refuses added EXTENSIONS, or nil.
Without EXTENSIONS, nil: stderr keeps its earlier, informational role.
With them, Pi reported a failure when a line says that one of these specs
failed to install (Pi then starts without it; a missing local path makes
Pi exit instead) or that any extension failed to load, for example on a
tool name conflict.  Such a runtime might lack a protection the user chose
to load, so callers refuse it."
  (when (and extensions (stringp stderr))
    (seq-some
     (lambda (line)
       (let ((line (string-trim line)))
         (when (or (string-match-p "Failed to load extension \"" line)
                   (seq-some (lambda (spec)
                               (string-search
                                (format "Extension package \"%s\": failed to install"
                                        spec)
                                line))
                             extensions))
           (truncate-string-to-width line 500 nil nil "…"))))
     (split-string stderr "\n" t))))

(defun pichat-rpc-extension-failure-message (failure)
  "Return the message refusing a runtime or probe for Pi's FAILURE line."
  (format "Added extension failed, so PiChat refused to use Pi: %s" failure))

(defun pichat-rpc-validate-extensions (extensions)
  "Return a copy of added EXTENSIONS, or signal unless they are valid.
EXTENSIONS is a list of distinct `pichat-presets-extension-spec-p' specs."
  (unless (and (proper-list-p extensions)
               (cl-every #'pichat-presets-extension-spec-p extensions)
               (= (length extensions)
                  (length (delete-dups (copy-sequence extensions)))))
    (user-error "Invalid or duplicate PiChat extensions: %S" extensions))
  (copy-sequence extensions))

(defun pichat-rpc-normalize-launch-options (&optional launch-options)
  "Return validated low-level LAUNCH-OPTIONS.
Supported keys include `:persistence', `:preset-spec', `:tools', an exact
`:model' reference, an exact `:thinking' level and added `:extensions' (specs
passed as `-e').  Complete local commands cannot safely be amended."
  (when (plist-member launch-options :execution)
    (user-error "Obsolete :execution option. Select a PiChat :preset instead"))
  (let ((persistence (or (plist-get launch-options :persistence) 'persistent))
        (preset (plist-get launch-options :preset-spec))
        (model (plist-get launch-options :model))
        (thinking (pichat-session-normalize-thinking-level
                   (plist-get launch-options :thinking)))
        (preset-args (plist-get launch-options :preset-args))
        (extensions (pichat-rpc-validate-extensions
                     (plist-get launch-options :extensions)))
        (structured-p (plist-get launch-options :structured-transport)))
    (unless (memq persistence '(persistent ephemeral))
      (user-error "Invalid PiChat persistence: %S" persistence))
    (when (and preset (not (and (listp preset) (symbolp (plist-get preset :name)))))
      (user-error "Invalid PiChat preset snapshot: %S" preset))
    (pichat-rpc-validate-preset-args preset preset-args)
    (when preset (pichat-tool-selection-resolve preset (plist-get launch-options :tools)))
    (unless (or (null model)
                (and (stringp model) (not (string-blank-p model))))
      (user-error "Invalid PiChat startup model: %S" model))
    (when (and (eq persistence 'ephemeral) pichat-rpc-command
               (not structured-p))
      (user-error
       "Ephemeral PiChat runtimes are not yet supported with `pichat-rpc-command'"))
    (when (and model pichat-rpc-command (not structured-p))
      (user-error
       "Run-local PiChat models are not yet supported with `pichat-rpc-command'"))
    (when (and thinking pichat-rpc-command (not structured-p))
      (user-error
       "Run-local PiChat thinking levels are not yet supported with `pichat-rpc-command'"))
    ;; A complete command would silently start without them.
    (when (and (or extensions (pichat-presets-load-extensions preset))
               pichat-rpc-command (not structured-p))
      (user-error
       "Added PiChat extensions cannot be loaded through `pichat-rpc-command'"))
    (when (and (pichat-presets-overrides-p preset) pichat-rpc-command
               (not structured-p))
      (user-error
       "Configured PiChat presets require a structured Pi command. Choose standard for this wrapper"))
    (append (list :persistence persistence :preset-spec preset :model model)
            (when thinking (list :thinking thinking))
            (when extensions (list :extensions extensions)))))

(defun pichat-rpc-build-command (&optional session)
  "Return argv list for starting Pi RPC for optional SESSION.
The session snapshot controls `--no-session', preset flags, the model, the
thinking level and the added extensions (one `-e' each, passed unchanged,
also to SSH targets)."
  (let* ((persistence (if session
                          (pichat-session-persistence session)
                        'persistent))
         (preset (and session (pichat-session-preset-spec session)))
         (tool-snapshot (and preset
                             (or (pichat-session-tool-selection session)
                                 (pichat-tool-selection-resolve preset))))
         (startup-model (and session (pichat-session-startup-model session)))
         (startup-thinking (and session (pichat-session-startup-thinking session)))
         (extensions (and session (pichat-rpc-session-extensions session)))
         (transport (and session (pichat-session-transport session)))
         (remote-p (and transport
                        (eq (pichat-transport-kind transport) 'ssh)))
         (executable (or (and transport
                              (pichat-transport-pi-executable transport))
                         pichat-pi-executable)))
    (pichat-rpc-normalize-launch-options
     (list :persistence persistence :preset-spec preset :model startup-model
           :thinking startup-thinking
           :extensions extensions
           :preset-args (append pichat-pi-default-args
                                (and transport (pichat-transport-pi-args transport))
                                (unless remote-p pichat-pi-extra-args))
           :structured-transport remote-p))
    (or (and (not remote-p) pichat-rpc-command)
        (append (list executable)
                pichat-pi-default-args
                (and transport (pichat-transport-pi-args transport))
                ;; A runtime that restores a saved session's model must not
                ;; pass a default: Pi's `--model' outranks the saved model.
                (when (and (not remote-p)
                           (not startup-model)
                           (not (and session
                                     (pichat-session-restore-saved-model session)))
                           (stringp pichat-default-model)
                           (not (string-blank-p pichat-default-model)))
                  (list "--model" pichat-default-model))
                (when (and (not remote-p) pichat-pi-session-dir)
                  (list "--session-dir" pichat-pi-session-dir))
                (when-let* ((bridge (pichat-rpc-bridge-file transport tool-snapshot)))
                  (list "-e" bridge))
                (pichat-rpc-extension-args extensions)
                (when (eq persistence 'ephemeral)
                  (list "--no-session"))
                (unless remote-p pichat-pi-extra-args)
                (pichat-tool-selection-args tool-snapshot)
                (when (plist-get preset :system-prompt)
                  (list "--system-prompt" (plist-get preset :system-prompt)))
                (when (plist-get preset :append-system-prompt)
                  (list "--append-system-prompt"
                        (plist-get preset :append-system-prompt)))
                ;; The per-run selection must override any generic model in
                ;; `pichat-pi-extra-args' without changing that customization.
                (when startup-model
                  (list "--model" startup-model))
                (when startup-thinking
                  (list "--thinking" startup-thinking))))))

(defun pichat-rpc--json-encode (object)
  "Encode OBJECT as compact JSON."
  (json-serialize object :false-object :json-false :null-object nil))

(defun pichat-rpc--json-decode (string)
  "Decode JSON STRING into plists/lists."
  (json-parse-string string
                     :object-type 'plist
                     :array-type 'list
                     :null-object nil
                     :false-object nil))

(defun pichat-rpc--next-id (session)
  "Return next request id for SESSION."
  (let ((n (1+ (or (pichat-session-rpc-seq session) 0))))
    (setf (pichat-session-rpc-seq session) n)
    (format "pichat-%d" n)))

(defun pichat-rpc--mark-ready (session process)
  "Mark PROCESS ready for SESSION and flush queued JSONL in order."
  (when (and (pichat-rpc--current-process-p session process)
             (process-live-p process)
             (not (pichat-session-rpc-ready-p session)))
    (when (timerp (pichat-session-rpc-ready-timer session))
      (cancel-timer (pichat-session-rpc-ready-timer session)))
    (let ((queue (nreverse (pichat-session-rpc-send-queue session))))
      (setf (pichat-session-rpc-ready-p session) t
            (pichat-session-rpc-ready-timer session) nil
            (pichat-session-rpc-send-queue session) nil)
      (dolist (line queue)
        (process-send-string process line)))))

(defun pichat-rpc--remote-ready-timeout (session process)
  "Release SESSION's startup queue for still-current remote PROCESS."
  (pichat-rpc--mark-ready session process))

(defun pichat-rpc--retire-process-state (session)
  "Retire RPC state belonging to SESSION's previous process lifetime.
Do not dispatch callbacks into a replacement process."
  (when (timerp (pichat-session-rpc-ready-timer session))
    (cancel-timer (pichat-session-rpc-ready-timer session)))
  (maphash (lambda (_id pending) (pichat-rpc--cancel-pending-timer pending))
           (pichat-session-pending-responses session))
  (clrhash (pichat-session-pending-responses session))
  (setf (pichat-session-rpc-receive-buffer session) nil
        (pichat-session-rpc-ready-timer session) nil
        (pichat-session-rpc-send-queue session) nil))

(defun pichat-rpc--current-process-p (session process)
  "Return non-nil if PROCESS belongs to SESSION's current process lifetime."
  (and (eq process (pichat-session-process session))
       (let ((generation (process-get process 'pichat-process-generation)))
         (or (null generation) ; Older unit fixtures have no generation token.
             (eql generation (pichat-session-process-generation session))))))

(defvar pichat-rpc-internal-request nil
  "Non-nil while sending owned startup-control requests.
Bind it with `let' around the calls that verify a starting runtime's
tools.  Such requests are sent before the runtime accepts conversation
input and are never queued behind it.")

(declare-function pichat-mcp-launch-command "pichat-mcp-launch" (session argv &optional current-p))
(declare-function pichat-mcp-launch-startup-extensions "pichat-mcp-launch" (snapshot argv))
(declare-function pichat-tool-runtime-prepare "pichat-tool-runtime" (session names &optional skill-file))
(declare-function pichat-tool-runtime-begin "pichat-tool-runtime" (session &optional callback))
(declare-function pichat-tool-runtime-dispose "pichat-tool-runtime" (session))
(declare-function pichat-bridge-transport-dispatch "pichat-bridge-transport"
                  (session raw &optional definitions-only))

(cl-defun pichat-rpc-start (session &optional validated-command (startup-tools nil tools-p)
                                    (startup-extensions nil extensions-p))
  "Start the Pi RPC process for SESSION and return SESSION.
VALIDATED-COMMAND is an optional detached argv prepared before a restart;
ordinary launches continue to build the command from SESSION.  STARTUP-TOOLS,
when supplied, is the replacement's resolved Tools snapshot (not the previous
committed configuration).  STARTUP-EXTENSIONS, when supplied, is the full
list of extensions in the replacement argv, including preset extensions.
A local startup failure retains a diagnostic."
  (when (and (pichat-session-process session)
             (process-live-p (pichat-session-process session)))
    (user-error "Cannot start another Pi process in a live runtime"))
  ;; Startup is synchronous; callers such as Jobs and restart defer rather
  ;; than waiting inside another acquisition on the same SSH connection.
  (when (pichat-transport-busy-p (pichat-session-transport session))
    (user-error "SSH connection is busy. Defer Pi startup"))
  (when (pichat-session-rpc-startup-control session)
    (pichat-tool-runtime-dispose session))
  (pichat-rpc--retire-process-state session)
  (require 'pichat-mcp-launch)
  (let* ((argv (or validated-command
                   (pichat-mcp-launch-command session (pichat-rpc-build-command session))))
         (program (car argv))
         (args (cdr argv))
         (transport (pichat-session-transport session))
         (startup-operation (pichat-session-restart-operation session))
         (skill (when (and (or validated-command
                              (not pichat-rpc-command)
                              (eq (pichat-transport-kind transport) 'ssh))
                          (not (seq-some (lambda (arg) (member arg '("--no-skills" "-ns"))) argv)))
                  pichat-rpc-job-authoring-skill))
         (tool-selection (if tools-p startup-tools
                           (or (pichat-session-tool-selection session)
                               (when (pichat-session-preset-spec session)
                                 (pichat-tool-selection-resolve (pichat-session-preset-spec session))))))
         (tool-names (pichat-mcp-launch-startup-extensions tool-selection argv))
         (extensions (if extensions-p startup-extensions
                       (pichat-rpc-session-extensions session)))
         (runtime-cwd (or (pichat-session-runtime-cwd session)
                          (pichat-session-cwd session)
                          default-directory))
         buffer stderr-buffer process early-output early-exit
         (early-size 0) (acquiring (eq (pichat-transport-kind transport) 'ssh)))
    (setf (pichat-session-stop-requested-p session) nil
          (pichat-session-rpc-command session) argv
          (pichat-session-rpc-ready-p session)
          (not (eq (pichat-transport-kind transport) 'ssh))
          (pichat-session-rpc-send-queue session) nil
          (pichat-session-rpc-ready-timer session) nil
          (pichat-session-state session) 'starting)
    (condition-case condition
        (progn
          (unless (and (stringp program) (not (string-empty-p program)))
            (signal 'file-error '("Empty Pi RPC command")))
          (when (and skill (not (file-readable-p skill)))
            (error "Bundled PiChat job-authoring skill is unreadable: %s" skill))
          ;; Unavailable Emacs-defined tools are skipped; say so once for
          ;; interactive starts, but stay quiet for background job runs.
          (unless non-essential
            (when-let* ((note (pichat-tool-selection-emacs-note
                               tool-selection (pichat-rpc-bridge-p transport))))
              (message "PiChat: %s" note)))
          ;; Added extensions also use the startup barrier: it holds input
          ;; until Pi's stderr shows they loaded (see `pichat-tool-runtime').
          (when (or tool-names extensions (plist-get tool-selection :mcp)
                    (eq (pichat-transport-kind transport) 'ssh))
            (require 'pichat-tool-runtime)
            (let ((path (if skill
                            (pichat-tool-runtime-prepare session tool-names skill)
                          (pichat-tool-runtime-prepare session tool-names))))
              ;; Indirect MCP tools must register, not be enabled as direct tools.
              (when-let* ((mcp (plist-get tool-selection :names)))
                (setf (plist-get (pichat-session-rpc-startup-control session) :mcp)
                      (copy-sequence mcp)))
              ;; Stop or restart cancellation can run while TRAMP acquires
              ;; the assets.  A retired attempt must not spawn a writer.
              (when (and acquiring
                         (or (pichat-session-stop-requested-p session)
                             (not (eq startup-operation
                                      (pichat-session-restart-operation session)))))
                (pichat-tool-runtime-dispose session)
                (cl-return-from pichat-rpc-start session))
              (when skill
                (setq skill (plist-get (plist-get (pichat-session-rpc-startup-control session) :helper) :skill))
                (unless (and (stringp skill) (not (string-empty-p skill)))
                  (error "Startup asset acquisition did not supply a job-authoring skill path")))
              (setq argv (append argv (list "--extension" path))
                    args (cdr argv))
              (setf (pichat-session-rpc-command session) argv)))
          (when skill
            (setq argv (append argv (list "--skill" skill)) args (cdr argv))
            (setf (pichat-session-rpc-command session) argv))
          (setq buffer (generate-new-buffer " *pichat-rpc*")
                stderr-buffer (generate-new-buffer " *pichat-rpc-stderr*"))
          (let* ((process-environment (pichat-pi-process-environment))
                 (proc (setq process
                             (pichat-transport-make-process
                              transport runtime-cwd
                              :name "pichat-rpc"
                              :buffer buffer
                              :stderr stderr-buffer
                              :command argv
                              :filter (if acquiring
                                          (lambda (child chunk)
                                            (if acquiring
                                                (when (<= (cl-incf early-size (string-bytes chunk))
                                                          (* 1024 1024))
                                                  (push (cons child chunk) early-output))
                                              (pichat-rpc--process-filter child chunk)))
                                        #'pichat-rpc--process-filter)
                              :sentinel (if acquiring
                                            (lambda (child event)
                                              (if acquiring
                                                  (unless (process-live-p child)
                                                    (setq early-exit (cons child event)))
                                                (pichat-rpc--process-sentinel child event)))
                                          #'pichat-rpc--process-sentinel)))))
            ;; Register immediately: even a replacement that fails readiness
            ;; leaves a shutdown obligation.  Local endpoint death cannot
            ;; silently authorize another SSH writer during recovery.
            (when (eq (pichat-transport-kind transport) 'ssh)
              (when-let* ((operation (pichat-session-restart-operation session)))
                (plist-put operation :shutdown-obligations
                           (cons proc (plist-get operation :shutdown-obligations))))
              (when-let* ((control (pichat-session-rpc-startup-control session)))
                (setf (plist-get control :process) proc)))
            (set-process-query-on-exit-flag proc nil)
            (set-process-coding-system proc 'utf-8-unix 'utf-8-unix)
            ;; Emacs otherwise appends the stderr pipe's own termination
            ;; message to diagnostic output, depending on sentinel ordering.
            (when-let* ((stderr-process (get-buffer-process stderr-buffer)))
              (set-process-sentinel stderr-process #'ignore))
            (process-put proc 'pichat-session session)
            (process-put proc 'pichat-stderr-buffer stderr-buffer)
            (process-put proc 'pichat-loaded-extensions extensions)
            (let ((generation (1+ (or (pichat-session-process-generation session) 0))))
              (process-put proc 'pichat-process-generation generation)
              (setf (pichat-session-process-generation session) generation))
            (setf (pichat-session-process session) proc
                  (pichat-session-stderr-buffer session) stderr-buffer)
            (when (> early-size (* 1024 1024))
              (error "Pi RPC output exceeded the startup buffer limit"))
            (when (eq (pichat-transport-kind transport) 'ssh)
              (setf (pichat-session-rpc-ready-timer session)
                    (run-at-time pichat-rpc-remote-startup-delay nil
                                 #'pichat-rpc--remote-ready-timeout
                                 session proc)))
            (when (pichat-session-rpc-startup-control session)
              (pichat-tool-runtime-begin session))
            (pichat-emit session 'session-started
                         :command argv :program program :args args)
            (pichat-hooks-run 'pichat-runtime-started-functions session)
            ;; Keep queuing during replay: a consumer can yield and deliver
            ;; more stdout, which must follow the already received chunks.
            (while early-output
              (let ((batch (prog1 (nreverse early-output) (setq early-output nil))))
                (dolist (delivery batch)
                  (when (eq (car delivery) proc)
                    (pichat-rpc--process-filter proc (cdr delivery)))))
              (when (> early-size (* 1024 1024))
                (error "Pi RPC output exceeded the startup buffer limit")))
            (setq acquiring nil)
            (when (eq (car early-exit) proc)
              (let ((event (prog1 (cdr early-exit) (setq early-exit nil))))
                (pichat-rpc--process-sentinel proc event)))))
      ((error quit)
       ;; Detach before deletion: the sentinel must not publish a second
       ;; outcome for this failed acquisition.
       (when (eq process (pichat-session-process session))
         (setf (pichat-session-process session) nil))
       (when (timerp (pichat-session-rpc-ready-timer session))
         (cancel-timer (pichat-session-rpc-ready-timer session))
         (setf (pichat-session-rpc-ready-timer session) nil))
       (when (and (processp process) (process-live-p process)) (delete-process process))
       (setq acquiring nil early-output nil early-exit nil)
       (when (pichat-session-rpc-startup-control session)
         (pichat-tool-runtime-dispose session))
       (dolist (transport-buffer (list buffer stderr-buffer))
         (when (buffer-live-p transport-buffer) (kill-buffer transport-buffer)))
       (setf (pichat-session-process session) nil
             (pichat-session-stderr-buffer session) nil
             (pichat-session-state session) 'error)
       (let ((diagnostic
              (pichat-chat-diagnostics-record
               session :origin 'process-start
               :message (error-message-string condition)
               :condition condition :program program :command argv)))
         (pichat-emit session 'error
                      :message (plist-get diagnostic :summary)
                      :diagnostic diagnostic)
         (pichat-hooks-run 'pichat-runtime-stopped-functions session 'error)
         (pichat-emit session 'session-ended
                      :reason 'error :diagnostic diagnostic))
       (when (eq (car condition) 'quit) (signal (car condition) (cdr condition)))))
    session))

(defun pichat-rpc-stop (session)
  "Stop SESSION's Pi RPC process."
  (when (timerp (pichat-session-rpc-ready-timer session))
    (cancel-timer (pichat-session-rpc-ready-timer session)))
  (setf (pichat-session-stop-requested-p session) t
        (pichat-session-rpc-receive-buffer session) nil
        (pichat-session-rpc-ready-timer session) nil
        (pichat-session-rpc-send-queue session) nil)
  (if-let* ((proc (pichat-session-process session)))
      (if (process-live-p proc)
          ;; The process sentinel emits `session-ended'.  Retire only the
          ;; exact captured process, even if delivery must wait for TRAMP.
          (pichat-transport-run-when-idle
           (pichat-session-transport session)
           (lambda () (when (process-live-p proc) (delete-process proc))))
        (unless (eq (pichat-session-state session) 'error)
          (pichat-rpc--note-stopped session)))
    (pichat-rpc--note-stopped session)))

(defun pichat-rpc--note-stopped (session)
  "Mark SESSION stopped when it has no live process, and announce it.
The public stopped hook runs only when SESSION had not stopped or failed."
  (let ((already (memq (pichat-session-state session) '(stopped error))))
    (setf (pichat-session-state session) 'stopped)
    (unless already
      (pichat-hooks-run 'pichat-runtime-stopped-functions session 'stopped))
    (pichat-emit session 'session-ended :reason 'stopped)))

(defun pichat-rpc--buffer-string (buffer &optional limit)
  "Return trimmed contents of live BUFFER, or nil when empty.
When LIMIT is non-nil, copy at most LIMIT leading characters."
  (when (buffer-live-p buffer)
    (let ((text
           (string-trim
            (with-current-buffer buffer
              (buffer-substring-no-properties
               (point-min)
               (if limit
                   (min (point-max) (+ (point-min) limit))
                 (point-max)))))))
      (unless (string-empty-p text) text))))

(defun pichat-rpc--process-sentinel (process event)
  "Handle PROCESS lifecycle EVENT and clean its hidden transport buffers."
  (unless (process-live-p process)
    (when-let* ((session (process-get process 'pichat-session)))
      (when (pichat-rpc--current-process-p session process)
        (when (timerp (pichat-session-rpc-ready-timer session))
          (cancel-timer (pichat-session-rpc-ready-timer session)))
        (setf (pichat-session-rpc-receive-buffer session) nil
              (pichat-session-rpc-ready-timer session) nil
              (pichat-session-rpc-send-queue session) nil)
        (let* ((intentional (pichat-session-stop-requested-p session))
               (extensions (pichat-rpc-process-extensions session process))
               (_ (when-let* ((extensions extensions)
                              (buffer (process-get process 'pichat-stderr-buffer))
                              ((buffer-live-p buffer))
                              (stderr (get-buffer-process buffer))
                              ((process-live-p stderr)))
                    ;; Read why Pi refused an added extension before exiting.
                    (accept-process-output stderr 0 nil t)))
               (stderr (pichat-rpc--buffer-string
                        (process-get process 'pichat-stderr-buffer)
                        (1+ pichat-diagnostics-stderr-limit)))
               (reason (if intentional 'stopped 'error))
               (exit-status (process-exit-status process))
               ;; For example a missing added path: Pi exits after saying so.
               (failure (pichat-rpc-extension-failure
                         stderr extensions))
               (diagnostic
                (unless intentional
                  (pichat-chat-diagnostics-record
                   session :origin 'process-exit
                   :message (if failure
                                (pichat-rpc-extension-failure-message failure)
                              (format "Pi RPC process %s" (string-trim event)))
                   :category (and failure 'extension-failed)
                   :stderr stderr :exit-status exit-status
                   :command (pichat-session-rpc-command session)))))
          (pichat-rpc--fail-pending
           session
           (format "Pi RPC process %s" (string-trim event))
           (if intentional 'cancelled 'process))
          ;; A failed-request callback may itself start a replacement.  The
          ;; old sentinel must not publish its state into that new lifetime.
          (when (pichat-rpc--current-process-p session process)
            (setf (pichat-session-state session) reason)
            (unless intentional
              (pichat-emit session 'error
                           :message (plist-get diagnostic :summary)
                           :diagnostic diagnostic))
            (when (pichat-rpc--current-process-p session process)
              (when (pichat-session-rpc-startup-control session)
                (pichat-tool-runtime-dispose session))
              ;; Before the internal event: its handlers may already start
              ;; a replacement process.
              (pichat-hooks-run 'pichat-runtime-stopped-functions
                                session reason)
              (pichat-emit session 'session-ended
                           :reason reason :event (string-trim event)
                           :diagnostic diagnostic))))))
    (dolist (buffer (list (process-buffer process)
                          (process-get process 'pichat-stderr-buffer)))
      (when (buffer-live-p buffer)
        (kill-buffer buffer)))))

(defvar pichat-rpc--dispatch-process nil
  "Process that owns the JSONL record currently being dispatched.")

(defun pichat-rpc-dispatching-p ()
  "Return non-nil while a record received from Pi is being dispatched."
  (and pichat-rpc--dispatch-process t))

(defun pichat-rpc-dispatch-current-p (session)
  "Return non-nil unless the record being dispatched is from an old process.
Non-nil outside dispatch, and while dispatching a record that SESSION's
current Pi process sent."
  (or (null pichat-rpc--dispatch-process)
      (pichat-rpc--current-process-p session pichat-rpc--dispatch-process)))

(defun pichat-rpc--process-filter (process chunk)
  "Handle PROCESS output CHUNK with linear-time JSONL accumulation.
Scan only CHUNK for LF and retain unfinished records as reversed fragments;
assemble a record once, when its LF arrives.  Unicode line separators inside
JSON strings are preserved.  Strip a trailing CR for CRLF compatibility."
  (when-let* ((session (process-get process 'pichat-session)))
    (cl-labels ((current-p ()
                 (and (pichat-rpc--current-process-p session process)
                      (not (pichat-session-stop-requested-p session)))))
      (when (current-p)
        (pichat-rpc--mark-ready session process)
        ;; A live session may still hold the pre-fragment string accumulator
        ;; after reloading this module.  Normalize it once without losing input.
        (when-let* ((pending (pichat-session-rpc-receive-buffer session))
                    ((stringp pending)))
          (setf (pichat-session-rpc-receive-buffer session)
                (unless (string-empty-p pending) (list pending))))
        (let ((start 0) end line)
          (while (and (current-p)
                      (setq end (string-match "\n" chunk start)))
            (setq line (substring chunk start end)
                  start (1+ end))
            (when (pichat-session-rpc-receive-buffer session)
              (setq line
                    (apply #'concat
                           (nreverse
                            (cons line (pichat-session-rpc-receive-buffer session))))))
            ;; Retire the completed record before callbacks can stop/restart
            ;; the process or recursively accept more output.
            (setf (pichat-session-rpc-receive-buffer session) nil)
            (when (string-suffix-p "\r" line)
              (setq line (substring line 0 -1)))
            (unless (string-empty-p line)
              (let ((pichat-rpc--dispatch-process process))
                (pichat-rpc--handle-line session line))))
          (when (and (current-p) (< start (length chunk)))
            (push (if (zerop start) chunk (substring chunk start))
                  (pichat-session-rpc-receive-buffer session))))))))

(defun pichat-rpc--report-record-error (session origin condition raw)
  "Report a record error in SESSION from ORIGIN and CONDITION.
Keep RAW in the diagnostics report, not in the error notice."
  (let ((diagnostic
         (pichat-chat-diagnostics-record
          session :origin origin :message "PiChat RPC record processing failed"
          :condition condition :response raw)))
    (pichat-emit session 'error
                 :message (plist-get diagnostic :summary)
                 :diagnostic diagnostic)))

(defun pichat-rpc--handle-line (session line)
  "Parse, validate and dispatch one JSONL LINE for SESSION."
  (let (object (decoded nil))
    (condition-case err
        (setq object (pichat-rpc--json-decode line)
              decoded t)
      (error (pichat-rpc--report-record-error session 'rpc-parse err line)))
    (when decoded
      (condition-case err
          (unless (and (consp object) (keywordp (car object))
                       (or (not (plist-member object :type))
                           (stringp (plist-get object :type))))
            (signal 'pichat-rpc-invalid-record nil))
        (pichat-rpc-invalid-record
         (pichat-rpc--report-record-error session 'rpc-protocol err line)
         (setq decoded nil)))
      (when decoded
        (condition-case err
            (pichat-rpc--dispatch-object session object)
          (error (pichat-rpc--report-record-error
                  session 'rpc-dispatch err object)))))))

(defun pichat-rpc--dispatch-object (session object)
  "Dispatch decoded RPC OBJECT for SESSION."
  (let ((type (plist-get object :type)))
    (cond
     ((string= type "response")
      (pichat-rpc--dispatch-response session object))
     (t
      (pichat-rpc--dispatch-event session object)))))

(defun pichat-rpc--pending-plist-p (pending)
  "Return non-nil if PENDING is a request plist."
  (and (consp pending) (keywordp (car pending))))

(defun pichat-rpc--pending-callback (pending)
  "Return success callback from PENDING request entry."
  (if (pichat-rpc--pending-plist-p pending)
      (plist-get pending :callback)
    (car pending)))

(defun pichat-rpc--pending-error-callback (pending)
  "Return error callback from PENDING request entry."
  (if (pichat-rpc--pending-plist-p pending)
      (plist-get pending :error-callback)
    (cdr pending)))

(defun pichat-rpc--pending-command (pending)
  "Return command name from PENDING request entry."
  (and (pichat-rpc--pending-plist-p pending)
       (plist-get pending :command)))

(defun pichat-rpc-request-pending-p (session command)
  "Return non-nil if SESSION awaits Pi's response to an RPC COMMAND request."
  (cl-loop for pending being the hash-values of
           (pichat-session-pending-responses session)
           thereis (equal command (pichat-rpc--pending-command pending))))

(defun pichat-rpc--pending-timer (pending)
  "Return timeout timer from PENDING request entry."
  (and (pichat-rpc--pending-plist-p pending)
       (plist-get pending :timer)))

(defun pichat-rpc--cancel-pending-timer (pending)
  "Cancel PENDING request timeout timer, if any."
  (when-let* ((timer (pichat-rpc--pending-timer pending)))
    (when (timerp timer)
      (cancel-timer timer))))

(defun pichat-rpc--dispatch-failure (session response pending)
  "Dispatch failed RESPONSE for PENDING request in SESSION."
  (if-let* ((error-callback (pichat-rpc--pending-error-callback pending)))
      (funcall error-callback response session)
    (let ((diagnostic (plist-get response :pichat-diagnostic)))
      (pichat-emit session 'error
                   :message (or (plist-get diagnostic :summary)
                                (pichat-chat-diagnostics-safe-summary-text
                                 (plist-get response :error)))
                   :response response
                   :diagnostic diagnostic))))

(defun pichat-rpc-cancel-request (session id)
  "Silently cancel pending request ID and its timer in SESSION."
  (when-let* ((pending (and id
                           (gethash id
                                    (pichat-session-pending-responses
                                     session)))))
    (remhash id (pichat-session-pending-responses session))
    (pichat-rpc--cancel-pending-timer pending)
    t))

(defun pichat-rpc--timeout-request (session id)
  "Fail pending request ID in SESSION because it timed out."
  (when-let* ((pending (gethash id (pichat-session-pending-responses session))))
    (remhash id (pichat-session-pending-responses session))
    (let* ((response (list :type "response"
                           :id id
                           :command (pichat-rpc--pending-command pending)
                           :success nil
                           :pichat-failure-kind 'timeout
                           :error (format "Pi RPC request %s timed out" id)))
           (diagnostic
            (pichat-chat-diagnostics-record
             session :origin 'rpc-timeout :message (plist-get response :error)
             :response response :command (pichat-rpc--pending-command pending)
             :context (plist-get pending :diagnostic-context))))
      (setq response (plist-put response :pichat-diagnostic diagnostic))
      (pichat-emit session 'response-received :response response)
      (pichat-rpc--dispatch-failure session response pending))))

(defun pichat-rpc--fail-pending (session reason &optional failure-kind)
  "Fail all pending SESSION requests with REASON.
FAILURE-KIND is the machine-readable local failure cause."
  (let ((owner (pichat-session-process session))
        (generation (pichat-session-process-generation session))
        pending-entries)
    (maphash (lambda (id pending)
               (pichat-rpc--cancel-pending-timer pending)
               (push (cons id pending) pending-entries))
             (pichat-session-pending-responses session))
    (clrhash (pichat-session-pending-responses session))
    (dolist (entry pending-entries)
      (when (and (eq owner (pichat-session-process session))
                 (eql generation (pichat-session-process-generation session)))
        (let* ((id (car entry))
               (pending (cdr entry))
               (response (list :type "response"
                               :id id
                               :command (pichat-rpc--pending-command pending)
                               :success nil
                               :pichat-failure-kind failure-kind
                               :error reason)))
          (pichat-emit session 'response-received :response response)
          (when (and (eq owner (pichat-session-process session))
                     (eql generation (pichat-session-process-generation session)))
            (pichat-rpc--dispatch-failure session response pending)))))))

(defun pichat-rpc--cancel-pending-command (session command except-id)
  "Cancel pending COMMAND requests in SESSION other than EXCEPT-ID."
  (let (entries)
    (maphash
     (lambda (id pending)
       (when (and (not (equal id except-id))
                  (equal command (pichat-rpc--pending-command pending)))
         (push (cons id pending) entries)))
     (pichat-session-pending-responses session))
    (dolist (entry entries)
      (let* ((id (car entry))
             (pending (cdr entry))
             (response (list :type "response" :id id :command command
                             :success nil
                             :pichat-failure-kind 'cancelled
                             :error "Superseded by session rebind")))
        (remhash id (pichat-session-pending-responses session))
        (pichat-rpc--cancel-pending-timer pending)
        (pichat-emit session 'response-received :response response)
        (when-let* ((error-callback
                    (pichat-rpc--pending-error-callback pending)))
          (funcall error-callback response session))))))

(defun pichat-rpc--dispatch-response (session response)
  "Dispatch RPC RESPONSE for SESSION."
  (let* ((id (plist-get response :id))
         (pending (and id (gethash id (pichat-session-pending-responses session))))
         (success (plist-get response :success)))
    (unless success
      (let ((diagnostic
             (pichat-chat-diagnostics-record
              session :origin 'rpc-response
              :message (plist-get response :error) :response response
              :command (plist-get response :command)
              :context (plist-get pending :diagnostic-context))))
        ;; Uncorrelated/duplicate responses remain inspectable, not actionable.
        (unless pending
          (setf (plist-get diagnostic :notice-state) 'historical))
        (setq response (plist-put response :pichat-diagnostic diagnostic))))
    (when id
      (remhash id (pichat-session-pending-responses session)))
    (when pending
      (pichat-rpc--cancel-pending-timer pending))
    (if (plist-get pending :internal)
        (if success
            (when-let* ((callback (pichat-rpc--pending-callback pending)))
              (funcall callback response session))
          (pichat-rpc--dispatch-failure session response pending))
      (pichat-rpc--dispatch-public-response session response pending success id))))

(defun pichat-rpc--dispatch-public-response (session response pending success id)
  "Publish ordinary RESPONSE and deliver PENDING for SESSION.
SUCCESS and ID are the correlated response fields.  Internal startup requests
must not update public state or become conversation/prompt acceptance events."
  (when (and pending success
             (equal "compact" (pichat-rpc--pending-command pending))
             (not (eq t (plist-get (plist-get response :data) :aborted)))
             (not (eq t (plist-get (plist-get response :data) :cancelled))))
    (pichat-chat-notices-resolve session (plist-get pending :notice-recovery))
    (pichat-emit session 'diagnostic-notices-changed))
  (when (pichat-rpc-dispatch-current-p session)
    (pichat-emit session 'response-received :response response))
    (when (pichat-rpc-dispatch-current-p session)
      (let ((command (or (plist-get response :command)
                         (pichat-rpc--pending-command pending))))
        (when (and success
                 (not (plist-get (plist-get response :data) :cancelled))
                   (member command '("new_session" "switch_session"
                                     "fork" "clone")))
          ;; Stale state and stats replies from before the rebind must neither
          ;; mutate the session nor satisfy consumers waiting for the new
          ;; identity.
          (pichat-rpc--cancel-pending-command session "get_state" id)
          (when (pichat-rpc-dispatch-current-p session)
            (pichat-rpc--cancel-pending-command session "get_session_stats" id))
          (when (pichat-rpc-dispatch-current-p session)
            (setf (pichat-session-context-usage session) nil)
            ;; Invalidate consumers before command callbacks can request state
            ;; for the newly rebound session.
            (cl-incf (pichat-session-diagnostic-source-generation session))
            (setf (pichat-session-diagnostic-compaction-recovery session) nil)
            (pichat-emit session 'session-rebinding :command command
                         :response response))))

      (when (and (pichat-rpc-dispatch-current-p session) success pending)
        (pcase (or (plist-get response :command)
                   (pichat-rpc--pending-command pending))
          ("get_state"
           (let ((previous (pichat-session-id session)))
             (pichat-session-apply-rpc-state session (plist-get response :data))
             (pichat-emit session 'session-state-changed
                          :state (plist-get response :data))
             (unless (equal previous (pichat-session-id session))
               (pichat-hooks-run 'pichat-runtime-source-changed-functions
                                 session previous))))
          ("get_session_stats"
           (pichat-session-apply-rpc-stats session (plist-get response :data)))))
      (when (and (pichat-rpc-dispatch-current-p session) pending)
        (if success
            (let ((callback (pichat-rpc--pending-callback pending)))
              (when callback
                (funcall callback response session)))
          (pichat-rpc--dispatch-failure session response pending)))))

(defun pichat-rpc--dispatch-event (session event)
  "Normalize and emit RPC EVENT for SESSION."
  (unless (when-let* ((control (pichat-session-rpc-startup-control session))
                      (handler (plist-get control :handler)))
            (funcall handler event))
    (pichat-rpc--dispatch-public-event session event)))

;; Pi waits for the answer to a dialog request however long it takes, and
;; the event bus drops an event without a handler.  Hold each request until a
;; chat claims it or a reply is sent, so one that arrives while the runtime
;; has no chat still counts and reaches the next chat.

(defconst pichat-rpc-dialog-methods '("confirm" "input" "select" "editor")
  "Extension UI methods whose requests wait for an answer.")

(defun pichat-rpc-unclaimed-ui-requests (session)
  "Return SESSION's dialog requests that no chat has claimed, oldest first.
Each is (RAW RECEIVED PROCESS), where RECEIVED is a `float-time'.  Omit
requests of an earlier process and those whose timeout has passed."
  (cl-remove-if-not
   (lambda (entry)
     (let ((timeout (plist-get (car entry) :timeout)))
       (and (eq (nth 2 entry) (pichat-session-process session))
            (or (not (numberp timeout)) (<= timeout 0)
                (< (float-time) (+ (nth 1 entry) (/ timeout 1000.0)))))))
   (pichat-session-unclaimed-ui-requests session)))

(defun pichat-rpc-hold-ui-request (session raw)
  "Hold dialog request RAW for SESSION until a chat claims it."
  (pichat-rpc-claim-ui-request session (plist-get raw :id))
  (setf (pichat-session-unclaimed-ui-requests session)
        (append (pichat-rpc-unclaimed-ui-requests session)
                (list (list raw (float-time) (pichat-session-process session))))))

(defun pichat-rpc-claim-ui-request (session id)
  "Stop holding SESSION's dialog request ID, now tracked or answered."
  (setf (pichat-session-unclaimed-ui-requests session)
        (cl-remove-if (lambda (entry) (equal id (plist-get (car entry) :id)))
                      (pichat-session-unclaimed-ui-requests session))))

(defun pichat-rpc--drop-held-tool-calls (session)
  "Stop holding SESSION's Emacs-defined tool calls, whose agent run ended."
  (when (pichat-session-unclaimed-ui-requests session)
    (require 'pichat-bridge-transport)
    (setf (pichat-session-unclaimed-ui-requests session)
          (cl-remove-if (lambda (entry)
                          (pichat-bridge-transport-request-p (car entry)))
                        (pichat-session-unclaimed-ui-requests session)))))

(defun pichat-rpc--dispatch-public-event (session event)
  "Normalize and publish non-control EVENT for SESSION."
  (let* ((type (plist-get event :type))
         (event-symbol
          (if (stringp type)
              (or (cdr (assoc type pichat-rpc--event-map))
                  (intern (replace-regexp-in-string "_" "-" type)))
            'unknown-rpc-event))
         ;; Reserve `rpc-event' for the exactly-once generic notification.
         (normalized (if (eq event-symbol 'rpc-event)
                         'pi-rpc-event
                       event-symbol)))
    (let ((limit (max 1 (min (or pichat-rpc-event-log-limit
                                 pichat-diagnostic-event-slots)
                             pichat-diagnostic-event-slots))))
      (push (pichat-diagnostic-copy-raw event)
            (pichat-session-event-log session))
      (when (> (length (pichat-session-event-log session)) limit)
        (setcdr (nthcdr (1- limit) (pichat-session-event-log session)) nil)))
    (when (and (eq normalized 'extension-ui-request)
               (member (plist-get event :method) pichat-rpc-dialog-methods))
      (pichat-rpc-hold-ui-request session event))
    (pcase normalized
      ('session-info-changed
       ;; Extensions and /name can rename without a get_state request.
       ;; An omitted name means the display name was cleared.
       (setf (pichat-session-name session) (plist-get event :name)))
      ('agent-start
       (setf (pichat-session-streaming-p session) t
             (pichat-session-state session) 'running))
      ('agent-settled
       (pichat-rpc--drop-held-tool-calls session)
       (setf (pichat-session-streaming-p session) nil
             (pichat-session-compacting-p session) nil
             (pichat-session-retrying-p session) nil
             (pichat-session-state session) 'idle))
      ('compaction-start
       (unless (equal
                (plist-get (pichat-session-diagnostic-compaction-recovery session) :context)
                (pichat-chat-diagnostics-context session))
         ;; Manual events carry no request ID.  Their correlated response owns
         ;; recovery, so an intervening failure cannot enter a wider event capture.
         (setf (pichat-session-diagnostic-compaction-recovery session)
               (list :context (pichat-chat-diagnostics-context session)
                     :reason (plist-get event :reason)
                     :records (unless (equal "manual" (plist-get event :reason))
                                (pichat-chat-notices-current session nil "compact")))))
       (setf (pichat-session-compacting-p session) t
             (pichat-session-state session) 'compacting))
      ('compaction-end
       ;; Manual RPC failures get their retained record from the response.
       ;; Automatic/event-only failures need their own record as well.
       (when (and (plist-get event :errorMessage)
                  (not (cl-loop for pending being the hash-values of
                                (pichat-session-pending-responses session)
                                thereis
                                (and (equal "compact" (pichat-rpc--pending-command pending))
                                     (equal (plist-get pending :diagnostic-context)
                                            (pichat-chat-diagnostics-context session))))))
         (pichat-chat-diagnostics-record
          session :origin 'compaction-event :command "compact"
          :message (format "compaction failed: %s"
                           (plist-get event :errorMessage))))
       (when (equal (plist-get event :reason)
                    (plist-get (pichat-session-diagnostic-compaction-recovery session) :reason))
         (unless (or (eq t (plist-get event :aborted))
                     (plist-get event :errorMessage))
           (pichat-chat-notices-resolve
            session (pichat-session-diagnostic-compaction-recovery session)))
         (setf (pichat-session-diagnostic-compaction-recovery session) nil))
       (setf (pichat-session-compacting-p session) nil
             (pichat-session-state session)
             (if (pichat-session-streaming-p session) 'running 'idle)))
      ('retry-start
       (setf (pichat-session-retrying-p session) t
             (pichat-session-state session) 'retrying))
      ('retry-end
       (setf (pichat-session-retrying-p session) nil
             (pichat-session-state session)
             (if (pichat-session-streaming-p session) 'running 'idle))))
    (when (and (eq normalized 'session-info-changed)
               (pichat-rpc-dispatch-current-p session))
      (pichat-emit session 'session-state-changed
                   :name (pichat-session-name session)))
    (when (eq normalized 'compaction-end)
      (pichat-emit session 'diagnostic-notices-changed))
    ;; Generic consumers see updated session state before the compatibility
    ;; event.  A consumer must subscribe to one form, never both.
    (when (pichat-rpc-dispatch-current-p session)
      (pichat-emit session 'rpc-event
                   :raw event :normalized-event normalized))
    (when (pichat-rpc-dispatch-current-p session)
      ;; Bridge requests must work before (or without) a chat buffer, so they
      ;; are answered here.  Only a tool call that needs approval reaches
      ;; the view.  Retain the generic event above, but never deliver an
      ;; answered request to the view as well.
      (unless (and (eq normalized 'extension-ui-request)
                   (progn (require 'pichat-bridge-transport)
                          (eq 'answered
                              (pichat-bridge-transport-dispatch session event))))
        (pichat-emit session normalized :raw event)
        (when (and (eq normalized 'extension-ui-request)
                   (assq event (pichat-session-unclaimed-ui-requests session)))
          (pichat-emit session 'user-input-pending-changed
                       :count (length (pichat-rpc-unclaimed-ui-requests session))))))))

(defun pichat-rpc--write-line (session line)
  "Send LINE to SESSION's RPC process, or queue it until ready."
  (let ((control (pichat-session-rpc-startup-control session)))
    (cond
     ((and control (not (plist-get control :verified)) (not pichat-rpc-internal-request))
      (push line (plist-get control :queue)))
     ((pichat-session-rpc-ready-p session)
      (process-send-string (pichat-session-process session) line))
     (t (push line (pichat-session-rpc-send-queue session))))))

(defun pichat-rpc-startup-verified (session)
  "Accept input for SESSION, whose selected tools were verified at startup.
Send the requests held back meanwhile, in the order they were made."
  (when-let* ((control (pichat-session-rpc-startup-control session)))
    (setf (plist-get control :verified) t)
    (let ((queue (nreverse (plist-get control :queue))))
      (setf (plist-get control :queue) nil)
      (dolist (line queue) (pichat-rpc--write-line session line)))))

;;;###autoload
(defun pichat-rpc-send (session type payload callback &optional error-callback)
  "Send RPC command TYPE with PAYLOAD for SESSION.
Return the request ID.  Call CALLBACK on success or ERROR-CALLBACK on
failure, each with the reply plist and SESSION."
  (pichat-rpc-require-operation-ownership session type)
  (unless (pichat-session-alive-p session)
    (error "PiChat RPC process is not alive"))
  (when (and (pichat-session-rpc-startup-control session)
             (not (plist-get (pichat-session-rpc-startup-control session) :verified))
             (not pichat-rpc-internal-request)
             (member type '("prompt" "steer" "follow_up")))
    (user-error "PiChat is still verifying the selected tools"))
  (let* ((id (pichat-rpc--next-id session))
         (command (append (list :id id :type type) payload))
         (line (concat (pichat-rpc--json-encode command) "\n"))
         (pending (list :callback callback
                        :error-callback error-callback
                        :internal pichat-rpc-internal-request :command type
                        :diagnostic-context (pichat-chat-diagnostics-context session)
                        :notice-recovery
                        (when (equal type "compact")
                          (pichat-chat-notices-recovery session nil "compact")))))
    (when (and pichat-rpc-request-timeout (> pichat-rpc-request-timeout 0))
      (setq pending (plist-put pending :timer
                               (run-at-time pichat-rpc-request-timeout nil
                                            #'pichat-rpc--timeout-request
                                            session id))))
    (puthash id pending (pichat-session-pending-responses session))
    (pichat-rpc--write-line session line)
    id))

(defun pichat-rpc-send-notification (session payload)
  "Send raw notification PAYLOAD without request id to SESSION."
  (pichat-rpc-require-operation-ownership session (plist-get payload :type))
  (unless (pichat-session-alive-p session)
    (error "PiChat RPC process is not alive"))
  (let ((line (concat (pichat-rpc--json-encode payload) "\n")))
    (pichat-rpc--write-line session line)))

(defun pichat-rpc-extension-ui-value (session request-id value)
  "Answer extension UI REQUEST-ID in SESSION with string VALUE.
VALUE can be a character string or UTF-8 bytes."
  (pichat-rpc-send-notification
   session (list :type "extension_ui_response" :id request-id
                 :value (if (multibyte-string-p value) value
                          (decode-coding-string value 'utf-8))))
  (pichat-rpc-claim-ui-request session request-id))

(defun pichat-rpc-extension-ui-confirm (session request-id confirmed)
  "Answer extension UI REQUEST-ID in SESSION with a confirmation.
Non-nil CONFIRMED means yes; nil means no."
  (pichat-rpc-send-notification session (list :type "extension_ui_response"
                                              :id request-id
                                              :confirmed (if confirmed t :json-false)))
  (pichat-rpc-claim-ui-request session request-id))

(defun pichat-rpc-extension-ui-cancel (session request-id)
  "Cancel extension UI REQUEST-ID in SESSION."
  (pichat-rpc-send-notification session (list :type "extension_ui_response"
                                              :id request-id
                                              :cancelled t))
  (pichat-rpc-claim-ui-request session request-id))

;; Convenience command wrappers.

(defun pichat-rpc-prompt (session message &optional images streaming-behavior cb error-callback)
  "Send prompt MESSAGE to SESSION with optional IMAGES.
STREAMING-BEHAVIOR selects steering or follow-up delivery during an
active run.  See `pichat-rpc-send' for CB and ERROR-CALLBACK."
  (pichat-rpc-send session "prompt"
                   (append (list :message message)
                           (when images (list :images images))
                           (when streaming-behavior (list :streamingBehavior streaming-behavior)))
                   cb error-callback))

(defun pichat-rpc-steer (session message &optional images cb)
  "Queue steering MESSAGE with optional IMAGES for SESSION.
Pass the reply and SESSION to CB if supplied."
  (pichat-rpc-send session "steer" (append (list :message message) (when images (list :images images))) cb))

(defun pichat-rpc-follow-up (session message &optional images cb)
  "Queue follow-up MESSAGE with optional IMAGES for SESSION.
Pass the reply and SESSION to CB if supplied."
  (pichat-rpc-send session "follow_up" (append (list :message message) (when images (list :images images))) cb))

(defun pichat-rpc-set-steering-mode (session mode cb)
  "Set SESSION's steering queue MODE to all or one-at-a-time.
Pass the reply and SESSION to CB if supplied."
  (pichat-rpc-send session "set_steering_mode" (list :mode mode) cb))

(defun pichat-rpc-set-follow-up-mode (session mode cb)
  "Set SESSION's follow-up queue MODE to all or one-at-a-time.
Pass the reply and SESSION to CB if supplied."
  (pichat-rpc-send session "set_follow_up_mode" (list :mode mode) cb))

(defun pichat-rpc-abort (session &optional cb)
  "Abort the active agent run in SESSION.
Pass the reply and SESSION to CB if supplied."
  (pichat-rpc-send session "abort" nil cb))

(defun pichat-rpc-clear-queue (session callback &optional error-callback)
  "Clear SESSION's queued messages and return them to CALLBACK.
Dispatch failure to optional ERROR-CALLBACK."
  (pichat-rpc-send session "clear_queue" nil callback error-callback))

(defun pichat-rpc-abort-retry (session &optional cb)
  "Abort SESSION's automatic retry delay.
Pass the reply and SESSION to CB if supplied."
  (pichat-rpc-send session "abort_retry" nil cb))

(defun pichat-rpc-new-session (session &optional cb parent-session)
  "Start a new Pi session in the runtime represented by SESSION.
PARENT-SESSION is the optional parent saved session file path as seen by Pi.
Pass the reply and SESSION to CB if supplied."
  (pichat-rpc-send session "new_session" (when parent-session (list :parentSession parent-session)) cb))

(defun pichat-rpc-cycle-model (session cb)
  "Select the next model in SESSION.
Pass the reply and SESSION to CB if supplied."
  (pichat-rpc-send session "cycle_model" nil cb))

(defun pichat-rpc-get-state (session callback &optional error-callback)
  "Get state for SESSION.
Dispatch success to CALLBACK and failure to optional ERROR-CALLBACK."
  (pichat-rpc-send session "get_state" nil callback error-callback))

(defun pichat-rpc-get-messages (session cb)
  "Request the current messages in SESSION.
Pass the reply and SESSION to CB if supplied."
  (pichat-rpc-send session "get_messages" nil cb))

(defun pichat-rpc-get-entries (session &optional since cb error-callback)
  "Request entries from the active branch in SESSION.
SINCE is the last entry ID already held by the caller; nil requests all
entries.  A function in place of SINCE is the success callback instead.
See `pichat-rpc-send' for CB and ERROR-CALLBACK."
  (when (functionp since)
    (setq error-callback cb
          cb since
          since nil))
  (pichat-rpc-send session "get_entries" (when since (list :since since))
                   cb error-callback))

(defun pichat-rpc-get-tree (session callback &optional error-callback)
  "Request the Pi session tree from SESSION.
Dispatch success to CALLBACK and failure to optional ERROR-CALLBACK."
  (pichat-rpc-send session "get_tree" nil callback error-callback))

(defun pichat-rpc-switch-session (session path callback &optional error-callback)
  "Switch SESSION to the saved session file at PATH as seen by Pi.
Dispatch success to CALLBACK and failure to optional ERROR-CALLBACK."
  (pichat-rpc-send session "switch_session" (list :sessionPath path)
                   callback error-callback))

(defun pichat-rpc-fork (session entry-id callback &optional error-callback)
  "Fork the Pi session loaded in SESSION at ENTRY-ID.
Dispatch success to CALLBACK and failure to optional ERROR-CALLBACK."
  (pichat-rpc-send session "fork" (list :entryId entry-id)
                   callback error-callback))

(defun pichat-rpc-clone (session callback &optional error-callback)
  "Clone the active branch and load the new Pi session in SESSION.
Dispatch success to CALLBACK and failure to optional ERROR-CALLBACK."
  (pichat-rpc-send session "clone" nil callback error-callback))

(defun pichat-rpc-get-session-stats (session callback &optional error-callback)
  "Request statistics for the Pi session loaded in SESSION.
Dispatch success to CALLBACK and failure to optional ERROR-CALLBACK."
  (pichat-rpc-send session "get_session_stats" nil callback error-callback))

(defun pichat-rpc-compact (session &optional instructions cb)
  "Compact the active branch in SESSION with optional INSTRUCTIONS.
With a function in place of INSTRUCTIONS and no CB, use that function
as the callback.  Pass the reply and SESSION to the callback if supplied."
  (when (and (functionp instructions) (null cb))
    (setq cb instructions
          instructions nil))
  (pichat-rpc-send session "compact" (when instructions (list :customInstructions instructions)) cb))

(defun pichat-rpc-set-model
    (session provider model-id callback &optional error-callback)
  "Set SESSION model to PROVIDER/MODEL-ID.
Dispatch success to CALLBACK and failure to optional ERROR-CALLBACK."
  (pichat-rpc-send session "set_model"
                   (list :provider provider :modelId model-id)
                   callback error-callback))

(defun pichat-rpc-get-available-models
    (session callback &optional error-callback)
  "Get available models for SESSION.
Dispatch success to CALLBACK and failure to optional ERROR-CALLBACK."
  (pichat-rpc-send session "get_available_models" nil
                   callback error-callback))

(defun pichat-rpc-set-thinking-level
    (session level callback &optional error-callback)
  "Set SESSION thinking LEVEL.
Dispatch success to CALLBACK and failure to optional ERROR-CALLBACK."
  (pichat-rpc-send session "set_thinking_level" (list :level level)
                   callback error-callback))

(defun pichat-rpc-cycle-thinking-level
    (session callback &optional error-callback)
  "Cycle SESSION thinking level.
Dispatch success to CALLBACK and failure to optional ERROR-CALLBACK."
  (pichat-rpc-send session "cycle_thinking_level" nil
                   callback error-callback))

(defun pichat-rpc-set-session-name (session name cb)
  "Set the NAME of the Pi session loaded in SESSION.
Pass the reply and SESSION to CB if supplied."
  (pichat-rpc-send session "set_session_name" (list :name name) cb))

(defun pichat-rpc-get-commands (session callback &optional error-callback)
  "Get slash commands/templates/skills available to SESSION.
Dispatch success to CALLBACK and failure to optional ERROR-CALLBACK."
  (pichat-rpc-send session "get_commands" nil callback error-callback))

(provide 'pichat-rpc)
;;; pichat-rpc.el ends here
