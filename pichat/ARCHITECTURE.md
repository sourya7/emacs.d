# PiChat architecture

For agents and contributors: what each layer owns, what it may depend on,
and where state lives. Mechanism detail is in each file's Commentary; terms
follow [GLOSSARY.md](./GLOSSARY.md); user-facing behavior is in
[README.md](./README.md).

## Sources of truth

- **Runtime identity and preference**: the registry in `pichat.el` owns
  retained runtimes and the preferred runtime for each scope. A chat or
  manager row is a view, not the registry.
- **Settled transcript**: Pi's active-branch entries, interpreted by
  `pichat-pi.el`. `pichat-transcript.el` holds the synchronized canonical
  transcript separately from the provisional live tail. A failed sync must
  not replace the canonical transcript or erase the visible live result.
- **Jobs**: the job store (`pichat-jobs-file`) owns definitions, runs and
  schedules. Live authority over a runtime lasts only for the Emacs session;
  stored provenance is not authorization to reconnect.
- **Presentation state** (fold choices, enrichment, auxiliary details) is
  chat-owned and source-scoped. It is never persisted and never read by the
  canonical transcript or Pi reducer modules.

## Invariants

Rules the code keeps everywhere; a change that breaks one needs a decision.

- **Source scoping.** Anything derived from one Pi session (fold choices,
  tool locations, notices, draft targets, menus, previews) records the source
  it was made for and is refused or dropped after source rebinding, including
  A → B → A.
- **One writer per saved session.** Before a runtime loads or restarts into a
  saved session file, PiChat checks that no other runtime it manages hosts or
  may still write it. A runtime whose exit is unconfirmed keeps that claim.
- **Confirmed exit before replacement.** Reconfiguration and job cleanup
  treat a process as gone only on positive evidence. On SSH that is the Pi
  process identity (PID, procfs start time, boot ID) reported by the bundled
  helper at startup, plus an observer that sees it disappear; transport EOF
  is not evidence.
- **No silent retry.** A submission, job run or notification whose outcome is
  unknown becomes recoverable or uncertain and waits for the user. Nothing is
  replayed after an Emacs restart.
- **Bounded capture.** Process output, diagnostics, archive helper output and
  evidence are capped when captured, before copying; overflow fails the
  operation rather than truncating JSON. Canonical RPC transcript data is
  never capped.
- **Inert loading.** Requiring a file only defines things. Observers start
  with their owner: views that adapt to window width add buffer-local
  window hooks, a menu that discards its draft on quit watches for quits
  while it is open, and Jobs views observe the executor once one opens.
  Optional integrations start with their option or setup function. Tool
  registration makes tools selectable, not exposed to every runtime.
- **Delayed results stay in their owner.** A result that arrives after the
  command that asked for it (a Pi reply, a model list, a finished process)
  changes windows or prompts only while the user is still in the buffer
  they asked from, with no minibuffer active (`pichat-view.el`). Otherwise
  it waits in its buffer, named in the echo area, and a prompt waits for the
  user's return. A question a process raises, such as Mermaid's image
  download, is an action in its result view.
- **Durable before visible.** Job evidence is written before the job store
  references it, and a job transition is committed with its successor before
  any process starts.

## Persistent state

