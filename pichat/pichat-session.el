;;; pichat-session.el --- PiChat session state -*- lexical-binding: t; -*-

;;; Commentary:

;; Session data object.  Each backend remains authoritative for its own state;
;; this struct holds shared caches plus Pi's process/RPC bookkeeping.

;;; Code:

(require 'cl-lib)
(require 'pichat-transport)
(require 'pichat-backend)

(defvar pichat-current-session)
(defvar pichat-chat-session)
(defvar pichat-sessions-session)

(defvar pichat-session--runtime-counter 0
  "Counter used to assign immutable Emacs-side runtime identities.")

(defconst pichat-session-thinking-levels
  '("off" "minimal" "low" "medium" "high" "xhigh" "max")
  "Pi thinking levels in protocol cycle order.")

(defun pichat-session-normalize-thinking-level (level)
  "Return a copied LEVEL string if it names a Pi thinking level, or nil.
Signal a `user-error' for any non-nil value that is not an exact member of
`pichat-session-thinking-levels'.  Do not trim, fold case or accept symbols."
  (when level
    (let ((found (member level pichat-session-thinking-levels)))
      (unless found
        (user-error "Invalid PiChat thinking level: %S" level))
      (copy-sequence (car found)))))

(cl-defstruct (pichat-session
               (:constructor pichat-session-create))
  runtime-id
  backend
  backend-state
  id
  name
  cwd
  emacs-cwd
  runtime-cwd
  owner-directory
  transport
  path-context
  process
  process-generation
  restart-operation
  input-guard
  ;; Monotonic local mutation intent; read-only RPC requests do not advance it.
  (input-generation 0)
  ;; Messages the user sent from the chat (prompt, command, steering or
  ;; follow-up); prompts PiChat or Jobs send for it do not advance it.
  (user-input-generation 0)
  buffer
  ;; In-memory manual recovery transferred out of a closed owning chat.
  input-recovery
  stderr-buffer
  stop-requested-p
  state
  persistence
  startup-model
  ;; Requested `--thinking' argv level or nil; live state is `thinking-level'.
  startup-thinking
  ;; Non-nil: start without a default `--model' so that Pi restores the
  ;; model of the saved session the runtime loads (Continue in chat).
  restore-saved-model
  preset-name
  preset-spec
  tool-selection
  ;; Extensions added for this runtime: specs passed to Pi as `-e', in order,
  ;; on every start, restart and reconfiguration.
  extensions
  session-file
  session-file-back-stack
  session-file-forward-stack
  model
  thinking-level
  streaming-p
  compacting-p
  retrying-p
  pending-responses
  ;; Dialog requests from extensions that no chat has taken over yet, oldest
  ;; first, as (RAW RECEIVED PROCESS); see `pichat-rpc-unclaimed-ui-requests'.
  unclaimed-ui-requests
  event-log
  diagnostics
  ;; Runtime-owned epochs survive chat closure and invalidate old notices.
  (diagnostic-source-generation 0)
  diagnostic-compaction-recovery
  event-handlers
  ;; Reversed string fragments of the unfinished JSONL record; nil when empty.
  ;; This is not an Emacs buffer and needs no separate resource cleanup.
  rpc-receive-buffer
  rpc-ready-p
  rpc-send-queue
  rpc-ready-timer
  rpc-seq
  rpc-command
  rpc-startup-control
  scope-key
  scope-label
  owner-scope-key
  owner-scope-label
  auto-compaction-enabled
  steering-mode
  follow-up-mode
  context-usage)

;; The Pi method implementations can be loaded after the session accessors above
;; exist without introducing a dependency from the backend contract to RPC.
(require 'pichat-backend-pi)

(defun pichat-session-set-configuration (session preset-spec tool-selection)
  "Record PRESET-SPEC and TOOL-SELECTION for runtime SESSION.
Use PRESET-SPEC as the source of the runtime's preset name.
Callers supply owned snapshots; this function does not resolve registry values."
  (setf (pichat-session-preset-spec session) preset-spec
        (pichat-session-preset-name session) (plist-get preset-spec :name)
        (pichat-session-tool-selection session) tool-selection)
  session)

(defun pichat-session-make (&rest args)
  "Create a `pichat-session' with sensible defaults and ARGS overrides."
  (let ((session (apply #'pichat-session-create args)))
    (when (pichat-session-preset-spec session)
      (pichat-session-set-configuration
       session (pichat-session-preset-spec session)
       (pichat-session-tool-selection session)))
    (unless (pichat-session-backend session)
      (setf (pichat-session-backend session) pichat-backend-pi))
    (unless (pichat-session-transport session)
      (setf (pichat-session-transport session) pichat-transport-local))
    (unless (pichat-session-emacs-cwd session)
      (setf (pichat-session-emacs-cwd session)
            (or (pichat-session-cwd session) default-directory)))
    (unless (pichat-session-cwd session)
      (setf (pichat-session-cwd session)
            (pichat-session-emacs-cwd session)))
    (unless (pichat-session-runtime-cwd session)
      (setf (pichat-session-runtime-cwd session)
            (pichat-session-emacs-cwd session)))
    (unless (pichat-session-owner-directory session)
      (setf (pichat-session-owner-directory session)
            (pichat-session-emacs-cwd session)))
    (unless (pichat-session-path-context session)
      (setf (pichat-session-path-context session)
            (pichat-transport-path-context
             (pichat-session-transport session)
             (and (boundp 'pichat-path-mappings) pichat-path-mappings))))
    (unless (pichat-session-runtime-id session)
      (setf (pichat-session-runtime-id session)
            (format "pichat-runtime-%d"
                    (cl-incf pichat-session--runtime-counter))))
    (unless (pichat-session-state session)
      (setf (pichat-session-state session) 'starting))
    (unless (pichat-session-persistence session)
      (setf (pichat-session-persistence session) 'persistent))
    (unless (pichat-session-pending-responses session)
      (setf (pichat-session-pending-responses session)
            (make-hash-table :test #'equal)))
    (unless (pichat-session-event-log session)
      (setf (pichat-session-event-log session) nil))
    (unless (pichat-session-diagnostics session)
      (setf (pichat-session-diagnostics session) nil))
    (unless (pichat-session-event-handlers session)
      (setf (pichat-session-event-handlers session)
            (make-hash-table :test #'eq)))
    (unless (pichat-session-rpc-ready-p session)
      (setf (pichat-session-rpc-ready-p session) t))
    (unless (pichat-session-rpc-seq session)
      (setf (pichat-session-rpc-seq session) 0))
    session))

(defun pichat-session-emacs-session-file (session)
  "Return SESSION's runtime source path translated for Emacs, or nil."
  (when-let* ((path (pichat-session-session-file session)))
    (if (fboundp 'pichat-path-resolve-from-runtime)
        (plist-get
         (pichat-path-resolve-from-runtime
          path (pichat-session-path-context session))
         :path)
      path)))

(defun pichat-session-set-working-directories (session emacs-cwd runtime-cwd)
  "Set both working directories for SESSION and return SESSION.
EMACS-CWD is the host working directory; RUNTIME-CWD is Pi's working
directory on its execution host."
  (setf (pichat-session-cwd session) emacs-cwd
        (pichat-session-emacs-cwd session) emacs-cwd
        (pichat-session-runtime-cwd session) runtime-cwd)
  session)

(defun pichat-session-model-label (session)
  "Return SESSION's cached model as \"provider/id\", \"id\" or \"—\"."
  (let ((model (pichat-session-model session)))
    (if (listp model)
        (let ((provider (plist-get model :provider))
              (id (or (plist-get model :id)
                      (plist-get model :modelId)
                      (plist-get model :name))))
          (cond
           ((and provider id) (format "%s/%s" provider id))
           (id (format "%s" id))
           (t "—")))
      (format "%s" (or model "—")))))

(defun pichat-session-alive-p (session)
  "Return non-nil if SESSION is live according to its backend."
  (pichat-backend-session-alive-p session))

(defun pichat-session-current (&optional session)
  "Return the best current PiChat session.

Prefer explicit SESSION, then a buffer-local chat session, then a
buffer-local sessions-browser session, then an existing live session for
`default-directory' scope, and finally the global `pichat-current-session'."
  (or session
      (and (boundp 'pichat-chat-session) pichat-chat-session)
      (and (boundp 'pichat-sessions-session) pichat-sessions-session)
      (and (fboundp 'pichat-session-for-directory)
           (pichat-session-for-directory default-directory))
      (and (boundp 'pichat-current-session) pichat-current-session)))

(defun pichat-session-note-user-input (session)
  "Record that the user sent SESSION a message from its chat.
Call it for the user's own prompts, commands, steering and follow-up
messages, not for prompts PiChat or Jobs send.  It ends a series of job runs
the chat started in response to notifications (see
`pichat-jobs-max-notified-runs')."
  (when session
    (cl-incf (pichat-session-user-input-generation session))))

(defun pichat-session-note-state (session state)
  "Set SESSION state to STATE."
  (setf (pichat-session-state session) state))

(defun pichat-session-report-thinking-level (session state-plist)
  "Report when SESSION's requested startup thinking level differs from Pi.
STATE-PLIST is Pi's state data.  Signal one short message for a mismatch,
showing \"unknown\" for an absent or invalid reported level.  Do nothing
when no level was requested or the reported level matches."
  (when-let* ((requested (pichat-session-startup-thinking session)))
    (let* ((reported (plist-get state-plist :thinkingLevel))
           (actual (if (member reported pichat-session-thinking-levels)
                       reported
                     "unknown")))
      (unless (equal requested actual)
        (message "Requested %s thinking. Pi reports %s" requested actual)))))

(defun pichat-session-apply-rpc-state (session state-plist)
  "Update SESSION cache from Pi RPC STATE-PLIST."
  (when state-plist
    (when (and (pichat-session-id session)
               (not (equal (pichat-session-id session)
                           (plist-get state-plist :sessionId))))
      (cl-incf (pichat-session-diagnostic-source-generation session))
      (setf (pichat-session-diagnostic-compaction-recovery session) nil))
    (setf (pichat-session-id session) (plist-get state-plist :sessionId)
          (pichat-session-name session) (plist-get state-plist :sessionName)
          (pichat-session-session-file session) (plist-get state-plist :sessionFile)
          (pichat-session-model session) (plist-get state-plist :model)
          (pichat-session-thinking-level session) (plist-get state-plist :thinkingLevel)
          (pichat-session-auto-compaction-enabled session) (plist-get state-plist :autoCompactionEnabled)
          (pichat-session-steering-mode session) (plist-get state-plist :steeringMode)
          (pichat-session-follow-up-mode session) (plist-get state-plist :followUpMode)
          (pichat-session-streaming-p session) (not (null (plist-get state-plist :isStreaming)))
          (pichat-session-compacting-p session) (not (null (plist-get state-plist :isCompacting))))
    (pichat-session-note-state
     session
     (cond
      ((pichat-session-compacting-p session) 'compacting)
      ((pichat-session-streaming-p session) 'running)
      (t 'idle))))
  session)

(defun pichat-session-apply-rpc-stats (session stats-plist)
  "Update SESSION cache from Pi RPC STATS-PLIST."
  (when stats-plist
    (setf (pichat-session-context-usage session)
          (plist-get stats-plist :contextUsage)))
  session)

(provide 'pichat-session)
;;; pichat-session.el ends here
