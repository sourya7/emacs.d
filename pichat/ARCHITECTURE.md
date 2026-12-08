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

## Chat buffer regions

A chat buffer has, top to bottom: persistent extension status, the canonical
transcript, the live tail, transient status, extension widgets and the
prompt. Extension notifications render as local, unpersisted content where
they arrive. Dialog-like extension requests queue and become interactive
only when their chat is selected.

## Dependency direction

Lower layers never require higher ones. Callers pass context (source
identity, markers, callbacks) down explicitly.

- **Backend contract** (`pichat-backend.el`): backend interface as generic
  functions, capability checks and scope identity, without Pi RPC.
  `pichat-backend-pi.el` delegates to the RPC layer. Pi-only controls are
  rejected by capability checks before side effects.
- **Chat orchestration** (`pichat-chat.el`): the mode and event handling. It
  consumes the presentation modules below; they never require it or mutate
  its state implicitly. It owns source-scoped presentation tables and the
  projection transactions that update the buffer.
- **Presentation modules**, independent of the chat layer:
  - `pichat-display.el`: shared faces and display options.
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
- **Diagnostics**: `pichat-diagnostic.el` is a pure record vocabulary;
  domain modules supply sections; `pichat-chat-diagnostics.el` owns
  classification and the report; `pichat-chat-notices.el` owns notice
  acknowledgment.
- **Saved sessions**: `pichat-sessions.el` owns Session History and saved-file
  services. `pichat-archive.el` owns archive discovery and normalization
  without Consult; `pichat-consult.el` consumes only normalized records and
  loads on demand.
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
- **Optional integrations** (`pichat-evil.el`, `pichat-consult.el`,
  `pichat-artifacts-embark.el`) load only with their dependency.