- Jobs definitions, run records and timing live in the versioned job
  store. `pichat-job-core.el` owns atomic writes and refuses foreign
  changes. Run records refer to separately stored, content-addressed
  evidence; see [Jobs storage](./docs/jobs.md#storage).
- `pichat-approval-policy-file`: Always allow and deny rules.
- `pichat-saved-presets` and `pichat-recent-extensions`: Custom variables,
  written only for that variable and refused when `custom-file` changed.
- Runtime records, recoverable submissions, notices, aliases and chain
  notifications live only in memory. So do the Jobs selection (run IDs in
  `pichat-jobs.el`, shared by every Jobs view) and each list's deletion
  flags; neither is a store field, and both drop runs the store no longer
  has.

## Chat buffer regions

A chat buffer has, top to bottom: persistent extension status, the canonical
transcript, the live tail, transient status, extension widgets and the
prompt. Extension notifications render as local, unpersisted content where
they arrive. Dialog-like extension requests queue and become interactive
only when their chat is selected. A long one waits for a review, named in a
panel above the prompt.

## Dependency direction

Lower layers never require higher ones. Callers pass context (source
identity, markers, callbacks) down explicitly.

A name with a double dash is private to its module. Each file is a module
of its own, except these modules of several files, whose files may share
such names:

- Chat: `pichat-chat.el`, `pichat-chat-input.el`, `pichat-chat-queue.el`,
  `pichat-chat-request.el`, `pichat-chat-navigation.el`,
  `pichat-chat-tool-ui.el`, `pichat-chat-user-ui.el`,
  `pichat-attachments.el`.
- Jobs: `pichat-job-core.el`, `pichat-job-executor.el`,
  `pichat-job-launch.el`, `pichat-job-followup.el`,
  `pichat-job-schedule.el`, `pichat-job-conversation.el`, `pichat-jobs.el`,
  `pichat-job-schedule-ui.el`, `pichat-job-tools.el`,
  `pichat-job-definition.el`, `pichat-job-import.el`,
  `pichat-job-definition-ui.el`, `pichat-job-workspace.el`,
  `pichat-job-task.el`.
- Launch: `pichat.el`, `pichat-presets.el`, `pichat-reconfigure.el`.
- Code runs: `pichat-artifacts.el`, `pichat-artifact-runner.el`,
  `pichat-artifact-mermaid.el`, `pichat-artifact-result.el`,
  `pichat-artifact-elisp.el`.
- Diagnostics: `pichat-diagnostic.el`, `pichat-chat-diagnostics.el`,
  `pichat-diagnostics-report.el`, `pichat-debug.el`.
- Runtime manager: `pichat-session-manager.el`,
  `pichat-session-manager-actions.el`.
- Tools: `pichat-tools.el`, `pichat-tool-selection.el`,
  `pichat-tool-discovery.el`, `pichat-tool-picker.el`,
  `pichat-tool-runtime.el`, `pichat-mcp-discovery.el`.
- Transport: `pichat-transport.el`, `pichat-startup-cache.el`.

Other chat files, such as `pichat-chat-actions.el` and
`pichat-chat-tools.el`, and other tool files, such as
`pichat-tool-bridge.el` and `pichat-mcp-launch.el`, are modules of their
own. Other modules and the optional integrations use public functions
only; the ones meant for other packages are listed in
[Extending](./docs/extending.md). The boundary test
(`test/pichat-test-api-boundary.el`) enforces this list.

- **Backend contract** (`pichat-backend.el`): backend interface as generic
  functions, capability checks and scope identity, without Pi RPC.
  `pichat-backend-pi.el` delegates to the RPC layer. Pi-only controls are
  rejected by capability checks before side effects.
- **Public hooks** (`pichat-hooks.el`): runtime lifecycle hooks and the
  dispatcher every public hook runs through, which reports and skips a
  failing function; no PiChat dependencies. The RPC layer runs the runtime
  hooks; the registry, chat, diagnostics and Jobs define and run their own.
  The event bus (`pichat-events.el`) is how modules subscribe to one
  runtime's RPC events; it skips a failing handler and records the error
  in the runtime's diagnostics. The hooks are the documented events for
  others.
- **Chat orchestration** (`pichat-chat.el`): the mode and event handling. It
  consumes the presentation modules below; they never require it or mutate
  its state implicitly. It owns source-scoped presentation tables and the
  projection transactions that update the buffer.
- **Presentation modules**, independent of the chat layer:
  - `pichat-display.el`: shared faces and display options.
  - `pichat-buffer-name.el`: names for chats and other visible buffers.
  - `pichat-transcript-view.el`: renders settled transcripts into
    caller-owned read-only regions.
  - `pichat-markdown-fontification.el`: copies faces from a temporary
    `markdown-mode` buffer onto completed prose; fails open.
  - `pichat-response-view.el`: rendered response snapshots on the shared view
    lifecycle (`pichat-view.el`).
  - `pichat-activity-presentation.el`: pure model of activity groups;
    `pichat-chat-activity-ui.el` formats and indexes it.
  - `pichat-chat-tool-ui.el`: tool block text, folds and location overlays.
  - `pichat-tool-enrichment.el` and `pichat-shell-presentation.el`: pure
    derivation of tool kinds, locations and shell outcome labels; no I/O.
- **Input and navigation**, independent of the chat layer:
  - `pichat-chat-input.el`: submission, history, recovery, held input and
    attachment coordination.
  - `pichat-chat-queue.el`: Pi queue projection and recall; never resends.
  - `pichat-chat-request.el`: dialog requests of extensions, from arrival
    to a sent answer, and their review view. The view holds a capture, not
    the request. The RPC layer holds requests that arrive while a runtime
    has no chat, until a chat claims them.
  - `pichat-attachments.el`: image records, encoding and acquisition.
  - `pichat-chat-navigation.el`: turn and response selection, prompt editor,
    Markdown serialization.
  - `pichat-command-catalog.el`: command, template and skill discovery for
    the picker and completion; `pichat-chat-completion.el` owns the
    source-scoped cache.
  - `pichat-completion.el`: minibuffer completion categories and history
    variables shared by the domain readers; no PiChat dependencies.
- **Diagnostics**: `pichat-diagnostic.el` defines records. Domain modules
  retain evidence; `pichat-chat-diagnostics.el` classifies and assembles it.
  `pichat-diagnostics-report.el` presents a snapshot without probing Pi or
  keeping a second record store. `pichat-chat-notices.el` owns notice
  acknowledgment; `pichat-debug.el` exposes retained data without a view.
- **Saved sessions**: `pichat-sessions.el` owns Session History and saved-file
  services. `pichat-archive.el` owns archive discovery and normalization
  without Consult; `pichat-consult.el` consumes only normalized records and
  loads on demand once `pichat-sessions-use-consult` is set.
- **Launch and runtime management**: `pichat.el` owns the registry,
  runtime lifecycle orchestration and launch draft; `pichat-presets.el`
  resolves startup settings. `pichat-reconfigure.el` owns the restart
  draft and replaces processes through lifecycle operations. The manager
  and its Actions menu consume registry records via public functions;
  closing a manager or preview does not change a runtime.
- **Tools and bridge**: `pichat-tools.el` owns Emacs tool definitions and
  approval policy; `pichat-tool-selection.el` represents startup selection.
  `pichat-tool-discovery.el` and `pichat-mcp-discovery.el` return
  target-specific catalogues, not runtime authority. `pichat-tool-picker.el`
  owns discovery for the Tools list while it is open. The new process must
  confirm its selection via `pichat-tool-runtime.el`; catalogue data cannot
  establish readiness. `pichat-tool-bridge.el` gates declarations and calls
  on the owning runtime's selection and policy. The Pi extensions in
  `bridge/` implement the Pi-side exchange; they do not own approvals.
  A tool that answers later keeps its deferral in `pichat-tools.el`; the
  bridge transport supplies the reply path bound to the asking process,
  and the chat tells the tool why it stopped waiting (abort, settled,
  ended). Stopping to wait never cancels the tool's work by itself.
  Release-specific behavior is in [PI_COMPATIBILITY.md](./PI_COMPATIBILITY.md).
- **External prompts** (`pichat-external.el`): binds one chat for a transport
  outside PiChat, orders its prompts and matches each answer to its prompt.
  It uses the Jobs conversation checks, owns no connection and stores
  nothing.
- **Jobs**:
  - `pichat-job-core.el`: storage and admission; manual, scheduled and
    follow-up submissions share one run constructor and queue. Which runs
    may overlap (one per job, one per workspace, or independent) is
    decided there, from records only. Turn-taking compares workspaces
    loosely (same root, or same repository and name); the recheck before
    a run starts compares them strictly. A run on a task reserves its
    task's workspace for its run chain: its after-run step and the
    corrections that step requests go before other waiting runs, and a
    second request for an unfinished task is refused with that task's run
    in the same transaction that would have queued it. A run started from
    a chat may defer its after-run job: its stop records the envelope and
    queues nothing, and `pichat-job-dispatch-deferred` queues the captured
    job at most once, in one transaction. Jobs decides only whether a run
    may be dispatched; when to dispatch is the caller's policy (for plans,
    user configuration).
  - `pichat-job-task.el`: the task adapter registry. Adapters (in user
    configuration, for example plans) are named by authored job ID and
    resolve run input to a task key, label and workspace; Jobs stores the
    result and asks the adapter again before a work run starts. It knows
    no task domain and owns no store.
  - `pichat-job-workspace.el`: verified local jj workspace identity from
    jj's metadata files (workspace name, membership in the repository's
    current operation, registered path and a per-creation stamp); reads
    local files only, with file name handlers disabled, runs no process
    and owns no store.
  - `pichat-job-executor.el`: runtime orchestration and timer wakeups.
  - `pichat-job-launch.el`: launch settings capture and dispatch checks.
    Global jobs retain a local project policy. Core binds a copy to the
    selected project's identity before admission; the executor uses the
    same binding before calling task adapters. The run and its after-run
    snapshot own the concrete settings, not the current buffer.
  - `pichat-job-followup.el`: pure follow-up policy; requires no store,
    executor or UI. Follow-up dispatch joins the originating store
    transaction.
  - `pichat-job-schedule.el`: timing data and next occurrence from an
    explicit instant; owns no store, clock or timers.
  - `pichat-jobs.el`: list, reports and the shared composer;
    `pichat-job-schedule-ui.el` the timing menu.
  - `pichat-job-conversation.el`: live-conversation captures and outcomes,
    without acquiring or stopping a runtime.
  - `pichat-job-definition.el` parses authored files and discovers sources.
    `pichat-job-import.el` prepares and commits against a caller-supplied
    store without starting an executor. `pichat-job-definition-ui.el`
    owns the import review; discovery and inspection never save or run.
