# Chat

A chat buffer shows one runtime's conversation and has a prompt at the
bottom. This guide covers sending messages, the transcript display and the
views opened from a chat. Terms follow [GLOSSARY.md](../GLOSSARY.md).

## Buffer names and the header

PiChat buffer names start with `*pi`. Lists and views use names such as
`*pi Jobs*` and `*pi Report: Run RUN-ID*`. To control where they open,
use [display categories](./extending.md#display).

Chat buffers are named `*pi: PROJECT N*` for project runtimes and `*pi: N*` for
global ones. `N` is the runtime number, the same as the ID in the runtime
manager. It stays the same when the runtime loads another Pi session and is
not reused until Emacs restarts.

The header line shows the runtime working directory on the left and context
window use on the right. In narrow windows the path shortens and optional
parts drop out; context use is kept. Its face changes as the context fills.
A total labelled **Requests** counts accumulated requests, not context.

- `pichat-chat-header-show-directory` and
  `pichat-chat-header-show-percentage` hide or show parts of the header.
  Set them globally or buffer-locally.
- An extension's `usage` status appears beside context use when it fits.
- To add your own header segments, see [Extending PiChat](./extending.md).

The mode line shows the model and thinking level as `MODEL.THINKING`, the
runtime state and queue counts. Click the model to change it, or the
thinking suffix (such as `.H`) to cycle levels; `C-c C-m` and `C-c C-t`
do the same from the keyboard.

`C-c ?` (**Actions → Status details**) shows in the echo area what the
header and mode line shorten or keep in tooltips: the full working
directory, status, model, thinking levels, context use, the `usage`
status and every header segment. The text also stays in `*Messages*`.

## Sending

| Key                 | Does                                          |
|---------------------|-----------------------------------------------|
| `RET`               | send; while the agent runs, queue a follow-up |
| `M-RET`             | send as a steering message                    |
| `S-RET`             | insert a newline                              |
| `C-c C-k`           | abort; queued messages return to the draft    |
| `C-c C-f`           | read a follow-up message in the minibuffer    |
| `M-<up>`/`M-<down>` | browse earlier prompts                        |
| `C-c C-,`           | edit the draft in a compose buffer            |
| `C-c C-x`           | pick a Pi command, template or skill          |
| `C-c C-o`           | compact the context                           |
| `C-c C-n`           | start a new Pi session in this runtime        |
| `C-c C-e`           | name the Pi session                           |
| `C-c C-m`/`C-c C-t` | cycle the model / thinking level              |

- At the start of the prompt, type `/` and complete with
  `completion-at-point` to insert a Pi command, template or skill.
- Typing `/compact` sends ordinary text; use `C-c C-o` to compact.
- `M-x pichat-chat-steer` reads a steering message in the minibuffer.
  `M-x pichat-chat-set-steering-mode` and `pichat-chat-set-follow-up-mode`
  choose how Pi delivers queued messages.
- In the compose buffer, `C-c C-c` puts the text back in the prompt without
  sending and `C-c C-k` discards it. Its header line names both keys.
- `M-x pichat-chat-set-thinking-level` picks a thinking level the model
  supports.
- `C-c C-n` asks for confirmation only for an ephemeral runtime or while a
  run is in progress.

### The queue panel

While messages wait, a panel above the prompt lists them, marked **held by
PiChat** or **queued in Pi**, with their kind and image count.

- PiChat holds messages you send while Pi compacts outside a run, and sends
  them in order once compaction succeeds. If compaction fails or is aborted,
  they become recoverable submissions instead.
- `C-c C-y` with an empty draft brings back, in order: a failed or uncertain
  submission, then the newest held message, then everything queued in Pi.
- On a panel row, `RET` recalls it and `d` deletes a held message. `RET` on a
  queued-in-Pi row recalls the whole Pi queue, because Pi can only clear it
  all at once.
- Recall refuses a non-empty draft instead of overwriting it.
- `M-x pichat-chat-discard-recoverable-submissions` drops saved recovery
  drafts.

Recoverable submissions last while the runtime is retained in the manager,
including after the chat is closed. They are lost when you forget the runtime
or exit Emacs. Nothing held is ever sent to a different Pi session.

### Images

| Key       | Does                                                         |
|-----------|--------------------------------------------------------------|
| `C-c C-i` | attach a PNG, JPEG, GIF or WebP file                         |
| `C-c C-u` | attach the clipboard image (`wl-paste`, `xclip`, `pngpaste`) |
| `C-c C-j` | take and attach a screenshot                                 |
| `C-c C-q` | remove one pending image                                     |

- `M-x pichat-chat-clear-attachments` removes all pending images.
- `pichat-attachments-max-count`, `pichat-attachments-max-file-bytes`
  and `pichat-attachments-max-total-bytes` bound them.
- A prompt with images and no text is refused unless
  `pichat-attachments-allow-image-only-prompts` is set.
- Clipboard reads time out after `pichat-attachments-clipboard-timeout`
  seconds; `C-g` cancels.
- Pi's queue keeps only text. When you recall or abort, PiChat restores
  images only where the text matches its own copy unambiguously, and says so
  when it could not.

## Requests from Pi extensions

A Pi extension can ask you something, such as whether a command may run, and
Pi waits for the answer. The mode line counts waiting requests as `UI:N`, and
the runtime manager marks the runtime with `!`. A request is shown only once
you are in its chat.

- A question that fits one minibuffer line opens there. `C-g` cancels it,
  which tells the extension that you gave no answer.
- A longer or multiline question waits in a panel above the prompt, which
  shows its first line. `RET` on that line, `C-c C-a v` or
  `M-x pichat-chat-review-request` opens the full text.

| Key in the review | Does                                          |
|-------------------|-----------------------------------------------|
| `a`               | read your answer and send it                  |
| `k`               | cancel the request, after asking (Evil `g k`) |
| `g`               | redraw (Evil `g r`)                           |
| `q`               | close the review, leaving the request waiting |
| `?`               | list the keys (Evil keeps its search)         |

- Closing the review or pressing `C-g` at the answer prompt sends nothing.
- Requests are handled in the order they arrived. One that waits for a review
  holds back later ones.
- If a prompt or reply fails, the request stays in the panel, marked
  **failed**. PiChat does not send an answer again by itself. Review the
  request to answer once more. A failed call of an Emacs-defined tool can only
  be cancelled, because the tool may have run.
- Aborting does not answer a request. Pi may finish the abort only after you
  answer or cancel it.
- A review opened before the runtime loaded another Pi session or restarted
  cannot answer. Open it again.

## Reading the transcript

- **Your messages** and the prompt start each line with a `▌` bar. Their
  background comes from `pichat-user-block-face` and
  `pichat-input-block-face`, which inherit the theme's `hl-line` face.
- **Long messages** you send fold; `RET`, `TAB` or a click toggles
  them, and `w` (Evil `g y`) copies the full text. Skill invocations show as
  a `▶ [skill] name` header that expands the same way.
- **Thinking and tool calls** are grouped into activity groups.
  `pichat-chat-activity-group-display` sets which are open:
  `collapsed`, `latest` (the running one) or `expanded`.
  `pichat-chat-show-thinking` hides thinking text.
- **Tool blocks** show a header when done. `pichat-chat-tool-default-display`
  sets how much: `summary`, `args` or `output`. Inline arguments and output
  are cut at `pichat-chat-max-tool-args-chars` and
  `pichat-chat-max-tool-output-chars`.
- **Assistant prose** keeps its Markdown source. For Markdown faces,
  install `markdown-mode` and set `pichat-chat-render-markdown` to `t`;
  chats opened afterwards use them.

Fold choices you make survive redisplay but reset when the runtime loads
another Pi session. Options apply on the next redisplay; `C-c C-v` repaints at
once. Folding never changes what is sent to Pi or saved.

### Transcript keys

| Key                     | Does                                             |
|-------------------------|--------------------------------------------------|
| `RET`/`TAB` on a header | fold or unfold it                                |
| `C-c C-;` or `C-c ;`    | fold or unfold the group at point                |
| `C-c C-z`               | cycle the tool between header and arguments      |
| `C-c C-d`               | show the full tool call and output               |
| `C-c C-g` / `C-c C-w`   | visit / copy the tool's file location            |
| `C-c C-l a`/`A`         | next / previous activity group                   |
| `C-c C-l t`/`T`         | next / previous tool block                       |
| `C-c C-l u`/`U`         | next / previous user message                     |
| `C-c C-.`               | jump to a running tool, request, reply or prompt |
| `C-c C-v`               | repaint from Pi's saved entries                  |
| `C-c C-h`               | render the response at point                     |

`M-x pichat-chat-copy-tool-path` copies only the path of the tool at point.
For shell tool calls: `M-x pichat-chat-copy-shell-command`,
`pichat-chat-copy-shell-output` (the complete output) and, when
`pichat-shell-presentation-enable-compilation-rerun` is set,
`pichat-chat-rerun-shell-in-compilation`, which reruns the command in this
Emacs, not where Pi ran it.

`M-x imenu` jumps to settled user turns of the active branch; `consult-imenu`
works too, without preview. `M-x pichat-chat-export-transcript-to-markdown`
exports the whole active branch, including full tool output.

## Rendered responses

`C-c C-h` opens a read-only rendered view of the assistant response at point,
or the latest one: prose only, without thinking or tools.

| Key                     | Does                                      |
|-------------------------|-------------------------------------------|
| `n`/`p`                 | next / previous response (Evil `]r`/`[r`) |
| `g`                     | render again at the current width         |
| `t`                     | go to the response in the chat            |
| `w`                     | copy the response's Markdown source       |
| `TAB`/`S-TAB`           | next / previous link, from anywhere       |
| `RET`/`w`/`?` on a link | open, copy or describe it                 |
| `q`                     | close                                     |

- The view is a snapshot; it does not follow a reply that is still streaming.
  Once the response is gone from the chat, the snapshot stays readable but
  `g`, `n`, `p` and `t` refuse.
- HTML in the answer is reduced to inert elements. Remote images are never
  fetched. Links open only for schemes in
  `pichat-response-view-safe-link-schemes`.
- If rendering fails, the view shows the Markdown source instead.

## Read-only transcript previews

Branch previews, runtime manager previews and job conversation previews show
settled messages with the same folding as a chat. They follow the chat's
display options and use the same keys: `RET`/`TAB` on headers, `C-c C-;`,
`C-c C-z`, `C-c C-d`. `M-x pichat-transcript-view-toggle-thinking` toggles
thinking in one preview. Fold choices belong to the preview. Closing a
preview never stops a runtime.

## The Actions menu

`C-c C-a` opens a menu for the chat: review a waiting request, compose or
recover a draft, pick a Pi command, jump to a turn, Session History, switch
saved session, the job run chains the chat started (once Jobs runs), repaint,
export, status details and diagnostics. It acts on the chat it was opened
from. If that chat loads another Pi session or its process is replaced, the
menu refuses; open it again.

## References to code

`M-x pichat-add-reference` puts a reference into a chat draft without sending
it:

- in a file: the region's lines, or the current function, symbol or line;
- in Dired: the marked files;
- in a compilation buffer: the error's source location;
- elsewhere, or for a region of a non-file buffer: the text is written to a
  temporary `.txt` file and its path is inserted.

PiChat picks the chat in the same tab or project and asks when that is
ambiguous; `C-u` always asks. Text larger than
`pichat-reference-snapshot-large-threshold` asks first.
Temporary files go to Emacs's temporary directory, or `/tmp` on an SSH host;
set `pichat-reference-temp-directory` for containers or mapped runtimes.
PiChat does not delete these files.

## Closing a chat

Killing a chat buffer stops its runtime when `pichat-chat-stop-session-on-kill`
is set. Messages still held ask first. A chat owned by a running job cannot
be killed; cancel the job run instead.
