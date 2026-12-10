# PiChat architecture

For agents and contributors: what each layer owns, what it may depend on,
and where state lives. Mechanism detail is in each file's Commentary; terms
follow [GLOSSARY.md](./GLOSSARY.md); user-facing behavior is in
[README.md](./README.md).

## Sources of truth

- **Settled transcript**: Pi's persisted active-branch entries. After the
  agent settles, an incremental `get_entries` sync builds and checks a new
  canonical transcript, then replaces the canonical region and clears the
  live tail. A failed sync keeps the visible live result and shows a
  not-synchronized status.
- **Live transcript**: RPC events feed a live draft scoped to one process
  generation while the agent runs. Updates are coalesced; final messages
  flush at once. Live edits never enter prompt undo history.
- **Source rebinding** invalidates caches, requests, timers and callbacks
  before new state is accepted.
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
  modules define their tools in the registry; a runtime exposes only the
  tools its selection names. `test/pichat-test-inert-load.el` checks this.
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

- `pichat-jobs-file`: versioned JSON, replaced atomically, mode 0600, with a
  foreign-change check instead of a lock. 16 MiB limit.
- `<pichat-jobs-file>.evidence/`: content-addressed run evidence (exact
  answer, run-end leaf, structured active-branch entries), 8 MiB per run.
  Older Markdown-only evidence stays readable.
- `pichat-approval-policy-file`: Always allow and deny rules.
- `pichat-saved-presets` and `pichat-recent-extensions`: Custom variables,
  written only for that variable and refused when `custom-file` changed.
- Everything else (runtimes, recoverable submissions, notices, aliases,
  chain notifications) lives only in memory.

## Chat buffer regions

A chat buffer has, top to bottom: persistent extension status, the canonical
transcript, the live tail, transient status, extension widgets and the
prompt. Extension notifications render as local, unpersisted content where
they arrive. Dialog-like extension requests queue and become interactive
only when their chat is selected.

## Dependency direction

Lower layers never require higher ones. Callers pass context (source
identity, markers, callbacks) down explicitly.

A name with a double dash is private to its module. Each file is a module
of its own, except these modules of several files, whose files may share
such names:

- Chat: `pichat-chat.el`, `pichat-chat-input.el`, `pichat-chat-queue.el`,
  `pichat-chat-navigation.el`, `pichat-chat-tool-ui.el`,
  `pichat-chat-user-ui.el`, `pichat-attachments.el`.
- Jobs: `pichat-job-core.el`, `pichat-job-executor.el`,
  `pichat-job-launch.el`, `pichat-job-followup.el`,
  `pichat-job-schedule.el`, `pichat-job-conversation.el`, `pichat-jobs.el`,
  `pichat-job-schedule-ui.el`, `pichat-job-tools.el`,
  `pichat-job-definition.el`, `pichat-job-import.el`,
  `pichat-job-definition-ui.el`.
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
  - `pichat-attachments.el`: image records, encoding and acquisition.
  - `pichat-chat-navigation.el`: turn and response selection, prompt editor,
    Markdown serialization.
  - `pichat-command-catalog.el`: command, template and skill discovery for
    the picker and completion; `pichat-chat-completion.el` owns the
    source-scoped cache.
  - `pichat-completion.el`: minibuffer completion categories and history
    variables shared by the domain readers; no PiChat dependencies.
- **Diagnostics**: `pichat-diagnostic.el` is a pure record vocabulary;
  domain modules supply sections; `pichat-chat-diagnostics.el` owns
  classification and the report; `pichat-chat-notices.el` owns notice
  acknowledgment.
- **Saved sessions**: `pichat-sessions.el` owns Session History and saved-file
  services. `pichat-archive.el` owns archive discovery and normalization
  without Consult; `pichat-consult.el` consumes only normalized records and
  loads on demand once `pichat-sessions-use-consult` is set.
- **Launch**: launch and reconfiguration UI live in `pichat.el` and
  `pichat-reconfigure.el`.
- **Jobs**:
  - `pichat-job-core.el`: storage and admission; manual, scheduled and
    follow-up submissions share one run constructor and queue.
  - `pichat-job-executor.el`: runtime orchestration and timer wakeups.
  - `pichat-job-launch.el`: launch settings capture.
  - `pichat-job-followup.el`: pure follow-up policy; requires no store,
    executor or UI. Follow-up dispatch joins the originating store
    transaction.
  - `pichat-job-schedule.el`: timing data and next occurrence from an
    explicit instant; owns no store, clock or timers.
  - `pichat-jobs.el`: list, reports and the shared composer;
    `pichat-job-schedule-ui.el` the timing menu.
  - `pichat-job-conversation.el`: live-conversation captures and outcomes,
    without acquiring or stopping a runtime.
  - `pichat-job-definition.el`, `pichat-job-import.el` and
    `pichat-job-definition-ui.el`: authored job files, their import into
    the job store and its review, rendered like Jobs reports.
- **Optional integrations** (`pichat-evil.el`, `pichat-consult.el`,
  `pichat-artifacts-embark.el`) load only with their dependency and change
  nothing until enabled: `pichat-evil-setup`,
  `pichat-sessions-use-consult` with `pichat-consult-embark-setup`, and
  `pichat-artifacts-embark-setup`. Markdown faces in chats need
  `pichat-chat-render-markdown`.