- **Questions** (`pichat-subagent.el`): captures the selection or a diff
  and submits a one-off job run through public Jobs functions. It owns no
  store: the run's instructions are the only copy of what was shared, and
  the diff is read back from them. It watches the runs it asked, in
  memory, only while they are unfinished. Questions a chat asks remember
  that chat's address in memory; status, cancellation and the end notice
  (`pichat-chat-add-notice`) require the same chat, process and source
  generation. A question the chat's agent waits for keeps its reply
  function and timer there too, in memory, until it answers, hands over
  to the notice, or the chat stops waiting; the questions of one
  comparison share that wait. A comparison queues one inline run per
  question and leaves scheduling to Jobs' run limit; tries do the same
  with an editing preset. The jj workspaces added for compared questions
  and tries are remembered by run in memory and in a record file beside
  each workspace, the only state that outlives a restart; they are
  removed automatically only after their run finished, when they still
  hold exactly the recorded files, and otherwise only by an explicit
  command. A try never runs without a workspace of its own.
  `pichat-subagent-tools.el` registers the Questions tools and loads the
  module on first call. `pichat-changes.el` captures a jj or Git
  repository's changes, adds and removes jj workspaces for them, and
  takes a workspace's edits into the checkout, with bounded, synchronous
  commands that read only their own output; it depends on no other
  PiChat module.
- **Optional integrations** (`pichat-evil.el`, `pichat-consult.el`,
  `pichat-artifacts-embark.el`) load only with their dependency and change
  nothing until enabled: `pichat-evil-setup`,
  `pichat-sessions-use-consult` with `pichat-consult-embark-setup`, and
  `pichat-artifacts-embark-setup`. Markdown faces in chats need
  `pichat-chat-render-markdown`.
