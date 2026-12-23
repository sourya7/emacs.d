# Launching runtimes

A runtime is a Pi RPC process with its chat. This guide covers starting
runtimes, changing a running one and managing them all. Terms follow
[GLOSSARY.md](../GLOSSARY.md).

## Quick start

- `M-x pichat` opens the preferred runtime for the current project, or the
  global one outside a project, and starts it if needed.
- `M-x pichat-global` does the same for the global scope.
- `M-x pichat-launch`, or `C-u M-x pichat`, opens the launcher.

Each scope has at most one preferred runtime (marked `★` in the manager). The
launcher can start **independent** runtimes beside it, which never replace
the preferred one unless you say so.

## The launcher

The launcher starts with nothing set; it does not remember earlier choices.

| Key   | Choice          | Effect                           |
|-------|-----------------|----------------------------------|
| `g`   | Global          | global scope, not the project    |
| `n`   | Independent     | start another runtime            |
| `t`   | Target          | local or an SSH target           |
| `e`   | Ephemeral       | do not save the conversation     |
| `m`   | Model           | model for this runtime only      |
| `k`   | Thinking        | thinking level for this runtime  |
| `p`   | Preset          | named tools and prompts          |
| `x`   | Tools           | choose individual tools          |
| `l`   | Extensions      | extra Pi extensions              |
| `s`   | Conversation    | saved session to load            |
| `r`   | Reconfigure     | edit this chat's runtime instead |
| `c`   | Save preset as… | save the choices as a preset     |
| `RET` | Open / launch   | open a chat or start a runtime   |

