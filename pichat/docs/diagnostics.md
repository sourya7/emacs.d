# Diagnostics

When a runtime misbehaves, the diagnostics report shows what PiChat knows
about it. Terms follow [GLOSSARY.md](../GLOSSARY.md).

## The report

Open it with any of:

- `M-x pichat-show-diagnostics`;
- **Diagnostics** in the chat's `C-c C-a` menu;
- `D` in the runtime manager (Evil `g D`);
- **Actions → Diagnostics** in a job run report.

The report is a **snapshot of what PiChat retained**, not a live health
check. Opening or refreshing it sends nothing to Pi and checks no files.

- **Overview**: one row each for runtime, process, RPC, Pi session (ID,
  persistence, saved file path), configuration and execution context.
  Abnormal values are highlighted; missing ones are listed on one
  **Unavailable** row.
- **Problems**: recorded failures and compatibility notices by area. "none
  retained" means nothing was recorded, not that all is well.
- **Evidence**, folded: launch arguments, startup tool selection, stderr,
  recent RPC events, the stored system prompt and PiChat's appended prompt.
  Events are a bounded recent subset, not a full trace.

| Key         | Does                     |
|-------------|--------------------------|
| `TAB`/`RET` | fold or unfold a section |
| `g`         | refresh (Evil `g r`)     |
| `q`         | return                   |

**Review before sharing:** the report can contain prompts, paths and
credentials.

Limits: `pichat-diagnostics-record-limit` and `pichat-rpc-event-log-limit`
lower how many failures and events are kept (at most 20 and 512);
`pichat-diagnostics-view-value-limit` cuts long values in the view.

## Notices in the chat

A new failure shows a notice in the chat for 5 seconds
(`pichat-diagnostics-notice-timeout`; nil keeps it until dismissed).
`C-c C-0` dismisses all notices. Dismissing never deletes the record from the
report.

## Setup helpers

- `M-x pichat-diagnostics-probe-pi` runs the target's `pi --version`. It does
  not check login, models or RPC.
- `M-x pichat-diagnostics-open-interactive-pi` opens a terminal running `pi`
  for `/login`, `/model` and `/settings`. Wrappers and containers need
  `pichat-diagnostics-interactive-command`. For SSH targets, run `pi` on the
  host yourself.
- `M-x pichat-diagnostics-open-settings` visits the runtime's Pi settings
  file.
- `M-x pichat-diagnostics-customize` opens the `pichat` Customize group.

None of these runs automatically, and the report never repairs or restarts
anything.

## Inspecting from Lisp

`pichat-debug.el` returns the same retained state as Lisp data, for `M-:` or
an agent using `emacsclient --eval`. Each function takes a runtime ID or a
chat buffer, and none sends RPC, starts a process or changes state.

- `pichat-debug-runtimes` and `pichat-debug-runtime`: a plist per runtime
  with its chat, state, model, preset, Pi session, saved file and queues.
- `pichat-debug-events RUNTIME &optional COUNT FULL TYPES`: the last COUNT
  (10) RPC events, summarized. FULL returns them raw. Streaming updates and
  display-only extension requests are skipped unless TYPES is t or a list of
  event types.
- `pichat-debug-tail RUNTIME &optional CHARS` and `pichat-debug-stderr`: the
  last CHARS (2,000) characters of the chat buffer or of Pi's stderr.
- `pichat-debug-diagnostics RUNTIME`: the report's problem summaries.

For the conversation itself, use `pichat-chat-tools-read`. Results can
contain prompts, paths and credentials.