- Pressing `m` or `s` again clears the choice. To clear `k`, see
  [Thinking](#thinking).
- With nothing set, `RET` reuses the preferred runtime, or returns to the
  chat you opened the launcher from if it matches the scope and target.
- Choices compose: `g e m k` starts an independent, ephemeral, global runtime
  with the chosen model and thinking level.
- Choosing a preset (even `manual`), a model, tools, extensions, a saved
  session, a thinking level, `n` or `e` makes the launch independent. A
  staged level, including `off`, is enough by itself. Changing the preset
  clears staged Tools, model and thinking choices; choose the `default` preset
  again to reuse the preferred runtime.
- `p`, `x` and `l` are covered in [Presets and tools](./presets.md).

### Models

`m` lists the models available at the target. You can also type an unlisted
`provider/model-id` if its provider is listed; Pi then guesses its metadata
from another model, so define it in `~/.pi/agent/models.json` when context
size or cost matters. Stage a thinking level with `k` instead of adding a
Pi `:LEVEL` suffix to an unlisted model ID.

The chosen model applies to this runtime only. Changing the model from the
chat's mode line instead uses Pi's `set_model`, which also makes it Pi's
default for future processes.

`M-x pichat-select-default-model` sets `pichat-default-model`, passed as
`--model` to new runtimes; `C-u` clears it.

### Thinking

`k` stages a Pi thinking level for a new runtime: `off`, `minimal`, `low`,
`medium`, `high`, `xhigh` or `max`. It works with or without a staged model.
Pi may clamp the level to what the model supports, for example to `off` on a
non-reasoning model. PiChat compares the reported level once after startup:
if it differs from the staged level, one message names both and the runtime
stays running. An absent or malformed reported level is shown as `unknown`.

Press `k` again to clear a staged level when `transient-prefer-reading-value`
is disabled. When it is enabled, `k` reopens the minibuffer prompt: delete
its input and press `RET` on the empty prompt to clear the level. Clearing
Thinking removes only its own reason for an independent launch. Other
choices that require an independent runtime still do so.

Changing the level in chat with `C-c C-t` or `pichat-chat-set-thinking-level`
changes the current Pi session's level, not the runtime's startup request.
Pi reapplies that request each time you switch to a saved session, start a
new Pi session or fork in the same runtime. This can replace a live change
or a saved session's recorded level, and the resulting level is still
subject to model clamping. The startup request does not change Pi's saved
default level.

A saved preset does not include the thinking level. `c` (**Save preset as…**)
leaves it out and keeps the staged level for this launch.

### Loading a saved session

`s` opens the saved-session picker; the choice is staged, not loaded. `RET`
then starts a new independent runtime and loads it.

- The session must be on the same target. For an SSH target, open the
  launcher from a chat on that target.
- If another runtime already hosts that saved session, you are offered to
  open that runtime instead. PiChat cannot see Pi processes it did not start.

### Startup options

`pichat-pi-extra-args` and `pichat-pi-extra-env` apply to Pi processes that
PiChat starts. `pichat-pi-extra-env` leaves Emacs's own environment intact.
See [Presets and tools](./presets.md#prompts) for startup prompts and
[Remote runtimes](./remote.md) for target settings.

Session History, saved-session opens, launches and pickers can take a
moment. If you move away or enter the minibuffer, PiChat leaves your windows
alone: the echo area names the result buffer, and deferred prompts wait for
you to return to the buffer that requested them. For placement settings,
see [Display](./extending.md#display).

## Reconfiguring a runtime

From a chat, open the launcher and press `r` to open reconfiguration.
`p`, `m`, `x` and `l` edit the restart draft, starting from the runtime's
current preset, Tools, model and added extensions. Press `r` again to return
to the launcher. Switching keeps both drafts separate.

- `RET` reads **No changes · keep runtime**, or **Restart · …** with the
  changes. Confirming stops Pi, starts it with the new settings and loads
  the same saved Pi session again. The runtime keeps its number, chat and
  unsent draft.
- If the restart fails after Pi stopped, the chat shows the last transcript
  read-only. From the chat, open the launcher and press `r` for recovery.
  In recovery, press `r` to retry the requested settings, `o` to restore the
  previous settings or `l` to leave the runtime stopped.
- A runtime that has not saved any conversation yet gets a fresh Pi session.
- If you launched with a thinking override, restart and recovery use the
  live level Pi reported before the restart, not the original request. A
  successful restart keeps that level as the startup override. If Pi cannot
  report a valid level, PiChat leaves the original process running. Runtimes
  launched without an override do not gain one.

Restart is refused, with the reason under Action, when the runtime is busy,
ephemeral, owned by a job, not synchronized, or started through a complete
`pichat-rpc-command` wrapper. On SSH it needs a Linux target; see
[Remote runtimes](./remote.md).

## Limits of complete command wrappers

When `pichat-rpc-command` is a complete command, such as a `docker run`,
PiChat cannot safely add arguments to it. Ephemeral launches, run-local
models, run-local thinking levels, added extensions and presets that change
tools or prompts are then refused. Use the `standard` preset and leave
`pichat-append-system-prompt` nil, or put the flags in the command.

## The runtime manager

`M-x pichat-session-manager` lists every runtime retained in this Emacs:
live, stopped and failed. Columns appear as width allows: preferred `★`, ID,
Name, Status, Project, Preset, Target, Model, Pi session ID, backend and
storage. A `!` after the status, as in `running!`, means the runtime waits
for your input. `i` shows what it asks and `v` opens the request in full; see
[Requests from Pi extensions](./chat.md#requests-from-pi-extensions).

| Key   | Does                                             |
|-------|--------------------------------------------------|
| `RET` | open the runtime's chat                          |
| `a`   | open the Actions menu (Evil `g a`)               |
| `C-o` | toggle a preview of recent messages (Evil `z v`) |
| `i`   | show the row's full values (Evil `g i`)          |
| `v`   | review the request waiting for you (Evil `g v`)  |
| `n`   | start an independent runtime in a recent project |
| `N`   | start one in the selected runtime's scope        |
| `+`   | open the launcher                                |
| `b`   | open a saved session in a new runtime            |
| `e`   | name the Pi session                              |
| `k`   | stop the runtime                                 |
| `d`   | forget a stopped or failed runtime               |
| `m`   | make the runtime preferred for its scope         |
| `D`   | show diagnostics                                 |
| `g`   | redraw (does not contact Pi)                     |
| `q`   | quit the manager window                          |

Actions uses the list's keys for shared commands, including preview.
Press `C-g` to leave Actions without quitting the list.

- `k` asks first for an ephemeral runtime or a running turn.
- Unnamed runtimes get a two-word alias, such as `calm fox`, for this Emacs
  session. It is never saved as a Pi session name.
- Narrow windows shorten cells and hide columns. `i` shows every column of
  the row in full in the echo area, and the text stays in `*Messages*`.
  The preview's first line is the full name.
- In the preview, `e` toggles between a side window and a full window, `g`
  refreshes and `q` closes. To restore the layout from before expansion,
  press `e` again before quitting.
  `pichat-session-manager-preview-max-entries` bounds the preview.
- Stopped and failed runtimes stay listed until you forget them. Job runs
  that complete are forgotten automatically; see [Jobs](./jobs.md).
- Closing the manager never stops a runtime.
- See [Display](./extending.md#display) to control where chats open.
