# PiChat

PiChat is an Emacs frontend for the Pi coding agent over Pi RPC.

## Rendering architecture

PiChat treats Pi's persisted active-branch entries as the authority for settled
transcripts.  RPC events feed a generation-scoped live draft while the agent is
running.  After settlement, an incremental `get_entries` synchronization builds
and validates a new canonical transcript before atomically replacing the
canonical region and clearing the live tail.

The chat buffer has separate persistent extension-status, canonical, live-tail,
transient status, extension-widget, and prompt regions. Extension statuses stay
below the header while conversation content grows beneath them. Fire-and-forget
extension notifications render as buffer-local, read-only conversation content
anchored where they arrive; they preserve multiline command output but are not
persisted to Pi sessions. Dialog-like extension requests are queued without
opening a minibuffer over unrelated work. The oldest request becomes interactive
only when its exact chat is selected and focused; `UI:N` in that chat's mode line
shows the queued count. High-frequency live updates are coalesced; final messages
flush immediately. Source rebinding invalidates stale caches, requests, timers,
and callbacks before new state is accepted. Failed synchronization preserves
the visible live result and shows a bounded not-synchronized status. Each live
candidate is reduced and rendered before a projection transaction; candidates
with identical text, properties, tool interaction state, decorations, and
source identity commit no buffer edit. Changed candidates are split at stable
node and tool boundaries, replace only one changed logical span, and retain
unaffected tool markers and overlays. Missing, stale, or ambiguous fragment
state falls back to exact full live-tail replacement. Safe live updates use a
private change group plus focused marker, block, overlay, and projection-state
rollback; their edits never enter prompt undo history. Canonical reconstruction,
status changes outside the live tail, and uncertain marker topology retain the
complete-display rollback transaction.

Pi skill invocations in user messages appear as compact `▶ [skill] name`
headers, with any trailing request shown as a separate user block. On a header,
press `RET` or `TAB` (or click) to expand the exact skill block and request;
repeat to collapse it. Press `w` on the header to copy the original full Pi
message (ordinary region copying copies only visible text). Explicit choices
survive repaint of the same source but reset on source rebinding. This is
display-only: Pi's message, canonical export, and saved session file remain
unchanged. Mixed image/text messages and unrecognized
skill markup retain the ordinary user display.

Ordinary submitted user messages fold after five visual lines at the narrowest
window displaying the chat. A long message ends in `…`; `RET`, terminal or
graphical `TAB`, or a click within the read-only block toggles it. Expanded
messages offer **Show less**. Short messages need no disclosure. Drafts always
remain fully expanded, including history recall, fork restoration, submission
recovery and compose-editor application. Only authoritative Pi user-message
events create submitted blocks; sending does not fabricate a local message.
Explicit choices survive streaming, settlement, same-source repaint and resize,
but reset on source rebinding (see `GLOSSARY.md`). Skill disclosures remain
separate; image indicators are never hidden by prose folding.

On a long submitted block, `w` copies the complete original message text without
display bars (not image data). With optional Evil integration, use `g y` in Normal
state; `w` retains word motion, and `RET`/`TAB` toggle only on disclosures. Chat
folding uses non-destructive display overlays: ordinary region copying includes
hidden source text and display bars, **not** the ellipsis or Show less control.
This differs from skill-header region copying described above. Canonical export,
messages sent to Pi, and saved session files are unchanged.

User messages are rendered only from authoritative Pi events.  Unknown protocol
data is normalized to bounded diagnostics rather than printed as raw objects.
Consecutive thinking and tool calls are presented in source-ordered activity
groups. Group headers summarize bounded enriched tool kinds plus visible
thinking, and can fold the whole run; expanded groups retain each tool's
independent header/arguments/output control while thinking remains an indented
child. A `toolUse` assistant stop reason is an intermediate continuation marker,
so it does not split an activity group or produce a terminal annotation. Actual
terminal stops and explicit assistant errors remain boundaries. Disabling
`pichat-chat-show-thinking` hides thinking text and thought-only groups but
retains tool activity grouping and controls.
`pichat-chat-activity-group-display` defaults to `collapsed`, which folds
activity groups, including the live tail. Set it to `latest` to keep current
live tail activity open while folding older or settled groups, or `expanded`
to open all groups. An explicit group choice overrides any policy.
Assistant prose is flush left; thinking and tool activity retain their visual
indentation without adding spaces to copied or exported transcript text.

Running tools show their available arguments and output; completed, errored,
orphaned, and settled-incomplete tools use the configured completed display
(defaulting to a folded header). `pichat-chat-tool-default-display` is the sole
completed-tool default: `summary` shows the header, `args` adds arguments, and
`output` adds bounded inline output. The obsolete
`pichat-chat-collapse-tools-by-default` setting is ignored (both `t` and `nil`);
remove it from your configuration and set the display option directly. In
particular, a former `t` no longer overrides a configured `args` or `output`.
Set the display option globally for all chats, or buffer-locally (for example
in `pichat-chat-mode-hook`) for one chat. It is read on each projection, not
captured at startup: existing unchosen tools update on the next projection or
explicit `pichat-chat-repaint` (`C-c C-v`), without restarting Pi. Explicit
per-tool choices take precedence; parent activity-group disclosure remains
independent and can still hide the whole group. No menu-owned setting is stored.
Only explicit user fold choices survive live
reprojection and transfer transactionally to matching canonical tools after
settlement. Group and tool choices are independent: closing and reopening a
group does not reset a child's selected tool view. Derived file locations appear
as actionable overlay text without changing canonical/live source text. Location records associate with matching
canonical tools by source generation and tool-call ID and remain available from
settlement until source rebinding or chat-buffer death. They are never persisted
as transcript data. Non-persisted auxiliary execution details are available only
before canonical synchronization and are explicitly reported as unavailable
afterward. Compatibility diagnostics are deduplicated and displayed as bounded
status entries.

## Read-only transcript previews

Branch previews, runtime manager previews and Jobs **Preview conversation**
share chat-style rendering of settled messages, Markdown faces, thinking,
activity groups and tool blocks. Their sources and actions remain distinct
(see `GLOSSARY.md`); none becomes a chat buffer or follows live RPC events.
Closing a preview never stops its originating runtime.

In the runtime manager preview, `e` toggles between the side pane and an
expanded regular window (`z e` in Evil Normal state). Toggling back restores
the saved window layout; `q` restores that layout and closes the preview.

These previews use the shared `pichat-chat-show-thinking`,
`pichat-chat-activity-group-display`, `pichat-chat-tool-default-display`,
`pichat-chat-max-tool-args-chars`, `pichat-chat-max-tool-output-chars` and
`pichat-chat-render-markdown` options. Markdown fontification requires
`markdown-mode`; prose remains exact Markdown source, not an SHR-rendered
response. Tool arguments/output are bounded inline; full retained text is
available in tool details.

Native controls on rendered transcript text:

- `RET` / `TAB` or mouse-1 on an activity, tool, skill or history-summary
  header — toggle its disclosure
- `C-c C-;` or `C-c ;` — toggle the disclosure at point (use plain `;`
  after `C-c` in terminals that cannot send `C-;`)
- `C-c C-z` — cycle the tool at point between header and arguments
- `C-c C-d` — show full retained tool arguments/output in a details view
- `w` on a skill header — copy the original full Pi message
- `M-x pichat-transcript-view-toggle-thinking` with point in the transcript —
  toggle thinking in this preview buffer only

Fold choices belong to the preview buffer, never the originating chat, and
reset when new input is rendered. Compaction and branch summaries are folded
by default; model/thinking-level changes and other historical records remain
in source order. Context edits show target/kind, not replacement content.
Ordinary user messages show in full, without the chat's long-message folds.
Previews provide no tool location links or path-visiting actions. Unavailable
auxiliary execution data is labelled in details. If transcript construction
rejects the entries, the preview retains its header and shows a bounded reason
instead of a second rendering.

Archive-backed Consult saved-session and related-session previews still show
bounded archive search context; they do not use this structured transcript
view. Restart snapshots and rendered response views are also unchanged.

## Chat buffer names

Chat buffers use `*pi:project:7*` for project runtimes and `*pi:8*` for
global runtimes. The integer identifies the runtime, not its loaded Pi session
(see `GLOSSARY.md`). Numbers increase across all scopes for this Emacs lifetime
and are not reused. Switching, forking, cloning, or reopening the same runtime's
chat preserves its number; restarting Emacs resets the counter.

Session names set by Pi extensions or `/name` update the runtime manager and
chat displays as soon as Pi reports the change; no manual state refresh is
needed. Clearing the name restores the manager's fallback label. Chat buffer
names remain runtime-based as described above.

## Persistent chat header

The fixed header stays visible while scrolling or composing. It shows the
**runtime working directory** (not necessarily the Emacs-visible path; see
`GLOSSARY.md`) on the left and **context-window occupancy** on the right.
Each displayed window adapts independently: paths shorten, optional information
is omitted, and token counts take precedence over optional information. Only
exceptionally small windows clip context itself. This works in desktop splits and tablet/phone-sized
windows without a wrapping dashboard, at the cost of one fixed display row.
Unknown/unavailable usage is explicit; accumulated request totals are labelled
**Requests**, never context occupancy. Warning/error faces apply above 70%/90%.

There is no duplicate scrolling title or mode-line context segment. The mode
line retains model/thinking controls, runtime state, names and queue/UI indicators.
Usage still updates at existing state/settlement/compaction boundaries, not by
polling or on every streamed token. The header does not change context accounting.

Two boolean options control the built-in presentation:

```elisp
(setq pichat-chat-header-show-directory t
      pichat-chat-header-show-percentage nil)
```

Context counts omit the `Context` prefix and percentage by default. The latest
extension `usage` status appears beside them when it fits, instead of in the
buffer body. A leading `codex `, `claude `, or `go ` is omitted; the tooltip
retains the original status text. Other extension statuses remain in the body.

Set either option to nil to hide it even when space is available. Set them globally
or buffer-locally; width fallback is automatic, with no device breakpoints.
The header is a normal `header-line-format`, which a mode hook may override.

### Optional cached information

`pichat-chat-header-functions` is a global or buffer-local ordered list of
functions taking `(SESSION WINDOW)`. Each returns nil when unavailable or a
plist: `:id` (unique symbol), `:text` (full string), optional `:compact` (short
string), `:side` (`left`, the default, or `right`), and `:priority` (number,
default 0). Right-side segments appear beside context with the same middle-dot
separator as extension usage. Higher priorities appear/admit first; ties retain
list order. Strings must be single-line, at most 256 characters.
Faces and tooltips are preserved; errors or invalid records omit only that
segment. Optional segments can never displace context, regardless of priority.

Example with a **mock account-wide cache**, not a provider/quota integration:

```elisp
(defvar my-pichat-plan-left nil) ; nil = unavailable; e.g. set to 62
(defun my-pichat-plan-header (_session _window)
  (when (numberp my-pichat-plan-left)
    (list :id 'plan-left
          :text (format "Plan left %d%%" my-pichat-plan-left)
          :compact (format "Plan %d%%" my-pichat-plan-left)
          :priority 10)))
(add-hook 'pichat-chat-header-functions #'my-pichat-plan-header)
;; After updating the cache asynchronously, request redisplay for each affected
;; runtime (SESSION is its existing pichat-session object):
;; (pichat-chat-refresh-header session)
```

Callbacks run during redisplay against cached data only: **no network, RPC,
file access, or buffer edits**. Acquisition, async cancellation and stale-result
rejection belong to the integration, not the header. `pichat-chat-refresh-header`
requests redisplay without editing transcripts or fetching anything.

Cache ownership must match the data: account-wide allowances can survive source
changes (key by account/provider if there are several); runtime-specific values
must be keyed by the supplied runtime, not the selected chat. Source-specific
values must be invalidated on every source rebinding, including A → B → A.
An integration can capture the existing public source guard with
`pichat-chat-draft-capture` in the owning chat, and return nil / reject async
results unless `pichat-chat-draft-current-p` still holds. Using that guard for
cached presentation does not edit or submit a draft. Buffer-local configuration
alone does **not** make a cache source-scoped. Subscription allowance must stay
labelled separately from context-window occupancy. No quota backend, timers,
cache registry, or general widget framework is supplied.

## Markdown source and rendered responses

The interactive chat buffer keeps assistant Markdown as exact visible source.
Completed assistant prose receives theme-aware Markdown faces when
`markdown-mode` is available, but PiChat does not replace links, pipe tables, or
other markup with custom inline displays. Streaming prose remains unfontified
until its existing final-message boundary. Chat buffers use
`visual-line-mode` and wrap at the window edge without `visual-fill-column`.
Thinking and tool activity keep their independent folding behavior.

Use `C-c C-h` or `M-x pichat-chat-view-response` for a rendered, read-only
snapshot of a settled canonical assistant response. If point identifies a
canonical assistant message, PiChat selects that response; otherwise it selects
the latest canonical assistant message. Selection and extraction read the
canonical transcript model rather than folded, truncated, fontified, or
overlaid buffer display. The snapshot concatenates that response's exact prose
segments in source order and excludes thinking, tool calls, and tool output. A
response with no prose opens an explicit empty-response view.

Native Emacs response-view keys are:

- `g` — explicitly refresh and rerender the same canonical response at the
  current window width
- `n` / `p` — show the next / previous settled assistant response with prose
  from the same canonical transcript, skipping tool-only messages; boundaries
  leave the current snapshot unchanged
- `t` — return to the currently displayed response in its originating chat
- `w` — copy the snapshot's exact canonical Markdown
- `q` — close the response view
- `RET`, `w`, or `?` on a rendered link — open, copy, or describe its destination
  (in Evil Normal state, `w` and `?` keep Vim word motion and backward search;
  copy the link using the local `SPC m y` menu or its `M-x` command)

Response views are snapshots and do not update automatically while an assistant
streams. Navigation reuses the same view buffer and starts at the beginning of
its next response; `g`, `t`, and `w` then refer to that response. Refresh,
navigation, and return validate both the source identity and assistant node;
if the chat dies, rebinds, or the response disappears from the canonical
transcript, the existing snapshot remains readable but those operations are
rejected. Return also requires that the response is still projected in chat. Copying exact
Markdown remains available from the snapshot.

Assistant Markdown and embedded HTML are untrusted. PiChat uses the configured
`markdown-mode` conversion boundary, parses the result with libxml, retains only
a strict inert element and attribute allowlist, and renders through isolated SHR
handlers. Active or resource-bearing HTML is discarded, remote images are never
fetched, unknown elements are omitted, and unrelated SHR extension renderers are
not invoked. Only explicitly configured URL schemes in
`pichat-response-view-safe-link-schemes` (`https`, `http`, and `mailto` by
default) may be opened. Disallowed destinations remain available for explicit
copying or inspection but cannot be opened by the view. If Markdown conversion,
HTML parsing, sanitization, or SHR rendering fails—or the required conversion
support is unavailable—the view shows a labelled exact-Markdown fallback rather
than losing the response.

## Settled chat artifacts

In a chat, put point on a settled assistant prose artifact and invoke Embark
(`SPC a` in this configuration). `SPC m A` (or
`M-x pichat-chat-select-visible-artifact`) places Avy hints on visible artifact
starts and opens the selected artifact's Embark menu. Cancelling Avy leaves the
prompt and point untouched. Active regions take precedence; prompts, tool
output, streaming prose, and rendered response views are not targeted. The
optional integration lives in `user/pichat.el` and requires Embark and Avy; the
PiChat package does not require either.

- Complete backtick/tilde fences of at least three characters: `c` copies the
  exact body (default), `f` copies the exact fenced source, `e` opens a separate
  editable buffer using the fence language's mode, and `r` explicitly runs the
  body. Mode selection uses `markdown-code-lang-modes` and
  `markdown-get-lang-mode` when available, with built-in Python, JavaScript,
  shell, and Emacs Lisp aliases as fallbacks; unknown languages use `text-mode`.
  This only selects an editing mode; it does not add an execution runner.
  Fence lines are included in selection, not in the body. Unclosed and
  cross-prose fences are ignored.
- Simple `[label](destination)` links: `o` opens using the configured browser,
  `x` opens in an external browser; both allow only `http`, `https`, or `mailto`
  by default (shared with the rendered-view scheme setting). `c` copies and
  `?` inspects the destination. Complex nested/escaped Markdown
  links are deliberately not recognized.
- Pipe tables with a Markdown alignment row and equal-width rows: `c` copies
  exact source; `p` opens a separate, read-only `markdown-mode` buffer and runs
  `markdown-table-align` on its display copy. The preview adds missing outer
  pipes when needed; it never changes the chat or the source copied by `c`.
  Without `markdown-mode`, or if alignment fails, the preview retains exact
  source instead. Escaped pipes and simple backtick code spans are counted as
  cell contents; ambiguous tables are ignored.
- Single-line `$...$`, `$$...$$`, `\\(...\\)`, and `\\[...\\]`: `c` copies
  exact LaTeX; `p` opens a read-only source preview, not a TeX renderer.
  Currency-like dollar amounts are excluded conservatively.

Table and LaTeX previews retain their appropriate Markdown or plain-text
presentation; `q` closes the preview and returns to its origin without leaving
another copy behind. The separate code-edit buffer remains an ordinary editor.

Run supports Python (`python`, `python3`, `py` -> `python3`), JavaScript
(`javascript`, `js`, `node` -> `node`), shell (`sh`, `shell`, `bash` -> `sh`),
Docker-backed Mermaid (`mermaid`, `mmd`), and in-process Emacs Lisp
(`elisp`, `emacs-lisp`). Missing or unknown language
prompts for a runner; selecting an editing mode does not select a runner.
Python, JavaScript, and shell runners use an argv-based temporary script on the
captured execution host: locally for a local runtime, or through its captured
SSH/TRAMP transport and runtime working directory for SSH. A locally mounted project with SSH Pi
still runs on the SSH host. Captured code remains runnable after its chat switches
sources, stops, or closes, including from a delayed Embark action. Run never
substitutes the currently selected chat's host or directory; an unavailable
captured destination fails without a local fallback. Result handoff is separate:
`s` still requires the original chat source; otherwise copy the report.

Runner specifications declare a `:context` policy: `origin-host` for captured
host/cwd execution, `local-independent` for local temporary-workspace execution
(such as Mermaid), or `emacs` for in-process evaluation with SSH-origin rejection.
New runners must declare a policy; missing or unknown policies are rejected.
The shared dispatcher supplies the selected context; each runner retains its own
execution, permission/download, resource-limit, and cleanup controls. Its `:start`
function creates and sets up any result view before returning, so the existing
result API retains the captured handoff destination independently of execution. The result view identifies the host, cwd, code,
argv, merged stdout/stderr and exit status. Missing interpreters are checked
on the execution host. The default timeout is 120 seconds
(`pichat-artifact-runner-timeout`); `q` stops a running process and removes its
temporary script.

`pichat-artifact-runner-output-limit` (default 65,536 characters) bounds the
live preview, **not** the process. The independent
`pichat-artifact-result-share-limit` (default 4,000 characters) bounds each
section inserted into the draft. Output exceeding **either** limit spills to
a private file without stopping the process or shortening the view preview:
for example, 10,000 characters are shown in full in the view, but the agent
receives a 4,000-character excerpt and a path to the entire output. At exactly
the smaller threshold no file is needed. Limits are captured at the start of
each run so changing customization mid-run cannot leave a truncated report
without a file. Once the run finishes, the bounded report contains an excerpt
and a path Pi can read: local runtime-accessible temporary storage or the
owning SSH host's `/tmp` (a native remote path, not a TRAMP filename).
Output files remain after `s`, `q`, and session closure so Pi can read them; they are not managed or deleted by PiChat, and retention depends on the
OS's temp cleanup. Delete sensitive output explicitly when no longer needed.
Set `pichat-artifact-runner-output-directory` for a mapped/shared alternative;
unmapped local wrapper/container paths are not advertised as Pi-readable.

Spill files are private (0600), including files needed only because of the
agent-sharing limit. `pichat-artifact-runner-output-max-bytes`
(default 32 MiB) caps captured file size without killing the run: the report
explicitly marks a file **incomplete** and counts discarded bytes. A failed
capture or publication leaves a bounded preview and an error, never a false
Pi-readable path; a failed local staging file is shown only in the result view
for inspection and retained until OS temp cleanup. SSH output travels through
Emacs once before publication to remote storage; high-volume SSH runs can
therefore incur network overhead. `s` waits for completion and publication;
`w` can copy a labelled partial report while the run is active. Nothing is
sent automatically.

Mermaid fences render only on explicit `r`, using **local Docker beside Emacs**,
including when the originating Pi runtime uses SSH. No Docker, Mermaid, or
project access is needed on the remote host. Install Docker locally; the default
image is `ghcr.io/mermaid-js/mermaid-cli/mermaid-cli:11.12.0`. Customize
`pichat-artifact-mermaid-image` to use another pinned version or digest.
If the image is missing and the daemon is reachable, PiChat asks before
asynchronously downloading it. Declining leaves the source unchanged. Image
pulls use host network access; the renderer container itself has no network.
Docker checks, downloads, rendering, and cleanup are asynchronous, with bounded
logs in the result view. Each execution stage uses the runner timeout; downloads
have a five-minute timeout. Docker itself is never installed automatically.

The Docker daemon must be local (a Unix socket); remote Docker contexts and
`DOCKER_HOST` overrides are rejected. Only a private temporary workspace is
mounted, not the project or home directory. CPU, memory, process count, PNG
size, and dimensions are limited. The container is created before being started,
so cancelling during creation can wait for that operation before removing it.
Cleanup continues asynchronously after quit. If Docker does not respond,
PiChat reports the owned container and workspace for manual inspection instead
of claiming cleanup succeeded. Forcefully exiting Emacs can interrupt cleanup.
These controls are defense in depth, **not a sandbox guarantee**.

The result view shows the local PNG path and, where supported, an image preview.
A successful PNG is retained in Emacs's temporary directory after closing or
sharing the view, until OS cleanup or explicit deletion. Disposable input,
configuration, and intermediate output are removed after container cleanup.
Failed publication removes its incomplete retained copy. There is no separate
SSH preview copy and no automatic remote upload. For SSH-origin chats, `s`
shares source/status/diagnostics but does not advertise the local PNG as a remote
path. For local runtimes, a resolved PNG path can appear in the report. Sharing
never attaches an image or sends the draft automatically; remote image
publication/attachment is a separate, currently unimplemented action.

Emacs Lisp instead evaluates synchronously **in this running Emacs process**,
with access to its live packages, variables, and functions; it does not need
`emacsclient` or a daemon. Forms use lexical evaluation in a private temporary
buffer with the chat's cwd, not in the chat buffer. No major-mode hooks or
file-local variables are applied to that private buffer. The result view
shows cwd, submitted code, output written via `print`/`princ` (not minibuffer
`message` calls), and the last value, error, or quit status. Read/evaluation
errors include the condition type where useful; output printed before a failure
is retained in both the view and the bounded report for the agent. Output and
printed values are bounded by `pichat-artifact-elisp-output-limit`. This synchronous runner
has **no timeout**: an infinite loop can block Emacs, and side effects are not
rolled back on error. Emacs Lisp is rejected for SSH Pi sessions rather than
silently executing on the wrong machine; it remains local to this Emacs.

Subprocess reports shared with the agent use a compact handoff: interpreter
basename and outcome, the executed script snapshot, and combined output.
Script and output sections are fenced and bounded for sharing. An output
excerpt is labelled up front with its full-output path when available;
incomplete capture and publication failures remain explicit. Host, cwd, and
routine byte counts stay in the result view instead of repeating session
context in the report. A long script retains an explicit truncation marker;
source-file publication is not currently provided.

Runner results use Emacs's normal `pop-to-buffer` display rules (which can
create a split); after invoking `r` through Embark, focus follows the result
window. Quitting closes the owned view without disturbing unrelated windows. In every runner result view, `s` inserts a bounded labelled report
into the originating chat's existing draft for review, closes the result, and
returns to the chat; send the draft normally to share it with the agent. A
failed share leaves the result open. Nothing sends automatically or creates a
Pi tool result. `w` copies the report, including when that chat is gone or has
switched sources; `q` closes the view. Under Evil Normal state, `s` shares,
`g y` copies, and `q` closes; `w` retains Vim word motion. Customize
`pichat-artifact-result-share-limit` to change the per-section prompt limit
(`pichat-artifact-elisp-share-limit` remains an alias). **None of these runners is a sandbox:** model
code can access files, credentials, and the network or modify your system.
Elisp also has your running Emacs's privileges and state. Pi tool permissions
do not apply. Only choose `r` for code you trust.

## Module dependency direction

`pichat-backend.el` defines the backend contract, capability checks,
and backend-qualified scope identity without requiring Pi RPC. Sessions own a
backend object and opaque backend state; legacy and ordinary sessions default
to `pi`. `pichat-backend-pi.el` is a thin delegation
to the existing RPC functions. Shared lifecycle, prompt, abort, state,
transcript, stats, and owned-request cancellation paths dispatch through this
boundary, while Pi-only controls are rejected by capability checks before side
effects.

`pichat-chat.el` is the mode and event-orchestration layer. It consumes focused
presentation modules, but those modules do not require or mutate the chat
layer's state implicitly. `pichat-display.el` owns shared faces and display
options with their existing public names. `pichat-transcript-view.el` renders
settled transcripts into caller-owned read-only regions, with independent
buffer-local disclosure state and no dependency on `pichat-chat.el`. Preview
callers retain their headers, provenance, source validation and lifecycle.
`pichat-markdown-fontification.el` is a fail-open, fontification-only component: it copies face runs from a temporary
`markdown-mode` buffer onto exact completed prose and has no chat, link, table,
overlay, or cache dependency. `pichat-response-view.el` owns secure rendered
response snapshots and depends on the canonical selection API plus the common
read-only view lifecycle; chat orchestration supplies source validation and
origin callbacks explicitly, so the response module never requires
`pichat-chat.el`. `pichat-chat-input.el` owns prompt submission,
history, recovery, compaction-held input and pending/in-flight attachment
coordination without requiring the chat layer; orchestration supplies prompt
markers and compact status presentation. `pichat-chat-queue.el` owns Pi queue
projection, conservative image matching and recall-all; it never resends recalled
messages. `pichat-attachments.el` owns bounded image records, file
encoding, wire conversion, and optional acquisition adapters without knowing
about chat buffers or transcript state. `pichat-chat-diagnostics.el` owns
conservative transport/Pi-response classification, bounded session diagnostic
records, safe chat summaries, the unified report entry point, and standalone setup helpers; it
does not depend on the chat mode. `pichat-chat-notices.el` owns notice
acknowledgment and narrowly captured recovery without editing chat buffers or
deleting retained records; RPC and chat orchestration supply lifecycle boundaries.
`pichat-command-catalog.el` supplies shared command/template/skill discovery,
validated records, and ordered completion metadata for both the command picker
and CAPF, without owning a cache or action policy.
`pichat-chat-completion.el` owns the source-generation-scoped slash-command
cache and draft completion logic; chat orchestration supplies source identity
and prompt boundaries, and stale RPC callbacks cannot replace a rebound
source's cache. The picker retains its separately captured runtime/source
context and immediately submits after command selection and argument entry;
CAPF only inserts into the draft. Both use exact command names as action keys
and source/description annotations as display metadata, without requiring
Consult or Embark. `pichat-tool-enrichment.el`
depends only on path
translation and pure Lisp helpers: it normalizes partial live tool arguments,
derives presentation-only classification and locations, and performs no file
I/O. `pichat-shell-presentation.el` consumes execute-kind enrichment and Pi's
cumulative tool observations to derive command layout and distinct success,
exit, signal, timeout, and tool-error labels; it owns no chat or transcript
state. `pichat-activity-presentation.el` derives generic source-ordered activity
members, groups, identities, aggregate status, and bounded summaries without
owning buffers or protocol state. `pichat-chat-activity-ui.el` consumes that
pure model to format enriched headers and index marker-backed disclosure blocks;
it never fetches source data or edits transcript regions.
`pichat-chat-tool-ui.el` receives transcript, block, view, enrichment, and
buffer-edit context explicitly; it supplies pure specialized tool text to the
initial render pass, then indexes that final text without editing it. It owns
explicit fold replacements, details, and derived location overlays but never
requires `pichat-chat.el`.
`pichat-chat-navigation.el` owns logical turn/active-target selection, canonical
assistant-response selection and exact prose extraction, expanded prompt-editor
lifecycle, and canonical-model Markdown serialization without requiring the
chat layer; orchestration supplies source tokens, markers, block tables, and the
prompt replacement callback. `pichat-archive.el` owns exact-RPC
capability discovery, helper provenance, process execution, and protocol
normalization without depending on Consult or querying SQLite; `pichat-consult.el`
consumes only normalized archive records. Archive/Consult browsing is loaded on
demand, not by requiring `pichat` or initializing a chat or Session History.
Basic saved-session completion bypasses both modules. Rich browsing loads the
adapter at its availability check; archive discovery is independently autoloaded
and does not depend on Consult presentation. Embark actions register when both
packages have loaded, in either order. This is a dependency boundary, not a
startup-speed claim. Session History and saved-file services still share
`pichat-sessions.el`; launch/reconfiguration UI remains in `pichat.el`.
The chat layer owns event orchestration
and source-scoped presentation metadata (tool/activity/skill choices, auxiliary
details and enrichment). A shared reset/snapshot/restore boundary owns those
tables; full and focused projection transactions retain their distinct text,
marker and overlay rollback policies. Canonical caches remain chat-owned.
Canonical transcript and Pi reducer modules remain independent authorities and
never consume this ephemeral state. `pichat-diagnostic.el` supplies a pure shared
record vocabulary and formatting helpers. Domain-owned collectors supply cached,
source-validated sections to the unified diagnostics inspector; they do not
acquire a runtime or UI dependency through that shared record module.

Job storage/admission lives in `pichat-job-core.el`; `pichat-job-executor.el` owns
runtime orchestration, and `pichat-job-launch.el` captures/prepares ordinary launch
settings. `pichat-job-followup.el` supplies pure snapshot/event/prompt policy without
requiring the store, executor or UI. Manual, scheduled and lifecycle submissions
share the same run constructor, queue and admission path. Follow-up dispatch joins the
originating transition's atomic store transaction; it is not a UI change-hook side
effect. Bounded immutable context capture is shared with continuation, while their
authorization prompts remain distinct. `pichat-job-schedule.el` validates versioned
native timing data and computes the next occurrence from an explicit reference
instant; it owns no store, clock or timers. The executor owns one-shot wakeups;
core consumes an occurrence and creates its ordinary run in one transaction.
`pichat-jobs.el` owns the shared composer: explicit origin/record identity,
detached staging, per-picker/final-action ownership and nested-editor return.
Capture and admission remain separate from that presentation lifecycle.
`pichat-job-schedule-ui.el` supplies the compact saved-job timing Transient and
shared absolute-time picker. `pichat-job-conversation.el` validates exact live
conversation captures and attributable outcomes without acquiring or stopping a
runtime. The executor retains that live authority only for this Emacs lifetime;
stored provenance is not authorization to reconnect.

## Launching runtimes

PiChat requires Transient for its advanced launcher. The package requires it
explicitly and does not rely on configuration load order.

PiChat's Transient menus stack their groups in one column when a menu opens
in a frame narrower than `pichat-transient-single-column-width` (default 80
columns; 0 never stacks), for example terminal Emacs on a phone. In PiChat
menus, `<down>`/`<up>` stop at the last/first entry instead of wrapping to
the other end, so a swipe past the bottom of a tall menu (sent as `<down>`
by many phone terminals) keeps the view at the bottom, and Transient's
echo-area summary of the entry reached is not shown. Other packages' menus
are unchanged.

Set `pichat-pi-extra-env` to an alist of environment variables that every
Pi process started by PiChat should receive. Configured values override the
environment inherited from Emacs without changing Emacs's global environment:

```elisp
(setq pichat-pi-extra-env
      '(("PI_OFFLINE" . "1")
        ("PI_TELEMETRY" . "0")))
```

This applies to RPC runtimes, model listing, the diagnostic `pi --version`
probe, and interactive Pi setup. It also controls local settings discovery when
`PI_CODING_AGENT_DIR` is set. Existing processes must be restarted. Wrapper
commands receive these values in the wrapper's environment; Docker and similar
wrappers must explicitly forward them into the contained runtime.

The public launch commands are deliberately small:

- `M-x pichat` opens the preferred runtime for the current project, or the
  preferred global runtime outside a project. If none is live, it creates and
  remembers one. This is the fast default.
- `M-x pichat-global` does the same for explicit global scope.
- `M-x pichat-launch` opens a Transient for advanced launch profiles.
- `C-u M-x pichat` opens that same Transient.

The Transient starts with no switches. It does not restore saved switch values,
preventing an old ephemeral choice from being repeated accidentally. Direct
Transient launches use `pichat-launch-display-chat-function` to display the
chat (current tab by default); manager-initiated launches retain the manager's
display policy. This repository configures direct launches to use the same
optional Bufferlo-aware project-tab policy as the manager. Ordinary `pichat`
retains its current-tab display behavior.

| Key | Choice | Effect |
|---|---|---|
| `g` | Global | Use global instead of current-project scope |
| `n` | Independent runtime | Start an additional runtime instead of reusing one |
| `t` | Target | Use inferred, local, or a configured runtime target |
| `e` | Ephemeral | Start Pi with `--no-session`; implies independent |
| `m` | Model | List models and stage a listed or entered ID for this launch (implies independent); with a model staged, `m` clears it back to the preset's model or Pi's default |
| `p` | Preset | Choose a named tool/prompt preset; explicit selection implies independent and restores its model |
| `x` | Tools | Choose tools for a new independent runtime |
| `l` | Extensions | Add extensions for this launch: a path, `npm:` or `git:` spec loaded with `-e` on top of the extensions Pi discovers; checked ones imply independent. See [Added extensions](#added-extensions) |
| `s` | Conversation | Pick a saved session, or clear the staged selection |
| `r` | Reconfigure | From an owning chat, toggle between the launch draft and this runtime's restart draft |
| `c` | Save preset as… | Save the selected preset, Tools, checked extensions and model under a name; see [Saving presets from the launcher](#saving-presets-from-the-launcher) |
| `RET` | Open / launch | Open the current chat or launch with the displayed reuse policy and preset |

With no switches set, `RET` returns to the originating chat if it owns a live
runtime and the resolved scope and target match that runtime's owner scope.
This works for independent as well as preferred runtimes: PiChat simply displays
the chat without starting or changing a runtime. The `s` label shows **Current chat**
and the `RET` action shows **Open current chat**. A scope or target choice that
still matches can keep this default: for example, `g` can return to a global
chat opened in a project directory. If the matching runtime is stopped, in
error, or has a restart or recovery pending, PiChat reports why it cannot
return and falls back to the normal preferred launch. That path still refuses
to launch while a runtime in the selected scope is actively restarting.

From other buffers, including the runtime manager, or when the owner scope
does not match, the default reuses the preferred runtime for the selected scope
and target, or starts one if needed. The preset picker starts at
`default (manual)`; ordinary reuse does not require the preferred runtime to
have been created with that preset.

The switches compose. For example, `g e`, then `m` and a model, creates an
independent global, ephemeral runtime with that model. `n` alone starts an
independent persistent runtime with a fresh Pi session in the current scope.
`n`, `e`, a named preset, a Tools customization, a model override, and a staged
saved session all bypass the current-chat default. Choosing a named preset
(including `manual`) starts an **independent** runtime without stopping or
changing the preferred runtime.
Choose `default` again to restore normal reuse, unless another switch requires
an independent runtime. The manager's Preset column and the chat's `P:name`
mode-line label identify the captured startup choice. Presets belong to Emacs
runtimes, not saved Pi transcripts. Applying startup changes to an existing
runtime requires an explicit guarded restart.

`s` opens the saved-session picker directly. It stages a transport-qualified
saved session file without loading it. Press `s` again to clear the selection
and restore the default conversation choice without changing other launch
settings. Canceling the picker leaves the draft unchanged. For an SSH target,
the picker requires opening the launcher from a chat on that same target;
otherwise `s` explains why it cannot open the picker. Consult search,
related-session navigation, preview, and Embark in this selection-only context
cannot open, switch, or jump to a runtime; the built-in file picker is the
fallback. With a saved session staged, `RET` starts a new independent runtime
with the selected preset and Tools, then loads the saved Pi session and waits
for authoritative transcript synchronization. The menu keeps the choice short
and shows the saved title, ID, cwd and resolved
owner scope on their own lines above the action; loading it does not move
the process's working directory to that cwd.
Selected saved sessions require persistent storage and the same target as the
selected file. Changed target/path context, missing files, and PiChat runtimes
hosting or retaining an uncertain restart writer claim for the file block a
second writer; for a file already hosted elsewhere the choice is `Open in runtime
N:` with Open/Cancel (reconfiguration remains in that chat's launcher).
Concurrent PiChat launches reserve the file until synchronization
succeeds or fails. This Emacs-local managed-runtime check cannot detect external
Pi processes. The ordinary saved-session browser still uses its own
independent-open ownership and actions.

From the chat that owns a runtime, `r` toggles **Reconfigure** in the same
launcher. The highlighted `r` indicates restart mode; press it again to return
to launch mode. Each draft is kept as you left it while the launcher is open.
The restart draft starts from the runtime's captured preset, Tools, model and
added extensions, not the launch draft or current registry defaults. `p` resolves
the selected current preset definition, `m` stages or clears a model override,
`l` edits added extensions, and `x` edits Tools for the proposed replacement.
Scope (`g`), independent launch (`n`), target (`t`), persistence (`e`),
conversation (`s`) and **Save preset as…** (`c`) keep their usual labels but
are greyed out in reconfigure mode.
The `r` toggle is disabled outside an owning chat and while a job owns the runtime.

With no effective change, `RET` says **No changes · keep runtime** and does
nothing. With changes, it says **Restart · …**; if preflight blocks the restart,
the Action heading explains why and `RET` is disabled. Otherwise PiChat asks
for confirmation, stops the old process (confirming remote exit for supported
SSH targets), starts the validated replacement with the chosen run-local model,
reloads the same saved Pi session, restores supported settings,
and commits the transcript and configuration only after verifying the source,
active branch, settings and selected extension tools. Extension tools are checked
again after the initial saved-session reload, since Pi can replace its extension
runtime while loading the source. For a persistent **unwritten** Pi session
containing only startup model/thinking metadata (no messages, extension entries, name, or
navigation history), PiChat instead confirms fresh empty entries and restarts
into a **new Pi session ID**; the old nonexistent file cannot be reloaded. The
runtime identity, manager row, chat, unsent draft, and owner scope remain;
compose editors for the empty source are retargeted, while extension-owned
state is reset. Retry requested and Restore previous run directly, without
another confirmation. A failed post-stop attempt retains the last synchronized
conversation as a read-only snapshot. Reopen `r` from that chat for **Retry requested**, **Restore previous**,
or **Leave stopped**. A quit during the restart is handled like an error and
still propagates: before the snapshot is staged nothing is changed; afterwards
the attempt fails once, the prior startup configuration remains recorded,
and the snapshot is retained for recovery. If the error or quit comes before
PiChat asks Pi to stop, the original Pi process keeps running, local or SSH;
**Retry requested** or **Restore previous** stops it only then. A failure after
the stop request leaves a local runtime stopped. Preferred-runtime designation returns only if no newer
preference was chosen in that scope. Busy, ephemeral, unsynchronized, missing-
file with conversation history, unsupported-wrapper, and historical-active-leaf
cases are blocked before stopping Pi. An empty but named, pending, or
extension-modified session is not treated as safely disposable. SSH restart
requires verified Linux actual-Pi identity and an exit observer established
before stopping Pi; ending the transport alone is never confirmation. SSH
saved-session launch and restart use the captured target and path mappings.
See “SSH discovery and reconfiguration guarantees and limits” below for shutdown evidence,
recovery, and verification boundaries.

The built-in `manual` preset retains Pi's base prompt and selects
`read,grep,find,ls,edit,write` without adding execution restrictions to the
system prompt. It omits built-in `bash`; what the agent can do depends on its
available tools, including any separately selected extension or MCP tools. Other
built-ins: `coding` (includes bash), `review`
(read-only built-in tools), and `standard` (Pi's defaults). The old shipped
`discuss` preset is no longer registered; define your own if you relied on its
specific supplied-context instructions. Set `pichat-default-preset` to change
the creation default.
Define or replace a preset in `user/pichat.el`, for example:

```elisp
(pichat-make-preset 'manual
  :description "Inspect and edit files without built-in bash."
  :tools '("read" "grep" "find" "ls" "edit" "write"))
(setq pichat-default-preset 'manual)
```

The file must exist and be readable **by Emacs** when a new runtime starts;
PiChat sends its contents as literal text, including to SSH Pi. Prompts can be
literal strings, `(:file ABSOLUTE-PATH)`, or ordered lists of those fragments.
Resolved prompts end with a newline so Pi does not mistake literal text that
looks like a filename for a runtime-side file reference.
`:system-prompt` replaces Pi's base prompt; `:append-system-prompt` adds to it.

Set `pichat-append-system-prompt` for shared instructions across all presets,
including `manual` and `standard`. It accepts the same prompt source formats
and defaults to nil. For example:

```elisp
(setq pichat-append-system-prompt
      "Prefer bare URLs over descriptive Markdown links.
Prefer bullets unless a table materially helps comparison.
Keep tables narrow and pad columns for monospace readability.")
```

PiChat concatenates the preset's additions followed by these shared instructions
and sends one `--append-system-prompt` argument. A replacement `:system-prompt`
remains separate. The resolved text is captured in the runtime snapshot;
changing the setting or its files does not update existing runtimes. Start a
new runtime, or explicitly select the preset again with `p` in reconfigure mode
to resolve the current instructions before confirming the restart.


`:tools :default` (or omission) leaves tool selection to Pi;
`:tools nil` disables built-in tools. Explicit lists select exactly those
built-ins. Explicit-tool presets default to no explicit extension tools and
use `--no-mcp` when no MCP tool is selected. `standard` and custom presets with
inherited tools (`:default` or omission) remain Pi-controlled: they cannot use
the Tools picker or select extension tools in `:tools`. They can still load
extensions with `:extensions`, whose tools then follow Pi's own selection.
All keys and forms are listed under [Preset definitions](#preset-definitions).

In `x Tools`, the preset's built-ins are prechecked and can be deselected.
**Extension tools** are grouped by the extension that registered them, with a
separate **Pi built-in** group (see [Extension tools](#extension-tools)); MCP
tools remain grouped by server, and **Emacs-defined tools** by their registered
group (see [Emacs-defined tools](#emacs-defined-tools)). `RET` applies the draft, `q`
cancels it, `d` resets all choices to the captured preset, and `r` refreshes
discovery. `a` selects all eligible built-in, extension and MCP tools
(Emacs-defined tools are chosen per group); `n` deselects all.
`[` and `]` page longer lists.
Cancel does not change the launch/reconfiguration draft. Reset restores all of
the preset's baseline: built-ins, extension, Emacs-defined and MCP tools
(none, unless the preset declares `:mcp`). Deselecting a baseline MCP tool is a
customization: an empty MCP selection launches with `--no-mcp` rather than
falling back to the preset.
The picker configures a new independent runtime, or the captured replacement
in reconfigure mode; it never edits a live process in place.

MCP discovery connects configured servers and reports failures. Each listed
MCP tool shows its effective exposure, including per-tool overrides. Tools
with `direct`, `codemode` or `deferred` exposure are selectable when available.
Hidden, disabled, disconnected, unavailable and normalization-colliding tools
cannot be added; a checked but now unavailable row can still be unchecked.
In a server's page, `a` replaces that server's choices with all its currently
eligible tools (including other pages); `n` removes only that server's choices.
Both use exact `(SERVER . TOOL)` pairs, not a grant to future tools.

Selection keeps Pi's configured exposure: `direct` tools are offered to the
model directly, while `codemode` and `deferred` tools are not declared initially.
Either `codemode` or `tool_search` can reach either indirect exposure when the
extension tool supports MCP access. `tool_search` may later load and declare a
matching selected tool on the active branch. PiChat allowlists the exact
selected MCP tools; it does not grant access to all tools on a selected server.

PiChat reuses an explicitly selected usable access tool. Otherwise it derives
one for launch, preferring `codemode` and falling back to `tool_search`. The
MCP heading shows that requirement without checking an extension tool on the
user's behalf. The derived route is never saved in Tools customizations,
presets or jobs. Apply and launch refuse indirect choices without a usable
route. Top-level `a` explicitly selects eligible extension tools as well as
MCP tools, so an access tool selected that way is an explicit choice.

Customizations are runtime properties, not Pi session or saved-session-file
properties (see `GLOSSARY.md`). Presets reject
conflicting generic Pi tool/prompt flags before runtime creation; use `standard`
when generic Pi arguments should govern, and leave
`pichat-append-system-prompt` nil if supplying a generic appended-prompt flag.
Changes to definitions affect future runtimes only.

### Preset definitions

`pichat-make-preset` takes a name and these keys; a definition saved with
**Save preset as…** uses the same keys (see [Saving presets from the
launcher](#saving-presets-from-the-launcher)). Each key appears at most once,
and an invalid definition is refused with a message when it is made and
when it is used.

- `:description`: text shown with the preset, or nil.
- `:tools`: which tools the runtime gets.
  - Omitted or `:default`: Pi's own selection (a pass-through preset).
  - `nil`: no built-in tools.
  - A list of built-in names (`read`, `grep`, `find`, `ls`, `edit`,
    `write`, `bash`) and extension tool groups:
    - `(SOURCE "tool" ...)`: these exact tools of the extension SOURCE, at
      least one;
    - `(SOURCE . :all)`: **Include future tools**, every tool SOURCE
      registers, found by a discovery probe before a runtime launched
      from `pichat-launch` starts (other starts refuse it).

    SOURCE is the extension as Tools groups it: a spec exactly as written
    in `:extensions`, a settings package's source, or a `builtin:` path.
    Each SOURCE appears once, each tool in one group only, and built-in
    names never in a group. See [Extension tools](#extension-tools).
- `:extensions`: distinct extensions every runtime of the preset loads with
  `-e`: a path (absolute, `~`, or relative such as `./guard.ts`), `npm:` or
  a git source. A spec is one line without surrounding spaces, at most 1024
  characters, and does not start with `-`. A bare word such as
  `project_search` is refused as an old-style tool name; write a relative
  directory as `./name`. Works with any `:tools`.
- `:emacs-tools`: exact Emacs-defined tool names (see [Emacs-defined
  tools](#emacs-defined-tools)); requires an explicit `:tools` list.
- `:mcp`: exact `(SERVER . TOOL)` pairs; requires an explicit `:tools` list
  (see [Preset MCP tools and models](#preset-mcp-tools-and-models)).
- `:model`: an exact `provider/model`, or `default` (the same as omitting
  it).
- `:system-prompt` and `:append-system-prompt`: prompt sources, as above.

A tool name may be selected only once across extension groups,
`:emacs-tools` and `:mcp`.

**Upgrading old definitions.** `:extensions` used to list extension tool
names, as in `:extensions '("project_search")`. Such a definition,
programmatic or saved, is refused when made or used, with an error naming
the new form; a saved one stays listed under `p`. Move the names into a
`:tools` group under the extension that registers them, and list that
extension in `:extensions` only if Pi does not already load it. Here the
package comes from Pi settings, so `:extensions` is dropped:

```elisp
(pichat-make-preset 'project-review
  :tools '("read" "grep" "find" "ls"
           ("git:github.com/owner/project-search" "project_search")))
```

Open `x Tools` to see an extension's SOURCE: its page shows the exact source
under the label. Fix a saved definition with `M-x customize-option RET
pichat-saved-presets`, or select a valid preset, set it up again and save it
under the same name with `c`.

### Preset MCP tools and models

An explicit-tool preset can also select MCP tools by default with exact
`(SERVER . TOOL)` pairs, and pin a model for runtimes launched by naming it:

```elisp
(pichat-make-preset 'web-search
  :description "Read files and search the web through Ketch."
  :tools '("read" "grep" "find" "ls")
  :mcp '(("ketch" . "search") ("ketch" . "fetch"))
  :model "anthropic/claude-sonnet-4-5")
```

`:mcp` requires explicit `:tools`; pass-through presets cannot declare it.
Malformed, duplicate or normalization-colliding pairs, and names that overlap an
extension or Emacs-defined tool, are rejected. Before starting a new runtime,
PiChat checks the exact MCP choices from the preset or Tools customization
against the destination's catalogue (target and directory) and resolves access
for indirect choices. An ineligible choice or missing access route cancels the
launch with a message; no other MCP tool is substituted. Reusing a live
preferred runtime does not repeat the check. Complete local
`pichat-rpc-command` wrappers cannot use MCP baselines.

`:model` is an exact `provider/model` (no thinking-level suffix) or `default`,
which is the same as omitting it: Pi's normal model policy. Naming the preset
in the launcher (or a programmatic profile with no `:model`) uses its model as a
run-local model, verified at startup like `m`; an unavailable model fails
startup instead of falling back. `m` overrides it for one launch; pressing `m`
again clears the override and restores the preset's model. The launcher's
`default` preset choice keeps Pi's default model so that it can reuse the
preferred runtime, even when `pichat-default-preset` declares a model.
On restart, PiChat uses the `m` override if set, then the model of a preset
explicitly selected with `p` if it declares one, and otherwise the active model.
After reloading the saved Pi session, PiChat restores the chosen model before
the thinking level. This does not change Pi's saved default model.

### Saving presets from the launcher

To reuse a configuration, set it up in launch mode in `pichat-launch` and
press `c`. Saving is disabled in reconfigure mode:

1. Choose a preset with `p`, adjust `x Tools`, check extensions under
   `l Extensions`, and optionally choose `m Model`.
2. Press `c` (**Save preset as…**) and enter a name, such as `web-search`.
3. For a new name the preset is saved immediately. An existing name, including
   a shipped or programmatic preset, asks `Replace preset web-search?` first;
   declining changes nothing.

The launcher returns with the new name selected and the same effective tools,
prompts and model; nothing is launched. A saved preset records the effective
built-in, extension, Emacs-defined and MCP tools, the source preset's own prompt
sources (not `pichat-append-system-prompt`, which still applies to every
preset), and the model: an exact ID, or `default` for Pi's default policy.
Extensions and extension tools are saved in the [preset
forms](#extension-tools):

- `:extensions` lists the source preset's own extensions, then the extensions
  checked under **Added** in `l Extensions` (unchecked ones are not saved). A
  bare word such as `myext`, which a preset would refuse as an old-style tool
  name, is saved as the equivalent `./myext`.
- Selected extension tools keep the source preset's `:tools` groups. Other
  tools chosen in `x Tools` are saved under the group Tools showed them in:
  an added extension's spec as typed, a discovered package's source, a
  path-loaded extension's path, or a Pi built-in's `builtin:` path. Tools
  records these groups on Apply, so later discovery (for example the
  Extensions menu's) does not change them. Tools in **Unattributed** have no
  stable source, so a draft that selects them is refused.
- A group whose **Include future tools** is on is saved as `(SOURCE . :all)`,
  without the names it found; one turned off is saved as exact names.

After saving, the checked extensions are unchecked under Added (they stay
listed), since the new preset loads them itself.
Target, scope, persistence, conversation and runtime state are
not saved. Saving does not start, stop or reconfigure a runtime, or change Pi's
global model or `pichat-default-preset`. Tools Apply/Cancel stay run-local; only
`c` saves. Save several names to keep several presets; all appear under `p`.

Saved presets are stored in the `pichat-saved-presets` user option through
Emacs's Custom mechanism, in your existing `custom-file`, and reload in a fresh
Emacs whether that file loads before or after PiChat. Only that option is newly
saved: other unsaved Custom changes are not written, and text outside Custom's
`custom-set-variables` form is kept. Saving requires `custom-file` to be set
and refuses, with nothing changed, when the file's buffer has unsaved edits or
changed on disk, when the file cannot be parsed or has several
`custom-set-variables` forms, or when it holds saved settings this Emacs has not
loaded (for example, saved by another Emacs). A saved definition takes
precedence over a programmatic one with the same name, regardless of load order.
To rename or delete saved presets, edit `pichat-saved-presets` with
`M-x customize-option`.

### Extension tools

An explicit-tool preset can precheck exact extension tool names in `:tools`,
grouped by extension as `(SOURCE "tool" ...)`, and can load extensions with
`:extensions`. For example, **after configuring a trusted package
`git:github.com/owner/project-search` that registers `project_search`**:

```elisp
(pichat-make-preset 'project-review
  :description "Read files and use the configured project search tool."
  :tools '("read" "grep" "find" "ls"
           ("git:github.com/owner/project-search" "project_search")))
```

SOURCE names the extension the way the Tools picker groups it (below): the
spec exactly as written in `:extensions`, a package's source exactly as in
Pi settings, or a `builtin:` path such as `builtin:codemode`. A version bump
edits both places. Pi refuses two tools with the same name, so the names
select the tools; `--tools` gets the exact names.

`:extensions` lists extensions that every runtime of the preset loads with
Pi's `-e`, before any added in `l Extensions`, at startup, restart and
reconfiguration, and in `x Tools` discovery, with the same refusals as
[Added extensions](#added-extensions). It also works with `:tools :default`.
The motivating case, a hook-only secrets guard for manual tools:

```elisp
(pichat-make-preset 'manual-guarded
  :description "Manual tools with the secrets guard loaded."
  :tools '("read" "grep" "find" "ls" "edit" "write"
           ("npm:@pi-vault/pi-guardrails@1.2.3"
            "guardrails_status" "guardrails_policy"))
  :extensions '("~/pi-ext/protect-secrets.ts"
                "npm:@pi-vault/pi-guardrails@1.2.3"))
```

Earlier, `:extensions` listed extension tool names; such a bare word (for
example `"project_search"`) is now refused with an error naming the `:tools`
form. Write a relative directory as `./name`. Reconfiguring a runtime to
another preset loads that preset's extensions instead; the added list stays
as captured unless edited with `l`. A job whose preset loads extensions captures
them and loads them with `-e` when its run starts; if one fails to load, the run
stops before the prompt (see [Jobs](#jobs)).

A group `(SOURCE . :all)` (**Include future tools**) selects every tool that
extension registers, including tools a later version adds:

```elisp
(pichat-make-preset 'manual-guarded-all
  :tools '("read" "grep" "find" "ls" "edit" "write"
           ("npm:@pi-vault/pi-guardrails@1.2.3" . :all))
  :extensions '("npm:@pi-vault/pi-guardrails@1.2.3"))
```

Pi's `--tools` allowlist takes exact names and hides any other extension
tool, so the names are found before the runtime starts. Launching such a
preset from `pichat-launch` without opening `x Tools` first runs the same
discovery probe as `x Tools` (target, directory, model, prompts and every
extension the runtime loads), silently, and starts the runtime with the
eligible tools found; a failed probe cancels the launch with a message.
Opening `x Tools` shows those tools checked instead, and Apply uses them.
The expanded names are recorded with the runtime, so restarts and
reconfiguration reuse them. Reselecting the preset in reconfigure mode or
changing the added extensions of a draft that includes future tools probes anew
(the restart waits for it). Refreshing or reapplying `x Tools` also updates the
selection from discovery. Pi built-in tools match a `builtin:`
path SOURCE. Other ways of starting a runtime, such as
`pichat-default-preset` starts outside the launcher or jobs, refuse such a
preset unless its tools were chosen in `x Tools`.

In `x Tools`, **Extension tools** lists one entry per extension that registers
tools, `e1 pi-guardrails (2/3) →`, with the checked and total counts, or
`(all)` while it includes future tools. The entry opens that extension's
page: `*` **Include future tools**, checkboxes with descriptions
(`(unavailable)` for tools that cannot be enabled), `a` **All in extension**
(its current eligible tools only; tools registered later are not included),
`n` **None in extension**, `[` / `]` paging, and `RET` or `q` back to the main
page. Turning **Include future tools** on checks every current eligible tool
and saves the group as `(SOURCE . :all)`; unchecking one of its tools, or `n`,
turns it off (turning it off directly keeps the tools checked). Pi built-in
and Unattributed have no stable source and so no such row. The top-level `a`
still checks every eligible extension tool, in all groups, and never includes
future tools; `n` turns them all off. Selections are exact tool names.

Groups follow the provenance Pi reports for each tool (`sourceInfo`):

- Packages from Pi settings group by their source exactly as configured, for
  example `npm:@pi-vault/pi-guardrails@1.2.3` or
  `git:github.com/owner/repo`, labelled by package name (`pi-guardrails`).
- Extensions added in `l Extensions` group under their spec exactly as
  added, labelled by package, repository or file name. Pi reports only the
  resolved path of an extension loaded with `-e`, so PiChat matches it: a
  path spec matches its resolved file or anything below its directory
  (locally also through symbolic links; a remote `~` path is not resolved),
  an `npm:` spec its `node_modules/<name>/` directory in Pi's package cache,
  and a git spec its `<host>/<owner>/<repo>` directory there.
- Other extensions loaded from a path (including `-e` paths in Pi
  arguments) group by package directory or file, labelled by that directory
  or file name (`index` files use their directory name).
- Tools shipped with Pi other than the core built-ins, such as `codemode` and
  `tool_search`, form **Pi built-in**, listed last.
- Tools without provenance, and tools from Pi's `-e` package cache that match
  no added extension, go to **Unattributed**, before Pi built-in.
- Tools Pi attributes to its built-in MCP support stay under MCP servers.

Extensions come in discovery order. When two groups would share a label, both
show their exact source instead; an extension's page shows its exact source
under the label. An older Pi that reports no provenance keeps one flat
checkbox list. Extensions that register only commands or event hooks have no
tools and do not appear.

Existing shipped explicit presets have an empty extension baseline. Extension
choices are opt-in; discovering tools never selects them automatically, except
for a group whose future tools a preset or the picker explicitly includes. Hidden
tools and names that cannot safely be expressed as exact Pi tool selections are
unavailable. Missing or stale checked names cause a clear Apply/startup failure
rather than silently broadening the selection.

Opening `x Tools` starts an asynchronous, temporary no-session Pi probe using the
intended executable, target, working directory, environment, resource/trust
configuration, prompts and relevant model. It omits the preset's tool allowlist
so registered but initially disabled tools can be listed. Progress and errors
appear in the picker. Successful results belong to that launch/reconfiguration
draft: redraws and reopening with the same captured context reuse them; `r` or
reopening after a relevant context change refreshes them. Leaving the picker
cancels pending discovery. The default probe timeout is 25 seconds
(`pichat-tool-discovery-timeout`), excluding synchronous TRAMP connection/file
setup. Startup dialogs fail discovery rather than being approved automatically.

**Discovery executes trusted extension startup code.** It does not request a
model turn or add conversation entries, but `--no-session` is not a sandbox and
does not prevent extension side effects. Complete command wrappers, generic
tool/session filters, positional prompts and unsupported custom CLI arguments
cannot be safely adapted for discovery and are rejected. Configure custom
extension options in Pi settings instead of relying on unknown CLI flags.

Checked extension names join the runtime's startup allowlist. PiChat then uses
supported Pi APIs to enable and verify those exact tools in the **actual
process**, after startup handlers and any initial saved-session reload, before
accepting startup/replacement readiness. Missing tools, unsupported activation,
helper errors or rejected activation fail startup without a model request.
**This is an initial startup guarantee, not continuous enforcement.** Later
extension-managed changes and ordinary Pi session switches do not trigger
automatic reactivation. Checked does not force direct model exposure or bypass
Pi's tool/security policy. PiChat does not run loader tools, infer dependencies,
expand activation groups, or supply extension-specific adapters.

The catalogue is a snapshot of registered tools available under Pi policy, not
a complete package inventory: tools registered later may require refresh.
Exact known built-in and MCP choices are separated using exact names and Pi's
reported provenance, never by guessing from name prefixes. The separate shell
MCP listing cannot discover extension-registered MCP servers; their tools may
appear in **Extension tools** instead, under the registering extension. Neither listing promises universal completeness.

The bundled `bridge/pichat-tool-control.ts` helper is separate from the optional
Emacs-defined-tool bridge. PiChat explicitly loads it for probes and runtimes
with selected extension tools, and for every SSH runtime so actual-Pi identity
can be captured; no global extension installation is needed. Local startup uses
its package-relative path. SSH uses a verified helper from the target's
startup asset cache rather than passing a host-only path. Forced SSH teardown
cannot prove the remote child stopped, so PiChat reports uncertain shutdown
independently of cache retention. Successful SSH catalogue probes explicitly
request helper-owned shutdown rather than relying on stdin EOF through TRAMP.
Local and real-SSH
discovery/activation are covered by isolated Pi 1.4.0 tests, including activation
after reloading a saved Pi session.

### Added extensions

An **added extension** is loaded for one runtime only: PiChat passes it to Pi
as `-e SPEC` on top of the extensions Pi discovers by itself (its settings
packages and its global and project extension directories), which need no
PiChat setup. Use it for an extension you want in some runtimes and not
others, for example a secrets guard that has only event hooks, for a `manual`
runtime:

```text
Added for this launch
 1 [✓] ~/pi-ext/protect-secrets.ts
 2 [✓] npm:@pi-vault/pi-guardrails@1.2.3
 3 [ ] git:github.com/owner/pi-sentry@v0.1.0

Recent (1)
 A ~/pi-ext/read-audit.ts

Discovered (with tools or commands)
   pi-archive  git:github.com/sourya7/pi-archive
   Pi built-in  builtin:codemode, builtin:tool-search

Actions     Action
 + Add…      RET Done
 - Remove…   q Cancel
 r Refresh
```

- `+` **Add…** reads a spec as Pi accepts it for `-e`: a path (absolute,
  `~` or relative to the launch directory), `npm:NAME[@VERSION]`, or a git
  source (`git:host/owner/repo[@ref]`, `https:`, `ssh:`). The spec is kept
  exactly as entered (surrounding spaces trimmed) and added checked. Specs
  starting with `-`, repeated specs and multi-line text are refused.
- `1`…`0` check or uncheck an added extension; only checked ones are
  loaded, and they make the launch an independent runtime (`RET` reads
  **Launch independent**). `-` **Remove…** drops one.
- **Recent** (`A`…`C`) lists the last three checked specs, except those
  already added; choosing one adds it checked. Done records the checked
  specs in the `pichat-recent-extensions` user option, saved in
  `custom-file` with the same safeguards as saved presets; when saving is
  not safe the list lasts for this Emacs session and a message says why.
- **Discovered** lists what Pi loads without added extensions, from a
  discovery probe (shared with `x Tools`), grouped and labelled as in
  [Extension tools](#extension-tools). Pi reports only extensions that
  register tools or commands: hook-only extensions do not appear here, and
  an added hook-only extension never appears in `x Tools` either, although
  it is loaded. `r` **Refresh** probes again.
- `RET` **Done** applies the list to the active draft; `q` **Cancel** (or
  quitting) discards the changes.

In reconfigure mode, `l` starts with the runtime's captured added extensions.
Add or remove specs, or change which are checked. These edits only affect the
draft until you confirm a restart. The replacement loads the checked specs.
In either mode, `x Tools` probes with the checked specs and groups their tools
under the spec as entered. Changing the checked list discards that discovery.
Their tools are opt-in: a hook-only guard needs no tool choice, while
a tool-registering extension's tools must be checked in `x Tools` to be
enabled in an explicit-tool preset (`manual` and others). A complete
`pichat-rpc-command` wrapper cannot take `-e` arguments and refuses added
extensions before anything starts.

PiChat refuses, with a message, rather than run without an extension you
asked for:

- **Duplicates.** Adding an extension Pi already loads (the same `npm:` or
  `git:` source as a discovered package, or a path resolving to a discovered
  extension's file or directory; locally also through symbolic links) is
  refused. An entry checked before discovery was ready is judged when it
  is: Done refuses while it stays checked, and Refresh reports it. A
  duplicate that registers tools also fails Pi's load (tool name conflict),
  which refuses the launch as below.
- **Failed loads.** When Pi reports that a checked package failed to install
  (Pi then starts without it) or that an extension failed to load (a missing
  path, where Pi exits, or a tool name conflict), the `x Tools` discovery
  fails and the runtime is stopped before it accepts input, with Pi's line
  as the message. Without added extensions Pi's warnings stay
  informational.

On SSH targets the specs are passed to the remote Pi unchanged: paths are
paths on the remote host (`~` is the remote home and is never resolved on
this host), and `npm:` / `git:` specs are installed by the remote Pi. Host
files are not staged. Duplicates are judged against the remote discovery,
and remote load and install failures refuse the launch the same way.

**Added extensions run with your permissions.** Like any Pi extension they
can read files, credentials and prompts and run programs, and they run as
soon as they load: during the `x Tools` discovery probe, not only in the
runtime. Pi fetches and installs an `npm:` or `git:` spec on first use. The
Discovered probe of `l Extensions` loads no added extension. Add only
extensions whose source you trust; pin and review third-party packages.

**Pin versions for reproducible runtimes.** Pi caches `-e` packages under
`~/.pi/agent/tmp/extensions/` and checks them on every start of Pi, so also
for every discovery probe, restart and reconfiguration: an `npm:` spec
without an exact version is reinstalled when the registry has a newer
matching version, and a git branch or tag is fetched and reset. An exact npm
version (`npm:pkg@1.2.3`) or a git commit hash that is already checked out
is not checked. A version that changes between `x Tools` and startup can
change the tools; a checked tool that is no longer registered fails startup.

**Offline.** With `--offline` or `PI_OFFLINE=1` Pi loads only cached copies.
An `npm:` / `git:` spec that is not cached yet is skipped silently: Pi
reports nothing, so PiChat cannot detect it and the runtime starts
**without** that extension. Load it once while online (for example through
`x Tools`) before relying on it offline. Missing local paths are still
refused.

**Changed extensions.** Pi loads added extensions when it starts. Pi's
`/reload` is an interactive (TUI) command that RPC mode, which PiChat uses,
does not run, so edits to a local added extension, or a newer package
version, reach a runtime only when Pi starts again: launch a new runtime, or
use reconfigure mode to restart this one with a changed startup configuration.

Added extensions are launch choices of the runtime, not of its Pi session or
saved session file. **Save preset as…** stores the checked ones in the new
preset's `:extensions` (see [Saving presets from the
launcher](#saving-presets-from-the-launcher)); a preset loads them itself (see
[Extension tools](#extension-tools)), also in job runs. Job
definitions cannot declare them otherwise.

### Tool-policy boundaries

If you choose to run a shell block through PiChat's artifact runner, request
`sh`-compatible code: the runner uses `sh` even when a fence is labelled `bash`. Run with Embark `r`,
then `s` to place results in the draft; review and send it to continue. The
subprocess timeout defaults to 120 seconds.

The explicit tool allowlist limits direct and indirect tool availability in Pi,
but selected extension and MCP tools themselves may execute code or mutate
files. Extensions (including an optional PiChat tool bridge) may also provide
other execution paths; this is a workflow, **not a sandbox**. PiChat's explicit
runners execute code
outside Pi's tool permissions on the selected host. Presets and subprocess
code execution work on local and structured SSH targets: SSH code runs remotely
even when the project is mounted locally. The in-process Elisp runner is
unavailable for SSH Pi sessions. A complete local `pichat-rpc-command` wrapper
cannot be amended safely: presets with tool or prompt overrides are rejected
before startup. Set the default preset to `standard` for such a wrapper, and
leave `pichat-append-system-prompt` nil, and put any desired tool/prompt flags
in its complete command instead.

### Runtime and model choices

An independent runtime is a separate Pi RPC process retained in the manager but
not marked `★` as the scope's preferred runtime. “Independent” does not mean
Pi's `new_session` operation inside an existing runtime. For a run-local model,
`m` lists models for the launch destination and stages the choice in the
launcher; when a model is already staged, `m` instead clears it, so the launch
follows the preset's model or Pi's default. There is no separate choice for Pi's
default over a preset's model; select the `default` preset or a preset without
a model. PiChat then passes the exact selection through that process's startup `--model`. A preset
model (see [Preset MCP tools and models](#preset-mcp-tools-and-models)) is used
the same way. Model listings superseded by another `m` or launcher are ignored.
The model prompt also accepts an unlisted `provider/model-id` when that provider appears
in Pi's available-model list; nested slashes in the model ID are preserved.
Unlisted IDs cannot include a Pi thinking-level suffix. Pi supplies fallback
metadata for such IDs from another model on the provider, so this facility is
best for temporarily trying a newly released ID. Define the model in
`~/.pi/agent/models.json` when accurate context limits, reasoning, input,
compatibility, or cost metadata matters.

The launch flow never uses Pi's globally persistent RPC `set_model` operation
and never changes `pichat-default-model` or another runtime. Active-runtime and
default-model selection remain catalog-only. Cancelling model selection creates
no runtime; invalid manual input creates no runtime; startup or verification
failure stops and forgets the selected runtime.

Persistent versus ephemeral describes Pi source-file storage, not Emacs runtime
management. Ephemeral runtimes still appear in the manager while retained, but
are never made preferred automatically. When `pichat-rpc-command` supplies a
complete argv, ordinary persistent launch remains supported, but ephemeral and
run-local-model launches fail before runtime registration because PiChat cannot
safely inject `--no-session` or `--model` into an arbitrary wrapper command.

## Global runtime-session manager

`M-x pichat-session-manager` opens one global `*PiChat Sessions*` buffer for
retained Pi runtimes across project and global scopes. The table identifies
backend (`pi`), storage (`file` or `none`), and model. Redraw does not contact
Pi. Open, stop, forget, and naming use the owning backend. A runtime is the
Emacs-side process/session object; the persisted Pi source loaded into it may
change after new-session, switch, fork, or clone operations. Manager rows use an
immutable Emacs runtime identity, so such source changes do not replace or
misidentify a row. The responsive table starts with an unlabeled `★` gutter for the preferred
runtime, **ID**, and **Name**, then progressively admits Status, Project, Preset,
Target, Model, Pi source ID, Backend and Store as space permits. ID is the same
runtime number used in chat buffer names, not the loaded Pi session ID; it sorts
numerically and stays visible in narrow layouts. Name receives spare width up
to 40 display cells. Exceptionally small windows show only ID (clipped if needed);
the preferred-runtime gutter appears when it fits. The narrowest visible manager window across frames determines
the shared layout; resizing and preview splits update it without querying Pi.
Full cell values are available as help text. Project sorting is the default;
a chosen sort and its direction remain effective even while the column is hidden.
A warning-faced `!` appended to Status, such as `running!`, means that the
runtime is waiting for user input; it disappears when the final queued request
is answered or cancelled. Use `C-o` for recent branch context and `D` for
cached details such as runtime identity, saved session file path, and owner scope.

Unnamed rows receive a stable two-word runtime alias, such as `calm fox`.
Aliases survive manager closure and source rebinding for this Emacs uptime;
they are display-only, never stored as Pi session names or used as action IDs.
An explicit Pi session name takes precedence; a subsequently unnamed source
restores that runtime's alias. Generated aliases are unique among themselves,
not against user-supplied names; truncation can also make labels look alike.
After all 1,024 pairs are reserved, new unnamed runtimes fall back to their Pi
source ID or runtime ID. Integrations such as buffer pickers can show the same
label with `(pichat-session-manager-runtime-label SESSION)`; like the manager,
it reserves an alias on first use. Naming through `e` waits for setter success and
an authoritative state refresh. Pi 1.4.0 rejects blank names rather than clearing
them. External name changes appear on normal state synchronization, not polling.

Ordinary `pichat` still reuses one preferred live runtime per scope.
Independent profiles from `pichat-launch`, manager-created runtimes, and
independently opened saved sessions are additional runtimes and do not replace
that preferred entry unless
`m` is used in the manager. Stopped, failed, and unexpectedly ended runtimes
remain inspectable until explicitly forgotten, except Completed independent job
runs, which forget their runtimes by default (see Jobs below). Killing a chat
retains the existing `pichat-chat-stop-session-on-kill` behavior and, when configured,
forgets that chat's runtime after stopping it. An uncertain SSH restart writer
blocks both chat closure and Forget, preserving its owner and recovery snapshot
until all writer exits are verified. Killing or quitting the manager never
stops any runtime.

Manager keys:

- `a` (Evil Normal: `g a`) — open the Actions menu;
- `RET` — open the exact selected runtime's chat;
- `C-o` — toggle a bounded active-branch preview which follows the selected row;
- `n` — start an independent runtime in a recent known project, with an
  explicit manual-directory fallback;
- `N` — start one in the selected runtime's immutable owner scope;
- `+` — open the shared launch Transient; current scope prompts for an exact
  project/directory and global scope does not;
- `b` — search saved sessions and open the selection in a new runtime associated
  with its recorded project (using archive-backed Consult when available, with
  the basic file picker as fallback);
- `e` — name the selected session through its backend;
- `k` — stop only the selected live runtime; idle persistent runtimes stop
  directly, ephemeral runtimes ask `Discard conversation?`, and a running turn
  in a persistent runtime asks `Abort running turn?`;
- `d` — forget and clean up a stopped or failed runtime;
- `m` — make the selected live runtime preferred for its owner scope;
- `D` — show that runtime's unified cached diagnostics;
- `g` — redraw rows from cached state, without broadcasting RPC requests;
- `q` — bury the manager;
- `?` — describe the mode.

Actions uses the runtime selected when the menu opens, even if point moves
later. The menu uses the same keys in native and Evil setups:

- **Runtime**: `o` opens the chat, `e` names the Pi session, and `m` makes the
  runtime preferred (only if live and not already preferred). `k` stops a live
  runtime and is labelled **Stop…** when confirmation is required. `d` forgets
  a stopped or failed runtime.
- **Inspect**: `p` toggles the preview; `D` shows cached diagnostics if the
  runtime's backend supports diagnostics.
- **Start**: `n` starts an independent runtime in a project, `N` starts one in
  the selected runtime's owner scope, `+` opens the launch menu, and `b` opens
  a saved session independently.

With no row selected, only **Start** and `q` (**Close**) are shown, and `N` is
omitted. Opening or closing Actions sends no RPC. The groups stack in a frame
narrower than `pichat-transient-single-column-width` (default 80 columns); set it
to `0` to keep the side-by-side layout.

The runtime preview opens with the session label, then the runtime state,
captured preset name and model, and the working directory above **Recent active
branch**. Local paths abbreviate the home directory; SSH previews show the
runtime working directory and SSH target. The status line adds `preferred` and
`ephemeral` only when applicable. For IDs, saved session file paths, and startup
configuration (including tools), use `D` on the manager row.

The runtime preview reuses the owning chat's settled canonical entry cache when
available, including after a runtime stops. Otherwise a live runtime is queried
explicitly when previewing; ordinary manager refresh remains cached-only. The
preview is source-scoped and rejects stale row/source callbacks. Its chat-style
transcript shows only the most recent canonical nodes, bounded by
`pichat-session-manager-preview-max-entries` (default 24). Despite the historical
option name, the bound counts nodes, not raw entries: tool results stay with
their calls. The omission note still counts source entries. Headers, notes and
empty/unavailable states remain separate from the transcript. Use the shared
read-only transcript controls above to unfold activity or inspect full tool
output; `g` refreshes the preview and `q` closes it.

Archive-backed Consult candidates also expose Embark action `o` to open a saved
source in a new independent runtime (the same behavior as `RET`). Independent loading starts a separate
process, switches and synchronizes that exact process, and stops/forgets it if
startup, switching, cancellation, or synchronization fails. It never mutates
the runtime from which browsing was invoked.

Opening a runtime reuses its owning chat, including its in-progress live tail
and draft, even if the Pi session ID or buffer display name has changed. A new
chat for a live runtime requests authoritative transcript synchronization;
active turns retain the normal settlement barrier. Stopped runtimes are never
queried merely to open a chat.

By default the manager opens chats in the current tab. Customize
`pichat-session-manager-display-chat-function` to select a frame or tab before
calling `pichat-session-manager-display-chat-current-tab`. PiChat has no Tab Bar
or Bufferlo dependency. This repository's `user/pichat.el` demonstrates an
optional Bufferlo-aware policy: it selects or creates the owner's project tab
first, otherwise chooses an existing Bufferlo location without prompting, and
finally falls back to the current tab. The manager itself remains on demand; showing the same global
buffer in a tab lets Bufferlo record normal local membership there.

## Jobs

Jobs are optional reusable instructions and captured execution settings. A **job
run** is one attempt with its own durable identity. Ordinary runs use a fresh
independent Pi runtime/Pi session; explicitly scheduled continuation instead
borrows the exact originating chat's live runtime and Pi session (see
`GLOSSARY.md`). Jobs do not require a plan. Supported flows are **manual prompt
jobs, explicit manual continuation, optional after-run jobs, native saved-job
one-shot/interval schedules, and one-shot continuation in this conversation**.
Jobs may declare a [run input](#run-input), and after-run jobs can form
[review loops](#review-loops).
Plan work uses ordinary instructions and the installed plans skill, not a special
phase adapter. Scheduling always requires explicit authorization.

- `M-x pichat-job-new` opens the shared compact Transient composer without
  starting a runtime or opening a setup buffer. Job fields are `n` Name,
  `i` Instructions, `d` Workspace and `a` After this run; execution fields are
  `p/m/x/t` for Preset/Model/Tools/Target, with inline values and customized Tools
  highlighted. Choose a concrete model before saving/submitting if none is configured.
  `v` inspects complete instructions and settings; `q` there returns to the composer.
  Multiline editing uses `C-c C-c` Apply / `C-c C-k` Cancel. Sub-picker Apply
  returns to the composer without saving or running. The menu shows actions,
  current values and context-specific warnings, not usage guidance. Use Transient's
  standard help or `C-h f pichat-job-edit-menu` for behavior and lifetime caveats.
- New and Repeat offer explicit `r` **Run once**, `s` **Save job** and `q`
  **Cancel**. Run once submits without saving a definition;
  Save requires a nonempty reviewed Name, saves only, and opens the saved job's
  report. A later **Run job** remains a separate explicit action. New has no
  ambiguous `RET` action. Save as job offers Save/Cancel; Continue work offers
  Run once/Cancel. Closing or replacing a composer discards its detached draft,
  including staged changes, without a resumable setup buffer. Errors retain it
  for correction. New from a chat never borrows its runtime or consumes its
  prompt or attachments.
- `M-x pichat-jobs` opens one global Jobs/Runs view. Native `TAB` switches between
  definitions and attempts, `RET` opens details, `C-o` toggles a read-only details
  preview, `+` creates, `r` runs a selected job's current definition, `e` edits,
  `h` shows its attempts, `a` opens **Actions** for the row at point, `f` toggles
  the input/review attention filter on/off, and `g` redraws cached state. `q` buries the list. The overview shows active/limit and
  attention counts plus the current history, attention or run chain filter;
  returning to Jobs restores
  the selected definition. In the Jobs list, `M-x pichat-jobs-delete` deletes the
  selected definition after a short title-based `y`/`n` confirmation. Run history
  is preserved; queued, active or uncertain runs prevent deletion. There is no
  dedicated deletion keybinding. In Runs, `M-x pichat-jobs-delete-run` deletes
  the selected finished run after confirmation; its report offers **Actions →
  Delete run…** (`D`) too. Runs referenced by other runs or a saved schedule's
  last occurrence cannot be deleted; delete their whole
  [run chain](#review-loops) with **Actions → Delete chain…** (`C`) instead.
  Definitions, saved session files and captured evidence are retained; this
  removes history metadata, not files or runtime chats.
- To prune Runs in batch, `d` marks the run at point together with its whole
  run chain (the echo area gives the count), `u` unmarks it, `U` clears all
  marks and `x` deletes every marked run after one `Delete N runs?`
  confirmation, in one store transaction (the same keys in Evil Normal state).
  A chain with an unfinished run, or one holding a schedule's last occurrence,
  cannot be marked. Marks survive refreshes and filters and are cleared when
  you leave Runs; a chain that gained a run since marking must be marked again.
  **Actions → Mark old runs…** (`m`, `M-x pichat-jobs-mark-old-runs`) marks
  Completed runs that finished more than N days ago among the rows shown, so a
  job or run chain filter narrows it; with a prefix argument it takes every
  finished result. It marks a chain only when every run in it qualifies and
  reports how many chains it skipped. Nothing is deleted until you execute the
  marks; Actions then also offers **Unmark all** (`U`) and **Delete N runs…**
  (`X`). Nothing is pruned automatically.
- After a batch deletion whose runs leave evidence files no remaining run
  references, PiChat asks `Remove N MB of evidence?`. `M-x
  pichat-jobs-collect-evidence` offers the same for unreferenced evidence
  already present (for example from earlier single deletions or interrupted
  commits). Only digest-named files (`<sha256>.json`) that no remaining run
  references and that were not modified in the last hour are removed; a store
  changed on disk by another Emacs is refused.
- Deleted runs' saved session files stay hidden from saved-session browsing:
  every deletion records their file names in the job store
  (`deleted-session-files`). Stores without that list load unchanged.
  Runs tables show Work, When, Result and Project at every width. When keeps
  chronological sorting and local queue times (to the minute in narrow views).
  Result shows the outcome once finished, otherwise the current state; faces
  distinguish success, failure, attention and cancellation. A quiet `·` after
  Work marks a run without a saved job. Project shows the directory name with
  its full path as help text, and appends the target only for non-local work.
  Jobs shows Job, Latest run and Project, adding Schedule only when a definition
  has timing. The mode line shows the list, attention count, active/limit and
  any active filter.
- `M-x pichat-job-definitions` (Jobs `i`, Evil `g i`) discovers authored job
  files for the current project and effective global agent root; a prefix selects
  another project. Like Jobs, it uses native sortable column headers, width-aware
  rows and a compact mode-line overview; its body contains only file rows.
  `RET` opens a compact, read-only import Transient using the Jobs editor's
  Job/Execution column layout and value faces, without field-editing keys.
  Inspect/Open file and reviewed Settings occupy supporting groups; Review/Save
  and Close/Cancel have a separate bottom action group.
  `g` (Evil `g r`) rediscovers
  the same roots, and `q` returns. In the menu, `i` **Review** resolves
  settings and stages a Create/Update review in that same menu;
  **Already up to date** means ordinary reimport did not recapture settings.
  In the reviewed stage, the secondary Settings action `r` **Use current settings**
  prepares fresh settings from the current named preset/target definitions, even
  when the file is unchanged. It still requires Save; it does not refresh the
  file listing or run the job.
  Only `RET` **Save** writes the saved job; `q`/Transient quit discards
  staging. Save closes the menu and keeps the selected file row. Errors retain
  the review for inspection/retry; stale sources or stores require rediscovery
  and a new review. Replacing native edits requires explicit confirmation.
  `d` **Inspect** opens one reusable read-only inspector using Jobs instruction
  styling, header title and compact status/file/workspace context. **Details**
  discloses settings once; nonempty prompt content is under **Prompts**. **Changes**
  appears only for actual differences and discloses before/after values.
  **Technical details** discloses scoped identity/root and raw captures. These use
  Jobs disclosure controls: TAB toggles a disclosure at point, otherwise navigates;
  RET/click also toggles. Inspector `q` returns to the same menu without resolving again.
  In the initial menu, `o` **Open file** closes staging and opens the
  ordinary file editor; imported fields are not editable in the menu. Save the
  file, then rediscover/review explicitly. Nothing auto-imports or runs.
  `D` (Evil `g D`) in the file table separately inspects cached file diagnostics
  and full root context. Inspector refresh redraws snapshots without rescanning
  files. Empty lists show zero files in the overview. Opening the initial menu
  or its inspector does not access the job store, resolve settings, initialize
  an executor or start Pi. Import never enables timing or changes follow-ups
  (other than a file's own `after_job` link), queued captures or historical attempts; Run and timing remain separate.
- Saved-job details put instructions first, followed by a latest-run
  summary, schedule and workspace/target. Completed summaries use the recorded
  finish time; older records without one label their queue time instead. Enabled
  schedules show their next occurrence; disabled timing does not imply authorization.
  A dispatched one-shot is hidden from the summary but stays in Details as
  occurrence history. Workspace paths abbreviate the home directory.
  Imported jobs show **Imported from** in Details; identity/root and internal job
  IDs remain available through Actions → **Inspect raw settings…**, not normal
  job details. Replacement warnings remain visible when saved edits differ.
  Open the exact run to read its answer, without a duplicate response preview.
  Latest run includes manual runs; **Actions → Latest run** (`l`) opens it. In
  Details, **Last occurrence: …** describes the last schedule occurrence;
  **Actions → Last occurrence** (`L`) opens the run it submitted, not a future
  run; that run can still be queued/running. The entry is absent when the
  occurrence submitted no run. That run and Latest run coincide only when no
  newer attempt exists.
- Run reports put the compact outcome/time and rendered answer first. **Details**
  expands the original instructions, continuation guidance, workspace/target,
  model/preset/Tools, full identities, trigger, local
  timeline (one line) and related runs. Partial previous-run context is noted
  there rather than above the answer. Normal follow-up status is there too; failed
  dispatch, input requests, blockers and uncertainty stay visible without opening
  a menu. The first run of a chain started from a chat also shows **Chat
  notification: …** (see [Chain finish notifications](#chain-finish-notifications))
  while Emacs runs. **View chat** and **Cancel run…** are in Actions.
- Both reports show the captured title in their header. Saved-job headers omit
  internal IDs; run headers append an abbreviated saved-job ID when applicable.
  One-off runs have no saved-job ID. Full identities remain available through
  explicit raw inspection (and run **Details**); all operations use exact
  identities, including duplicate titles.
  `q` still returns without a permanent Back hint.
- Native `a`, or Evil Normal `g a`, opens the context-sensitive **Actions**
  Transient in reports and for the row at point in Jobs/Runs. There is no
  permanent Actions label/button in reports. From the list, Actions offers the
  row's job or run commands (without the report-only response entries) plus a
  **List** group: `a` toggles the attention filter (so `a a` / `g a a`) and `F`
  **Clear filters** appears while Runs is filtered; in Runs, `m` **Mark old
  runs…**, and while runs are marked `U` **Unmark all** and `X` **Delete N
  runs…**. The List group is offered
  even when no row is at point. A **Navigate** group lists only the related runs
  that exist: for a run **Previous run** (`P`, Repeat/Continue origin),
  **Triggered by** (`t`, the follow-up's origin), **Requested by** (`u`),
  **After-run run** (`A`), **Blocking run** (`b`, a same-job wait) and **Run
  chain** (`l`, Runs filtered to the run's [run chain](#review-loops), shown in
  the mode line; later members appear on refresh); for a saved job **Latest
  run** (`l`) and **Last occurrence** (`L`); plus **Run history** and **Job
  definition**. Saved jobs offer **Run job**, **Edit…**, **Run history**
  and schedule commands. **Delete job…** (`D`) confirms deletion of that exact
  definition, preserving run history and retiring its schedule timer; it is
  omitted while the job has unfinished work. **Run job** is omitted while this job has unfinished
  work or the shared queue is full, and rechecked when invoked. Run reports offer
  conversation preview, diagnostics,
  response copy/source, repeat, chat continuation, saving and related navigation
  when applicable. **Continue work…** comes first for recoverable runs; it remains
  distinct from **Continue in chat**. Uncertain runs offer reservation release and
  supported remote-exit inspection, retaining their existing safeguards.
  Commands recheck the exact report or list row and its current state (a row
  hidden by a filter or a switched list is refused); closing the menu does nothing.
  **Set schedule…** / **Change…** opens the existing staged timing Transient;
  those timing controls remain saved-job-only. Existing-conversation one-shots
  are authorized separately from their chat's composer. **Run now** consumes an
  authorized one-shot occurrence (including a pending scheduled continuation or
  a missed saved-job one-shot), whereas **Run job** is an additional manual
  attempt that leaves saved-job timing unchanged.
  **Diagnostics** uses the recorded execution note when no runtime is retained.
- Saved-job **Edit…** and the Jobs row's `e` (Evil `g e`) open the same compact
  staged Transient over the originating view, without a setup buffer. Job fields
  are `n` Name, `i` Instructions, `d` Workspace and `a` After this run; execution
  fields are `p/m/x/t` for Preset/Model/Tools/Target, with inline values.
  The multiline instructions editor's Apply returns to this menu without saving;
  its Cancel keeps the previously staged text. Other pickers return here too.
  `RET` **Save** updates that exact definition without another name prompt or
  starting work; `q`/explicit Transient quit discards all staged changes.
  Save preserves timing and historical runs; no-op Save preserves the entire
  definition and captured settings. Validation/write errors retain the editable
  draft. Pending pickers block Save; deleted, changed or retargeted origins are
  rejected. Opening another editing menu invalidates late returns from the old one.
- Reports contain no command or navigation buttons: **Details** holds
  information as plain text, and routine operations and navigation live in
  **Actions**. The only buttons are fold toggles and links in the rendered
  answer. **Inspect raw settings…** is under **Inspect** (`I`) in both reports.
  Run reports also offer **Copy saved-session path** (`f`) there when a path is
  recorded; it copies the reference without opening or checking the file.
  **Recheck remote Pi exit** (`x`) is menu-only when supported; uncertainty stays
  visible and rechecking never releases a reservation by itself.
  Raw inspection shows the complete record directly, including exact UTC times,
  internal IDs, all policies and captured configuration/inputs. There is no
  intermediate settings screen or raw-record detour for ordinary navigation.
  Execution completion remains distinct from task quality or domain success.
  **Repeat…** reviews historical settings and records repeat provenance; it does
  not silently use a changed definition or undo effects. It may repeat file changes
  or external actions and retains the definition's overlap exclusion.
  **Save as job…** opens the shared composer, not execution. Existing-conversation
  attempts omit Repeat, Continue work, Continue in chat and Save as job. Use
  **Reschedule…** when available, or start a new schedule from the chat, to
  capture fresh authorization.
- Reports use the chat's read-only input-bar styling and five-visual-line
  instruction folding at the narrowest displayed width. Run instructions live
  inside **Details**; continuation guidance folds independently. Click or press
  `RET`/`TAB` within report folds to toggle them; short blocks need no control.
  A folded block ends in `…`; expanded blocks offer **Show less**. Elsewhere
  `TAB`/`S-TAB` move between folds and answer links without activating them. Open Actions with
  its keybinding. Native/Evil and terminal/GUI follow the same rules.
  Refresh/resize retain folding choices and reading position; editors and
  exact-source views remain plain text.
- Optional `pichat-evil-setup` gives the list Normal-state `RET`, `TAB`, `zv`
  preview, `gr` refresh, `gc` new, `gx` run, `ge` edit, `gh` history, `ga`
  Actions and `gf` attention filter; `d`, `u`, `U` and `x` handle Runs marks
  as natively. Native `R` or Evil `g R` invokes **Release
  reservation** on the selected uncertain run; `M-x
  pichat-jobs-release-reservation` does the same. Report folds and answer links
  use `RET`; these do not take over Vim movement keys. The mode line shows the
  attention count without a key hint.

Run reports reuse the rendered response view's sanitized Markdown/SHR rendering,
link policy and exact-source fallback, without requiring the originating runtime.
Rendered links are navigable buttons; explicit `RET`/click uses the same checked
URL action in native Emacs and Evil, while TAB navigation never opens a link.
The final active-branch assistant message's exact prose is captured, not all
intermediate commentary. An original error from the last captured assistant
message is shown directly, without replacing it with an executor interpretation.
When neither prose nor an error was captured, the report says **No response
captured.** Technical executor reasons remain in diagnostics/raw records, not the
main report. **View response source**, **Copy response Markdown** (native `w`, Evil `g y`) and explicit
refresh (native `g`, Evil `g r`) remain available. Refresh and resize retain
response reading position and disclosures. Older summary-only records are labelled
**Response preview**; missing or changed evidence is reported rather than replaced
with the latest response from a potentially continued conversation.

Submitting does not select/display the new chat or change your current/preferred
runtime. **Actions → View chat** displays the exact owning chat while work needs attention.
**Preview conversation** displays immutable run-end entries with the shared
chat-style transcript view and its disclosure/tool-details controls, without
starting Pi or reading the current saved session file, including after Emacs
restart. It renders the full captured branch directly in the destination buffer;
folds and tool details remain interactive. It has no fork/switch actions and is
not Session History or saved-session browsing (see `GLOSSARY.md`). Older version-1
Markdown-only captures remain readable with a labelled fallback, not structured
transcript controls. PiChat never reconstructs historical evidence from a
subsequently continued file.
Finished runs with saved-session references offer **Continue in chat** under
**Actions**: an explicit
new ordinary runtime on the captured target using the run's captured preset and
tools (not the current default preset; reconfigure the chat afterwards to change
them) and the saved session's model, not rerunning the job. PiChat passes no
`--model` (not even `pichat-default-model`), because Pi's `--model` would replace
the model Pi restores from the saved session; a `--model` in
`pichat-pi-extra-args` still takes precedence. New prompts extend
the same saved Pi session file, not a
clone, but cannot alter the historical run report or captured transcript.
Mutating Emacs tools keep their approval rules. A job tool called from this chat
acts as a chat, not as the run: `pichat_job_run_now` starts a new
[run chain](#review-loops) at round 1, without **Requested by**.
Managed duplicate writers are refused. No preset/tools confirmation is needed.
When the run's own live runtime still hosts the saved session (for example a manually released run), PiChat asks
`Stop runtime N first?`; any other hosting runtime is refused with its runtime
ID and buffer and is never stopped.
Uncertain execution must be resolved first.
Job-owned chats allow
inspection and existing extension UI responses, not additional prompts, source
switching, reconfiguration or preferred designation; use Jobs to repeat/cancel.
Required interactions show Needs input and retain the concurrency slot until
answered or cancelled. There is no automatic approval or waiting-input timeout.
Killing an active owning chat is refused; closing a window or burying Jobs is
harmless. For ordinary independent jobs, after synchronized evidence is durably
captured, the owning runtime is stopped through the existing backend shutdown
barrier before completion releases
its concurrency slot. During that stop barrier the report status says **Answer captured ·
Stopping runtime**; finished reports show no pending-cleanup message.
SSH additionally requires verified actual-Pi exit; transport EOF alone is
insufficient. Cleanup failure retains uncertainty, the slot and captured evidence.
A run that finishes **Completed** then forgets its stopped runtime: it leaves
the runtime manager and `pichat_chats_list`, and its read-only chat buffer is
killed. A chat shown in a window stays until you kill it; its runtime is
forgotten then. The report, **Preview conversation**, **Continue in chat**
and **Diagnostics** (the recorded execution note) work without it. Set
`pichat-jobs-forget-completed-runtimes` to nil to keep completed runtimes.
Runs that fail, are cancelled or become uncertain keep their read-only chat and
stopped manager entry until explicitly forgotten, and so does a scheduled
continuation's borrowed conversation. Runtime, saved Pi session and durable run
evidence have independent lifetimes. Pending input, cancellation and uncertain
execution do not automatically discard their runtime tracking.

Execution settings are captured, including resolved preset prompts, Tools,
the extensions the preset loads, model, command and target/path mappings.
Instruction/name edits preserve them. A run loads the preset's extensions with
`-e` and holds the prompt until Pi has loaded them; if one fails to install or
load, the runtime stops and the run finishes as failed with Pi's reason, before
any prompt (as in [Added extensions](#added-extensions); with `--offline`, an
uncached package is skipped silently). Reviewing an authored job definition
shows them as **Loaded extensions**.
Changing execution re-resolves the preset/target from current configuration;
cancelling a sub-picker retains earlier staged choices in the composer.
Closing the composer discards all staged choices. Model/workspace/target edits preserve
the selected Tools; changing preset explicitly confirms resetting them.
There is no workspace coordination setting or workspace locking. Old resource
metadata is retained for historical inspection only, not used for admission or
as a read-only guarantee. Routine screens omit generic sandbox/save disclaimers. The composer warns
when the current preset no longer matches its capture. The environment, credentials and installed
extension code remain live: this is not a frozen or sandboxed environment.
Complete command wrappers, ephemeral sessions and conversation-loading flags are
not supported by jobs. Explicit targets never fall back locally.

### Authored job files

An **authored job definition** is a JSON source file, not the saved job or its
run history (see `GLOSSARY.md`). PiChat discovers direct, non-dot `*.json` files in:

- Project: `<selected-project-root>/.pi/jobs/`.
- Global: `<effective-Emacs-agent-directory>/jobs/`, normally `~/.pi/agent/jobs/`.
  Resolution honors `PI_CODING_AGENT_DIR`, including `pichat-pi-extra-env` overrides.

Sources must be local to Emacs; mounted files are supported, TRAMP roots are not.
An SSH execution target does not synchronize files or make its remote agent
folder an Emacs discovery root. Symlink source files and resource directories
are rejected; scanning is not recursive. Missing directories are empty; invalid,
unreadable or conflicting files appear in the file table's diagnostics.
Every matching filename is a candidate, including `name.example.json`. To keep
an example out of discovery, use a non-JSON suffix such as `name.json.example`.
Git ignore rules do not control discovery.

A project definition can omit directory to use the selected project root:

```json
{
  "version": 1,
  "id": "dependency-review",
  "title": "Review dependencies",
  "instructions": "Inspect dependencies and report risks. Do not change files.",
  "model": "provider/model-id",
  "preset": "review",
  "target": {"name": "local"}
}
```

Replace `provider/model-id` with a concrete model. Version 1 accepts only the
fields above plus optional `directory`, `input` and `after_job`. Global files require an absolute,
Emacs-visible directory; project-relative directories resolve against the project
root, not `.pi/jobs/`. No tilde expansion or environment interpolation occurs.
Omitted target means local; a different name must identify a configured target.
Preset must be an explicit named preset, not `default`. Names resolve at Review,
not discovery. Tools and prompts come from that preset; schedules, inline target
configuration and arbitrary command arguments are not source fields.

Optional `"input": "Plan and scope"` declares a run input prompt: one nonblank
line of at most 200 characters. **Run job** then asks for the input (at most
4,000 characters) and the job cannot be scheduled. Optional
`"after_job": {"scope": "global", "id": "plan-reviewer"}` sets the saved
after-run default. Scope is required: `global` names an imported job from the
global folder, `project` names an imported job from the same repository's
`.pi/jobs/`. Scopes never fall back to each other, another repository's job
cannot be named, and a global file can only name a global job. Review resolves
the link to exactly one saved job, which must be imported first; it shows the
linked job's title and scope, and warns when that job has its own after-run
job (ignored when it runs as a follow-up). A file without `after_job` keeps a
native after-run default; a file that sets one owns it, so reimport restores the
file's link and removing the field clears it. Changing `input` natively counts
as a native edit; changing the after-run default does not.

Use strict UTF-8 JSON with unique keys, integer version `1`, no nulls or NUL text,
and at most 256 KiB. ID is lowercase kebab-case, at most 64 characters. Nonblank
text limits are: title 200, instructions 131072, directory 4096, model 1024,
preset/target name 200 characters. Model must be `provider/model` without a
thinking suffix; model, preset and target names cannot contain whitespace.

Identity is scope kind + canonical scope root + authored ID, not filename or
job title. Same-scope duplicate IDs diagnose every claimant; project/global and
separate projects never shadow one another. Rename within a scope retains
identity; moving scope creates a distinct saved job. Missing sources never delete
saved jobs or run history. Ordinary unchanged reimport is a true no-op, including
captured settings, timestamps and the last modifying import path. Explicit
**Use current settings** prepares recapture and still requires Save.

Native saved-job Save needs no extra confirmation and never writes back into
source files. Reimport over native edits requires reviewed replacement
confirmation. Updates preserve timing,
follow-ups, queued captures and historical evidence. Stale source/store errors
require fixing the source and discovering/reviewing again, not editing runtime
metadata. Project files are untrusted data; import is not a Pi trust gate or a
sandbox. Import saves only; execution and timing require separate authorization.

PiChat bundles the `pichat-jobs` authoring skill for actual structured launches,
including job runs. It teaches file creation/editing and explicit Emacs review;
it cannot import or execute a job automatically. Standalone Pi does not receive
this bundled skill. PiChat adds no global/project skill installation or settings
writes. Complete command wrappers are not amended. Explicit `--no-skills`/`-ns`
suppresses PiChat's injection without changing user skill arguments/settings;
`enableSkillCommands` controls command discovery rather than resource loading.
Local launches use the bundled asset; SSH launches privately stage it on the
execution target with the existing helper cleanup/uncertain-exit policy. Capture
and preview never stage it, and saved job arguments retain no temporary skill path.

### Run input

A job can declare a **run input** prompt (editor field `u` **Run input**, or
`input` in an [authored file](#authored-job-files)): one line of at most 200
characters, such as `Plan and scope`. A job that declares one requires its
input; one that does not refuses input and behaves as before.

- **Run job** and the composer's **Run once** ask for the input in the
  minibuffer (at most 4,000 characters; blank or longer input queues nothing).
  `pichat_job_run_now` takes it as `input`.
- The run stores the input. Its prompt is the job's instructions followed by a
  section labelled "Run input (from the user or the job that started this
  run):". Run details, `pichat_job_run_inspect` and a follow-up's stop envelope
  show it.
- **Repeat** and **Continue work** reuse the earlier run's input without asking.
  It is separate from Continue work's additional instructions.
- Scheduled runs have no input, so a job that declares one cannot be scheduled.
  A follow-up never asks either: it runs without input and reads its origin's
  input from the stop envelope. Repeat and Continue work of a follow-up keep
  its envelope and take no input either.

Input is plain text from you or another job, added to the prompt; it adds no
permission the job's instructions and tools do not already give.

### Continuing interrupted work

**Continue work…** is offered for failed, cancelled, or manually released
review-needed runs. It opens the shared composer, not a running agent. Review
captured settings, optionally choose a different provider/model with `m`, or
edit additional guidance with `i`, then select `r` **Run once**.
The original instructions, workspace and target/path identity
remain fixed; the settings Transient omits the target control for
continuations. Explicit execution edits still re-resolve configuration and are
rejected if the captured target/path identity changes; no silent target fallback.
Continuation is one run, not a reusable job definition.

The new run records its origin (**Actions → Previous run**), starts a fresh independent runtime/Pi
session and receives the original scope plus **previous run context**: the saved
response, conversation/tool activity, and recorded outcome or error. The old
report and saved session file are not changed or loaded for this operation.
Context is embedded in the new prompt, so remote continuations do not depend on
local evidence-file paths. Up to 32,000 characters of captured conversation data
are included; missing, corrupt or truncated context is explicit and requires
acknowledgment before submission. Later edits to the original saved session are
never substituted. Context sent to the newly selected model may contain sensitive
tool output. It is a record of what happened, not proof that the work succeeded.

Continuation instructions require inspecting actual work and current checkpoints,
avoiding repeated side effects and stopping at original scope/acceptance boundaries.
These are agent instructions, not a sandbox or certification of plan progress.
Provider failure may have prevented checkpoint writing. There is no quota detector,
automatic retry, gate approval or adjacent-phase permission. Repeat and Continue
require the original run to be stopped; uncertain execution must be separately
inspected/released first. Merely opening/cancelling the composer creates no new run.

### After-run jobs

The composer uses `a` **After this run** (initially None).
Choose a saved ordinary job to
review, report, notify or perform other work authorized by that job's own
instructions. Its provider/model, preset, Tools and target are configured through
ordinary job composition or saved-job editing—not inherited from the originating
run. Inspect the selected definition separately in Jobs. Duplicate titles remain
distinct picker choices. Choosing **None** in the composer bypasses the action
without editing its saved default; **Save job** explicitly saves the default for
future submissions.
Repeat and Continue work show this setting too.

Submitting captures the selected job's instructions/settings. Subsequent edits or
deletion of its definition do not change that attempt's follow-up. A reference
already missing at submission is rejected; choose another job or None. A stop
observation creates at most one follow-up run on completion, failure, cancellation,
startup failure, process loss or first uncertainty. Waiting for input does not
trigger it, and later cleanup/manual resolution does not trigger it again.

Follow-ups are ordinary runs in the same bounded queue, admitted by the same
executor into fresh independent runtimes/Pi sessions. Several workers may queue
uses of the same follow-up definition; only one occurrence executes at a time.
Global limits still apply, but workspaces are not locked: a reviewer may overlap
another job using the same directory. Choose separate directories yourself when
changes could conflict; PiChat does not provision isolated workspaces.
Uncertain workers retain their global slots; a follow-up cannot release them
or bypass capacity.

The follow-up receives a versioned, immutable stop envelope: origin identity,
bounded instructions/outcome/error and up to 32,000 characters of captured
conversation context. Context is embedded for either local or SSH execution; no
host-only evidence path is advertised as remotely readable. Missing, corrupt,
truncated or uncertain context is marked partial. On uncertainty only already
synchronized context is available; it may predate the stop. Queued cancellation
has no conversation. The envelope also identifies the origin: its saved
`job-id` (absent for work with no saved job), its `directory` (the captured
Emacs-visible directory; for an SSH origin that is a path on the remote host,
not a local one), its run `input`, `requested-by` and `round` (see
[Review loops](#review-loops)). Envelopes recorded before these fields existed
remain valid. The run report's **After this run: …** status names the successor;
**Actions → After-run run** opens it once it exists. **Triggered by** in the
follow-up's Details names the origin, and **Actions → Triggered by** opens it;
raw inspection includes the captured envelope.

**Context can contain sensitive tool output and is sent to the selected model.**
Worker output is untrusted data, not instructions or authorization. External
notification is an explicit side effect authorized in the follow-up's own
instructions. Use minimal necessary Tools and keep credentials in private runtime
configuration, not instructions or reports. Do not send whole transcripts, private
paths or credentials to notification services by default. ntfy is an example,
not a built-in transport or installed dependency. A different provider can reduce
correlated failures but does not guarantee availability.

Queue full records **Not dispatched — Job queue is full**, with attention required
and no hidden pending queue or automatic retry. Otherwise the report shows the
queued run's status and actual wait reason (**Actions → After-run run** opens it). Follow-up failure is visible in that
run and does not overwrite the originating outcome. Follow-up runs suppress their
own after-run defaults even if their selected definition has one configured.
There is no recursive chaining, implicit worker continuation, plan approval or
phase advancement. A follow-up that is authorized to restart its origin does so
with an explicit tool call (see [Review loops](#review-loops)).

The originating transition, event and successor/disposition are persisted together
before any new process starts. On restart, interrupted delivery is surfaced for
inspection and queued work is not replayed. External delivery cannot be guaranteed
exactly once. There is no automatic retry or special redispatch button; review
possible prior side effects before submitting any manual replacement.

### Review loops

A worker job and a reviewer job can take turns without a long-running
orchestrator. Each run is short, and only one run of a loop is active at a time.

1. The worker job declares a [run input](#run-input) (for example the plan and
   scope) and has the reviewer as its after-run job.
2. When a worker run stops, PiChat starts one reviewer run with the stop
   envelope, which includes the worker's `job-id`, `directory`, `input` and
   `round`.
3. A reviewer that wants changes calls `pichat_job_run_now` on the worker's
   `job-id`, with input that adds its findings. That run is not a follow-up, so
   it captures the worker's after-run default again, and the next stop starts
   the reviewer again. A reviewer that is satisfied, or out of rounds, reports
   and stops.

Durable state lives in the work itself (files, checkpoints), not in the
runs, so any run can be resumed by starting a new one with the same input.

**Run chains.** A run started by `pichat_job_run_now` from inside a job run
records **Requested by** that run. Together with the follow-up's origin and
Repeat/Continue links, this connects the loop's runs into a **run chain**,
derived from the store when needed.

- **Round** is 1 plus the runs of the chain's first job that a job tool
  requested. Repeat and follow-ups keep the round; a fresh **Run job** from
  Jobs starts a new chain at round 1. `pichat_job_run_inspect` returns
  `requested_by` and `round`, and the envelope carries `requested-by` and
  `round`, so a reviewer can enforce its own round limit.
- `pichat-jobs-max-chain-runs` (default 8, enough for three rounds of a worker
  and reviewer plus spares) is a backstop: once a chain has that many runs,
  `pichat_job_run_now` called from one of its runs is refused, naming the
  chain's first run. Runs you start from Jobs are never refused.
- A run that a chat (not a job run) starts with `pichat_job_run_now` begins a
  new chain; when that chain finishes, PiChat tells the chat (see
  [Chain finish notifications](#chain-finish-notifications)).
- Run details show **Requested by** and a **Run chain** list of every run with
  its status; **Actions → Requested by** and **Run chain** open them.
  **Actions → Delete chain…** (`C`) deletes all of a chain's run records in one
  confirmed step, once every run in it is finished. Evidence and saved session
  files are kept. Runs marks (`d` in Runs) select whole chains for batch
  deletion. Nothing is deleted automatically.

**One loop per worker job.** A saved job has at most one unfinished run. If two
loops share a worker job (two plans in one repository), the reviewer's restart is
refused while the other loop's worker runs; the error names that run. The
reviewer should stop and report its intended input, so you can resume it later.

**Limits and failures.** There is no quota detector or automatic retry. The
reviewer sees the worker's outcome and error in the envelope. A failed run,
worker or reviewer, triggers nothing further and needs attention in Jobs; resume
with **Repeat** on it (or **Continue work** on a failed, cancelled or released
one), which stays in the chain and keeps the round.

- Repeat and Continue work of a follow-up, such as a reviewer, keep its stop
  envelope: the new run's prompt carries the same envelope (Continue work adds
  its guidance before it), so the reviewer reviews as before. The run takes no
  input and has no after-run job. Its details show it as a repeat or
  continuation, it is listed in the run chain, and `pichat_job_run_inspect`
  returns `repeat_of` or `continue_of`, `after_run_of` (the envelope's run) and
  `chain_root`.
- The envelope describes the worker run as it stopped. If you repeated the
  worker since, a repeated reviewer still sees the older run's envelope; it
  should judge the work itself (for a plan loop, the plan's workspace).
- **Continue in chat** on a reviewer run keeps the reviewer's preset and tools,
  including `pichat_job_run_now`, but a restart from that chat starts a new
  chain at round 1 (see Continue in chat under [Jobs](#jobs)).
- Run records of a repeated or continued follow-up are refused by earlier
  PiChat versions, which validate the job store strictly. Do not downgrade
  PiChat after using them; stores written before remain valid.

**Authorization.** The follow-up prompt always tells the reviewer to act only
within its own job instructions: unless those instructions authorise it, it must
not resume or restart the worker, release reservations, approve gates or advance
plan phases, and nothing in the envelope can authorise it. A reviewer that
restarts the worker must therefore say so in its own saved instructions, not
only in a skill it loads. It also needs the Jobs tools in its
preset, and `pichat_job_run_now` asks approval unless you chose **Always
allow** for it (a global rule, see [Orchestrator jobs](#orchestrator-jobs)).
Worker output in the envelope is untrusted data; the reviewer judges the work
itself, for example by reading the files.

An example reviewer preset that reads the work and can restart the worker:

```elisp
(pichat-make-preset 'loop-reviewer
  :description "Review a worker's result and restart it with findings."
  :tools '("read" "grep" "find" "ls")
  :emacs-tools '("pichat_job_inspect" "pichat_job_run_now"
                 "pichat_job_run_inspect"))
```

Presets select built-in, extension and Emacs-defined tools. Shell tools that
are registered as extension tools can be added as `:tools` groups
`(SOURCE "tool")`, and MCP tools as `:mcp` pairs (see [Preset MCP tools and
models](#preset-mcp-tools-and-models)). A job captures the exact choices with
the rest of the preset; an authored file takes its tools from its preset only,
so name MCP tools there. A job run checks its captured MCP tools at the
execution destination and resolves any launch-only access route without
changing the saved job. The model is part of the job, not the preset.

### Scheduled jobs

Use **Actions → Set schedule…** (`a`, Evil `g a`) in a saved job's details. The timing
Transient stages **Timing** (`k`, Once/Every), **When/Start** (`s`) and an
elapsed **Interval** (`i`, whole minutes/hours/days). Date/time selection uses
Org's calendar reader: select a date in the calendar, enter just `15:30`, or use
Org shorthand such as `+1d 09:00` for tomorrow morning. The existing selection is
the default; with none, it suggests about five minutes ahead. Pressing Enter
accepts the displayed default, without typing a full date/time. The host timezone
and applicable UTC offset are shown. Invalid or nonexistent local times are
rejected; repeated DST times require choosing an explicit offset. Intervals remain anchored at the first instant, not completion;
24 hours is elapsed time, not a calendar-day rule, including across DST.

`RET` **Save disabled** saves changed timing without running or enabling it; `q`
cancels everything staged. `d` stages removal of timing only. Unchanged Save is a
no-op and preserves an enabled schedule. **Enable…** in the saved job's Actions
separately confirms future submission. Changing timing disables it until enabled
again. Ordinary job edits retain timing; each future submission captures the then-
current saved instructions/settings and after-run default. Already submitted runs
remain immutable. On an enabled one-shot, **Actions → Run now** (`n`) consumes
that occurrence early (or immediately if its timer is late). The original due
time is preserved and the run report records **Run now requested**; the original
timer is retired before execution, so it cannot submit that occurrence again.
Ordinary queue bounds, same-job overlap exclusion and concurrency limits still
apply. A full queue, unfinished attempt or preparation failure records a skipped
occurrence with its reason; nothing runs secretly later. Persistence failure stops
timing rather than allowing the old timer to submit later.

**Run job** creates an additional manual attempt without altering timing: if that
attempt finishes before the scheduled time, the scheduled occurrence can still
run. Disabled future timing must be enabled before it offers Run now. Interval
schedules offer only Run job for additional manual work; their anchor and next
occurrence remain unchanged. **Disable** prevents
future submissions but does not cancel queued or active work. Remove schedule and
delete job invalidate the old timer ownership; deletion retains its existing
unfinished-run guard. The Jobs table separates Schedule from Latest run whenever
any definition has timing; an all-None Schedule column is omitted.

**Initialize Jobs once per Emacs session** (open `M-x pichat-jobs` or New job) to
restore enabled timers. Merely loading PiChat does not initialize the store.
Closing/burying its views does not stop timers; Emacs must remain running. At
initialization, missed intervals advance directly to the next future occurrence;
missed one-shots show their status in definition details and offer **Run now**,
**Reschedule…**, **Dismiss** under Actions. Reschedule saves disabled; Dismiss does not run. No queued work
or missed occurrences are replayed after restart.

While Emacs remains running, a delayed owned timer attempts submission once when
it fires, even after sleep. Recurring timing then advances strictly past now,
without firing all missed ticks or drifting with completion. A live one-shot may
therefore run hours late. Any unfinished occurrence of that definition, including
queued/uncertain work, makes the tick skip. Global capacity waits use the
ordinary bounded queue/admission. Full queue or preparation failure records a
bounded last-occurrence reason, not a failed worker run or a backlog. A one-shot
not submitted offers the same explicit intervention actions. Successful one-shots
become inactive on submission, not worker completion; worker failure never rearms
them. The definition's Actions open the exact submitted run (**Last occurrence**); the run's Details
retains the scheduled due time and Once/Interval trigger.

Occurrence consumption and ordinary run creation commit together before launch;
there is still no exactly-once guarantee for external effects. Timer callbacks
revalidate durable ownership after edits/disable/delete, and restart never infers
that interrupted external work is safe to replay. A persistence error stops all
owned schedule timers and shows a bounded error in definition details; inspect
storage and restart Emacs after fixing it rather than silently retrying.

Schedules grant no tool approvals, plan acceptance or automatic phase advancement.
Runtime setup/input still uses the owning execution's existing noninteractive
startup and attention rules. No cron parser/dependency, external daemon, backend
selector or execution while Emacs is closed is provided. Timing data is versioned;
a future cron replacement requires explicit migration, disabling non-equivalent
rules for review rather than running two timing engines or silently translating
arbitrary elapsed intervals into cron field steps.

An agent can manage the same saved-job timing, and run, follow and cancel job
runs, through the Jobs tools (see [Saved-job tools](#saved-job-tools)).

### Scheduled continuation in this conversation

From an **idle, synchronized Pi chat**, use
`M-x pichat-job-schedule-continuation`. The shared composer starts with
`continue`, no selected time, and the exact originating runtime/Pi session.
This is not **Continue work**, which starts fresh independent work, nor a Pi
follow-up message queued behind an active run; see `GLOSSARY.md`.

- `i` edits the prompt with the same multiline Apply/Cancel controls. The chat's
  unsent draft and attachments stay untouched; this attempt has no attachments.
- `w` **When** opens the same Org calendar/date-time reader as saved-job timing,
  defaulting to the selected time or about five minutes ahead. Short inputs such
  as `15:30` and `+1d 09:00` avoid typing a full date. The resolved local time and
  UTC offset remain visible, and repeated DST times require choosing an offset.
  Choose a future time; opening the composer alone still selects no time.
- `v` inspects full prompt, provenance and inherited settings read-only.
  Workspace, model, preset, Tools and target are not editable in this mode;
  reusable Save, Run once and after-run actions are absent.
- `s` **Schedule** explicitly authorizes the reviewed one-shot and opens its
  Jobs Run report. Scheduling sends no prompt and starts no runtime. `q` or
  Transient quit discards staging only. Ordinary New job still creates
  independent work, even when invoked from this chat. If the conversation
  check fails or is interrupted (`C-g`) before the attempt is recorded, nothing
  is scheduled and the composer keeps the prompt and time for another Schedule.
  Once recorded, a later failure or interruption keeps the attempt; inspect it
  in Jobs → Runs.

The pending attempt appears in **Runs**, not as a reusable definition. Its
report prominently shows the due time, destination and cancellation. While the
attempt is still scheduled, use **Actions → Run now** (`n`) to consume that same
attempt immediately instead of waiting. This preserves the original due time
and records when Run now was requested; it retires the original timer rather
than creating another run. Ordinary queue/concurrency limits and fresh
conversation verification still apply, so Run now does not guarantee immediate
delivery to a busy or changed conversation. It cannot retry a finished/not-sent
attempt or reconnect a lost runtime. At most
one unfinished scheduled attempt targets a runtime. Replacing a pending
scheduled/queued attempt requires confirmation; active or uncertain work must
be inspected rather than silently replaced. Cancel before submission sends
nothing. Finished unreferenced attempts can be deleted with ordinary run deletion.

While waiting, normal chat use is not locked. Renaming the Pi session or selecting
another model does **not** cancel the attempt. It uses the authoritative model
verified immediately before dispatch, not the scheduling-time model; reports keep
those two settings separate. Failed/same-model selections do not invent a change.
Submitted prompts, steering and follow-up messages still cancel before competing
input is sent, even if Pi later rejects/handles that input. Editing an unsent draft
is harmless. Source changes (including switching away and back), actual history
changes, process replacement or loss of chat ownership invalidate the intent.
A due attempt that is busy, changed or cannot be verified becomes visibly
**Not sent**; it does not poll until the chat is idle.
An unchanged due attempt uses ordinary queue/concurrency limits and is checked
again after any capacity wait and immediately before submission. A full queue
records not sent, without a hidden backlog or retry. There is no preferred-runtime,
saved-file, fresh-conversation or local-target fallback.

Invalidation records a bounded cause, triggering command/event where known, and
changed field names—never prompt bodies or raw RPC payloads. The still-matching
originating chat receives one source-qualified status without stealing focus;
it survives repaint but is cleared with the source. Use
`M-x pichat-job-review-continuation` there to inspect the exact attempt, or
`M-x pichat-job-reschedule-continuation` to review its prompt with a fresh capture
and **no selected time**. Choose When and explicitly Schedule again; neither
command sends automatically. The run report also offers **Actions → Reschedule…**
(`s`) for pending scheduled/queued attempts and not-sent attempts with a matching
notice still retained by the originating chat. The exact source must still be
live, idle and synchronized; reports never reconnect or find a runtime from stored
IDs. This opens the same composer with a fresh capture, the previous prompt and
**no selected time**. Cancel leaves the original attempt unchanged; explicitly
scheduling a replacement of pending work retains the existing confirmation.
Stale notices cannot act on a rebound source. Legacy reports without
cause/dispatch-model evidence remain readable.

Emacs, the captured chat and its runtime **must remain alive**. A late timer,
including after sleep, attempts delivery once when it wakes; the chosen time is
not a delivery deadline. Scheduling does not detect quota/reset times or establish
that provider capacity will be available. Closing a pending chat cancels the
intent and retains that chat's ordinary close/stop policy. On Emacs restart,
pending scheduled/queued attempts are cancelled; possibly dispatched attempts
remain uncertain. Live bindings are never restored or reconnected from metadata.

During dispatch/execution a temporary guard blocks competing prompts, source
changes and reconfiguration. Extension UI responses remain available. A valid
attempt sends one normal prompt, not a steering/follow-up message. Existing
automatic retry/compaction settings remain in force: one submission is not a
promise of one provider call. Completion requires an attributable new result,
settlement, canonical synchronization and fresh idle/empty-queue verification.
Earlier answers/errors cannot stand in for this attempt. Handled/queued prompts,
transformed input that cannot be attributed, process loss or ambiguous dispatch
remain uncertain and are never automatically retried.

Successful completion restores prior guards/hooks and leaves the runtime and
ordinary writable chat alive, with its settings and preferred designation
unchanged. Due-time execution does not select the chat. Active cancellation
requires the report's confirmation and source-qualified abort; its acknowledgment
is not proof that tools stopped. Uncertain attempts retain capacity and guarded
ownership until explicit inspection and **Release reservation**. Release restores
input only after durable acknowledgment, without stopping or resuming the runtime.
There are no recurring schedules, after-run chains, automatic reconnect/replay,
or authored/reusable definitions targeting a live conversation. Local Pi is
covered by offline real-Pi and live-UI checks; SSH uses the same exact live RPC
endpoint and has deterministic coverage. Real-SSH acceptance for this mode
remains separately opt-in; do not infer it from local or inert-endpoint fixtures.

### Plan work is an ordinary prompt job

Install the plans skill on the chosen target and ensure it can access the
execution checkout and authoritative plan. For example, submit ordinary multiline
instructions (fill the placeholders before running):

```text
Use the plans skill to run <plan-id> at <authoritative-plan.org>, only the exact
heading <full phase heading path>, in <execution-checkout>. Inspect the current
plan and actual work first. Stop at that phase boundary or a human-acceptance
gate. Do not start adjacent phases, infer approval, commit or push. Update the
authoritative record and report checks/blockers. If the plan, phase or skill is
missing or ambiguous, stop; do not create a substitute execution record.
```

Choose a preset with the tools that work requires. PiChat does not parse phase
headings or prove human approval; the agent and plans skill handle bookkeeping.
Avoid simultaneous changes to a shared authoritative plan from different worktrees:
PiChat does not lock workspaces or discover plan references in prompts. Skill use and
plan access are not guaranteed merely by putting these instructions in a job.

`pichat-jobs-max-concurrency` defaults to 3 and the shared bounded queue to 20
(`pichat-jobs-queue-limit`). Manual submissions reject a second queued/active
occurrence of the same definition; lifecycle submissions may queue but are
serialized by definition during admission.
Different jobs may execute concurrently in the same workspace, including old
jobs with saved resource/access metadata. There is no workspace lock, access-mode
inference, or automatic worktree/workspace isolation. Arrange separate workspaces
or avoid concurrent submissions when changes could conflict. Same-job exclusion,
global concurrency, runtime ownership and saved-session duplicate-writer guards
remain independent safeguards; they do not prevent conflicting file edits.

Prompt acknowledgment is not completion. A run finishes only after agent
settlement, a snapshot requested after that settlement, and authoritative idle
state verification. Synchronization failure, process loss and interrupted
execution retain uncertain state and a concurrency slot; no work is retried/replayed.
Cancellation requests abort but does not equate its acknowledgment with stopped
tools. Aborted/abnormally ended work requires descendant/workspace
inspection before its slot can be released; legacy read-only declarations do not
waive this requirement. **Recheck remote Pi exit** reuses the
existing verified SSH lifetime observer where its process is retained; it cannot
prove descendant exit. The action is offered only with a retained verified SSH
lifetime, under Actions; local runs have no irrelevant SSH message.
Uncertain runs display **Needs inspection** in the existing table and report,
without extra scheduling columns or sections. Their reservations still occupy
global admission capacity, not a workspace lock. Same-job waits offer **Actions → Blocking run**.
**Release reservation…** (under Actions or via the selected-row command)
asks only for an inspection note; an empty note or cancellation changes nothing.
Submitting a note may start queued jobs and does not stop running tools. It
records an explicit human acknowledgement as Needs review, not verified shutdown
or success.
Release does not retry or continue work; **Continue work…** is separate. Its resolution
time is separate from verified finish time. Older records without timeline fields
show unavailable times rather than inferring them from the last metadata update.

Metadata defaults to `pichat-jobs-file` (`pichat/jobs.json` under
`user-emacs-directory`). This repository overrides it in `user/pichat.el` with
`(my/emacs-local-dir "pichat/jobs.json")`, keeping runtime data in the gitignored
`.local/pichat/` directory rather than the package sources. It is versioned
data-only JSON, atomically replaced with 0600 permissions, and may contain
sensitive prompts/arguments. Use one owning
Emacs per metadata file; changed-file/foreign-lock checks fail rather than
silently overwrite history. Opening Jobs first initializes restart reconciliation:
queued work and pending existing-conversation schedules are cancelled,
potentially dispatched work remains uncertain, and
old runs are not replayed. Reconciliation never generates new follow-up runs;
interrupted follow-up dispatch remains visible for inspection. Enabled schedules
restore future timers under the missed-start policy above. Subsequent browsing/
refresh never contacts Pi or dispatches execution. Metadata
has a 16 MiB limit. New run evidence is stored in content-addressed JSON beside
that file, in `<pichat-jobs-file>.evidence/` (0700 directory, 0600 files), with an
8 MiB UTF-8 JSON limit per run. Version-2 evidence includes the exact response,
response entry/source identity, run-end leaf and structured active-branch entries,
including tool output/thinking; it can be sensitive. Existing-conversation
captures additionally retain their pre-submit boundary and prompt entry, and
can include earlier conversation history. Data-only destination provenance does
not authorize reconnecting after restart. Version-1 Markdown-only
captures remain readable without migration. Overflow or publication failure retains
uncertainty and its slot instead of silently truncating a report or declaring completion.
Evidence is published before the metadata reference; interrupted commits may leave
unreferenced files. Back up/move evidence with metadata. There is no automatic
pruning of records, evidence, or saved Pi sessions; explicit run deletion retains
its saved Pi session file, and evidence only goes when you accept the offer
after a batch deletion or run `M-x pichat-jobs-collect-evidence`. Archive only when no
work/uncertain executions need preservation. Control waits default to 30 seconds
(`pichat-jobs-control-timeout`); active model work has no implicit timeout.

## Diagnostics: runtime troubleshooting report

Use `M-x pichat-show-diagnostics`, Chat Actions → **Diagnostics (cached)**,
`D` on a runtime-manager row (Evil Normal `g D`), or Jobs → Actions →
**Diagnostics**. All reach the same report for that runtime. Jobs keeps its
recorded execution-diagnostics view when no usable runtime is retained.

This is a **cached snapshot, not a live health check**. The header line names
the runtime (it is not part of copied buffer text). The overview is one compact
row per area: runtime, process, RPC, Pi session (ID, persistence and cached
saved-session path), configuration and execution context, even when no problems
were recorded. When a preset snapshot is available, Configuration shows its
name, description if set, and whether the preset kept or replaced Pi's default
system prompt, with or without additions. It reports the mode, not the prompt
text. Runtime and Pi session IDs are distinct. Values that repeat
another (transport equal to target, owner directory or host working directory
equal to the runtime working directory, translated Emacs paths) appear only when
different. Cached paths do not prove a file exists or was written; the
configured executable is not proof of the running version. Missing values are
collected on one `Unavailable` row. Only abnormal values are highlighted: an
error or stopped state, an exited process, a closed send gate, nonzero
pending/queued counts and recorded problems. See `GLOSSARY.md` for these
identity/lifetime distinctions.

Problems cover runtime/transport failures, canonical transcript and live-tail
compatibility notices, and available current Session History warnings. Areas
with records are listed with their summaries; the rest collapse into one
`none retained (…)` line, meaning a current cache contains no records, which is
not a health verdict. Areas without a current cache appear on the `Unavailable`
row. Stale source-bound sections are unavailable, not copied into the runtime
failure log. Safe problem summaries remain redacted and bounded, with metadata
only where retained.

Expandable evidence holds captured launch arguments, startup tool selections,
domain records, current or retained stderr/failures and incoming events.
Most headings show a short summary (counts, `empty`, `none` or `unavailable`);
domains without records have no evidence heading.

- **System prompt** shows what Pi stored for the active branch of the current
  Pi session. It appears only when that session's cached entries contain prompt
  text, so it is absent before the first request. It does not show changes made
  by extensions that rewrite the prompt for a request without storing it.
- **Additional system prompt** shows the text PiChat appended at launch. It
  appears only when the runtime's resolved preset snapshot contains non-blank
  appended text, including any contribution from `pichat-append-system-prompt`.

Both sections start collapsed and have no heading summary. When expanded, they
show plain text with line breaks preserved, up to
`pichat-diagnostics-view-value-limit` characters per section, with a
`[truncated by PiChat]` marker if needed. The captured launch command still
omits the values of `--system-prompt` and `--append-system-prompt`.

**Review before sharing:** prompt text can contain private data, and the report
can also contain paths and credentials.

Incoming events are a bounded retained subset, **not a complete request/response
trace**; the heading shows how many retained events are displayed (`N of M`).
Value truncation is labelled inline. Startup selections
are configuration, not proof that tools are active or healthy.

Opening, expanding and refreshing use retained state and non-launching local
process inspection only: no RPC, history fetch, process launch, settings edits
or local/remote file checks. One inspector belongs to each runtime, even across
Pi session changes or stops. Separate runtimes have separate reports. After
Forget, the snapshot and folds remain readable, but owner-dependent actions
reject it rather than selecting another runtime. Refresh preserves its owner,
return destination and each section's fold choice; new sections use defaults.
The latest failure expands automatically only on first opening.

`C-h m` documents native and optional Evil actions and related standalone setup
commands; the report contains no shortcut legend or setup chooser. Toggle an
evidence heading with TAB/RET/click; refresh with native `g` (Evil `g r`), and
return with `q`. Evil Normal also offers `za` for folding, while motions/search
remain Vim's. There is no setup key (`s` is unbound/disabled).

**Upgrade/reload:** rebuild PiChat and restart Emacs, or reload
`pichat-chat-diagnostics.el` and `pichat-evil.el`, then rerun `pichat-evil-setup`
if enabled. Reload closes old raw-mode buffers and removes the raw mode/keymap
and the commands `pichat-show-transport-diagnostics`,
`pichat-diagnostics-show-raw` and `pichat-diagnostics-setup`, with no aliases.
Remove any personal bindings to those commands. Reopen with
`pichat-show-diagnostics`; retained collectors are unchanged.

Chat notices are separate from retained diagnostic history. Each new failure's
notice disappears automatically after **5 seconds**, without deleting history,
changing the draft or attachments, or stopping the runtime. Customize
`pichat-diagnostics-notice-timeout` to change this delay in seconds, or set it to
`nil` for manual-only dismissal; the setting applies to newly recorded failures.
Reopening a chat or receiving unrelated updates does not restart a notice's clock.
Use `C-c C-0` or `M-x pichat-chat-dismiss-diagnostic-notices` to acknowledge
**all active chat notices** immediately. The notice displays this shortcut.
Dismissed or resolved notices do not reappear when the chat is reopened; a new
failure with identical text is a new notice. Active independent errors remain
visible together.

Successful compaction resolves only compaction failures captured before that
manual RPC request or matched automatic compaction-start/end attempt, within the
same source and process lifetime. Polling, unrelated successful RPCs,
failed/aborted compaction, and duplicate completions do not resolve them.
Successful authoritative transcript synchronization similarly resolves previously
captured malformed-RPC notices. Other errors remain until expiration or explicit
dismissal. Source-specific notices are not replayed after source rebinding
(including switching away and back); process-start/exit notices remain runtime-wide
until expiration, dismissal or process replacement. Retained history stays
available in the unified report, within the existing record limit.
See `GLOSSARY.md` for source and runtime distinctions.

Raw transport evidence is bounded **before copying or printing**, separately
from inspector display limits. Each failure's message, condition, program,
stderr, response and command share a 64 KiB string-byte / 1,024-value capture
budget; an event gets the same budget. Individual strings retain at most
16 KiB, without text properties. Nesting is limited to 16 levels; cycles,
repeated containers, opaque objects and exhausted traversal budgets become
`pichat-omitted`, while shortened strings say `[truncated by PiChat]`.
Snapshots are inspection data, not replayable RPC records.

Independent safety ceilings retain at most 20 failures and 512 events per
runtime: 1.25 MiB and 32 MiB of captured string bytes respectively, plus bounded
structure, omission-marker and metadata overhead. Slots are conservatively
charged the whole capture allowance. `pichat-diagnostics-record-limit` and
`pichat-rpc-event-log-limit` can lower those counts; larger settings do not
raise the safety ceilings. Event count `nil` now means the safety ceiling only,
not unlimited retention. The stderr character and inspector formatting limits
can lower the corresponding excerpts further. These bounds do not limit RPC
input/JSON decoding, event delivery to consumers, canonical transcripts,
attachments or recoverable submissions, nor do they certify peak process
memory. Notice acknowledgment, recovery and source/process expiry remain
independent of the retained evidence.

Standalone setup commands may launch a process or open editable configuration:

- **Check Pi executable/version** (`pichat-diagnostics-probe-pi`) runs the target
  executable with `--version` and reports in the echo area/`*Messages*`. It does
  not validate authentication, model configuration, RPC startup, or
  `pichat-rpc-command` wrappers.
- **Open interactive Pi setup** (`pichat-diagnostics-open-interactive-pi`) opens
  a separate terminal for `/login`, `/model`, and `/settings`. A live terminal
  is reused only when its target/transport, working directory, effective command,
  environment, and executable search context match. A mismatch opens another
  terminal without stopping the existing process. Local wrappers/containers
  require explicit `pichat-diagnostics-interactive-command`; PiChat does not
  guess how to remove RPC arguments from arbitrary commands. For an SSH target,
  this command refuses to open a local terminal; run interactive Pi setup
  directly on the target instead.
- **Open settings file** (`pichat-diagnostics-open-settings`) visits the owning
  local or SSH target's settings file, not `auth.json`.
- **Customize PiChat** (`pichat-diagnostics-customize`) opens the `pichat` group.
  `pichat-diagnostics-customize-transport` remains a compatibility alias.

Pi-specific helpers reject backends without the required capability; Emacs
customization remains available. No setup action is automatic, and opening
diagnostics never repairs, restarts, or edits a runtime. The version probe's
result is not retained in the report.

This repository's personal menus offer chat `SPC m ? D` for the report and
inspector `SPC m r` / `SPC m q` for refresh/return, plus `SPC m TAB` to toggle
evidence at point.
The manager's existing `SPC m D` remains unchanged. In Insert state use
`M-SPC m`; native mode keys remain usable without these personal menus or Evil.

### Inspection functions

`pichat-debug.el` returns the same retained state as plain Lisp data, for
`M-:` or an `emacsclient --eval` caller such as an agent. Each function takes a
runtime ID, a chat buffer or its name (except `pichat-debug-runtimes`), and none
sends RPC, launches processes, reads files or changes state.

- `pichat-debug-runtimes` / `pichat-debug-runtime`: one plist per retained
  runtime: chat buffer, name, state, liveness, preferred, streaming/compacting/
  retrying, RPC requests awaiting a reply, the chat's queued (steering .
  follow-up) counts, pending user-input requests, preset, model, persistence,
  Pi session ID, saved session file and working directory.
- `pichat-debug-events RUNTIME &optional COUNT FULL TYPES`: the COUNT
  (default 10) most recent retained RPC events, oldest first, summarized to
  `type`, `command`, `id`, `success`, `error`, `method`, `name`, `reason`,
  `toolName` and `isError` (long strings shortened) plus the names of other
  keys. FULL returns the retained raw events, which are the same bounded subset
  the report shows. By default streaming updates (`message_update`,
  `tool_execution_update`) and display-only extension requests (`setStatus`,
  `setWidget`, `setTitle`) are skipped; TYPES `t` keeps every event, and a list
  of type strings keeps only those types.
- `pichat-debug-tail RUNTIME &optional CHARS` and `pichat-debug-stderr`: the
  last CHARS (default 2000) characters of the chat buffer as displayed, or of
  Pi's stderr, without text properties. For the conversation's messages use
  the Chats tool function `pichat-chat-tools-read`.
- `pichat-debug-diagnostics RUNTIME`: the report's sections as
  `(TITLE SUMMARY…)` lists of redacted problem summaries.

Results can still contain prompts, paths and credentials.

## Evil integration

PiChat does not depend on Evil. Evil users can start editable chat buffers ready
for typing while leaving read-only PiChat views under their native Emacs
bindings:

```elisp
(with-eval-after-load 'evil
  (evil-set-initial-state 'pichat-chat-mode 'insert)
  (evil-set-initial-state 'pichat-chat-compose-mode 'insert)
  (evil-set-initial-state 'pichat-view-mode 'emacs))
```

`pichat-view-mode` is the common parent of PiChat's read-only history, preview,
details, diagnostics, and report buffers. Configuring that parent does not alter
unrelated `special-mode` buffers. Non-Evil users need no additional setup.

For Vim-first navigation, the optional `pichat-evil.el` layer keeps those views
and the runtime manager in Evil Normal state while preserving their native
Emacs keymaps for other users:

```elisp
(with-eval-after-load 'pichat
  (require 'pichat-evil)
  (pichat-evil-setup))
```

This repository enables that layer in `user/pichat.el`. In chat, Normal-state
`RET` recalls a queue-panel item or toggles a submitted-message disclosure when
on one, otherwise retaining Evil's movement; enter Insert state to send with `RET`, or use
`C-c C-c` / `SPC m s` from either state. In read-only views, `q` uses the
PiChat-specific close/return policy instead of Evil Collection's generic
`quit-window`. History uses `j/k` for entries, `RET` to jump, `za` to fold,
`zv` to preview, and `gr` to refresh. The runtime manager uses `RET` to open,
`zv` to toggle its preview, and `gr` to refresh. Runtime and response previews
also use `gr` to refresh. Structured branch, runtime-manager and Jobs
conversation previews use `za`, `RET` or `TAB` on disclosure headers, and
`C-c C-d` for full tool details; `w` keeps Vim word motion (use
`M-x pichat-transcript-view-copy-skill` to copy a skill invocation).
In rendered response views, `]r` / `[r` navigate
next/previous settled prose responses without taking over Evil's `n` / `N`
search repeat. The local
`SPC m` menus provide preview, details, and other PiChat actions without
taking over Vim's `/`, `n/N`, `v`, `f`, `t`, or `C-o` in Normal state. In chat,
`[[` / `]]` move between user messages, `[a` / `]a` between activity-group
headers, and `[t` / `]t` between visible tool blocks. These Normal-state
bindings leave literal brackets available in Insert state. Consult's
`C-o` preview remains a minibuffer control. The single-key lists below describe
native Emacs bindings; the Evil-specific keys above and `SPC m` menus apply
when this optional layer is enabled.

## Local verification

This repo loads PiChat through `user/pichat.el`.

Exact tested Pi releases and previously reviewed upstream RPC changes are
recorded in [`PI_COMPATIBILITY.md`](./PI_COMPATIBILITY.md). Before testing an
upgrade, run `pichat/test/report-upstream-rpc-changes.sh` to list changes to
Pi's RPC and session-format/compaction documentation since the recorded review
watermark. Earlier session-format changes require a separate backfill. Compatibility is advanced only after the
complete real-Pi suite passes; see [`TESTING_GUIDELINES.md`](./TESTING_GUIDELINES.md).

Commands:

- `M-x pichat` — open the preferred current-scope chat
- `M-x pichat-global` — open the preferred global chat
- `M-x pichat-launch` or `C-u M-x pichat` — configure an advanced launch;
  choose `p` for an independent named preset, or use the default manual preset
- `M-x pichat-session-manager` — manage all retained RPC runtimes
- `M-x pichat-smoke-test` — start Pi RPC and call `get_state`
- `M-x pichat-stop-session` — stop current RPC process
- `M-x pichat-add-reference` — insert a DWIM Emacs reference into a PiChat prompt

Chat keys:

- `RET` / `TAB` or mouse-1 on a skill header — expand/collapse that invocation
- `w` on a skill header — copy its original full Pi message

- `RET` / `TAB` or mouse-1 on a long submitted user block — expand/collapse it
- `w` on that block (Evil Normal `g y`) — copy its original full message text
- `RET` — send the editor prompt when idle, queue a follow-up during a run,
  or hold it during compaction outside a run (Emacs or Evil Insert state).
  On a queue-panel item, recall it; in Evil Normal state elsewhere, toggle
  a submitted-message disclosure or otherwise move as usual
- `M-RET` — send the editor text/images as steering during a run; hold during
  compaction outside a run, or start a prompt when idle
- `S-RET` — insert newline
- `C-c C-k` — abort; clear Pi's queue and prepend its text to the current draft,
  restoring matching images; compaction-held input becomes recoverable
- `C-c C-y` — recover a failed/uncertain submission first; otherwise recall the
  newest held message, or recall all of Pi's queue (text and matching images).
  Held/Pi-queue recall requires an empty text-and-image draft
- `RET` / `d` on a held panel item — recall / delete that item; `RET` on a
  queued-in-Pi item recalls the whole Pi queue (no single-item deletion)
- `M-x pichat-chat-discard-recoverable-submissions` — discard saved recovery drafts
- `C-c C-i` — attach a bounded PNG, JPEG, GIF, or WebP file
- `C-c C-q` — select and remove one pending image
- `C-c C-u` — attach an image through the first available clipboard adapter
- `C-c C-j` — capture and attach a screenshot
- `M-x pichat-chat-clear-attachments` — clear pending images without affecting
  submissions already in flight
- Image-only prompts are controlled by
  `pichat-attachments-allow-image-only-prompts` and are disabled by default
- `M-x pichat-show-diagnostics` / local `SPC m ? D` — cached runtime report;
  see “Diagnostics: runtime troubleshooting report” above for evidence warnings,
  standalone setup helpers and ownership rules; use `C-h m` for actions
- Ordinary chat status shows only bounded, redacted diagnostic summaries and
  distinguishes local startup/process exit failures from valid Pi RPC errors
- `C-c C-0` — dismiss active diagnostic notices, preserving diagnostic history
- `C-c C-o` — manually compact; the editor remains usable (see below)
- `M-<up>` / `M-<down>` — browse submitted prompt history
- `M-x pichat-chat-steer` — read steering text in the minibuffer; hold during
  compaction outside a run, otherwise use Pi's queue-only steering command
- `C-c C-f` / `M-x pichat-chat-follow-up` — read follow-up text in the minibuffer;
  queue during a run, hold during compaction outside a run, or start immediately
  if idle. These minibuffer commands leave the editor text/images untouched
- `M-x pichat-chat-set-steering-mode` / `M-x pichat-chat-set-follow-up-mode` — configure Pi queue delivery
- `C-c C-n` — new session; asks `Discard conversation?` only for an ephemeral
  runtime or a running turn
- `C-c C-e` — name current session
- `C-c C-m` — cycle model
- `C-c C-t` — cycle thinking level when supported by the selected model
- `M-x pichat-chat-set-thinking-level` — choose a specific level from those
  supported by the selected model
- `M-x pichat-select-default-model` — asynchronously search Pi's available
  models and set `pichat-default-model` for future plain Pi RPC processes. The
  setting is passed through `--model`; invoke the command with `C-u` to clear
  the override. A complete `pichat-rpc-command` remains authoritative and
  disables model selection, but does not prevent clearing the override
- Click the model ID in the compact `MODEL.THINKING` mode-line control — change
  the active runtime's model through Pi RPC. Pi's `set_model` also writes that
  choice as its global default for future processes. Use the `m` switch in `pichat-launch` when the selection must be
  run-local. Model availability comes from the current Pi runtime's cached
  snapshot and does not force a catalog refresh
- Click the thinking suffix in that control (for example, `.H`) — cycle Pi's
  model-supported thinking levels; non-reasoning models omit the suffix, while
  unavailable and failed controls display `.?` and `.!`
- `C-c C-x` — Pi command/template/skill picker
- At the beginning of the prompt, type `/` and invoke completion-at-point to
  complete currently available Pi commands, templates, and skills
- `C-c C-p` — open **Session History** for the current session file
- `C-c C-b` (or chat-local `SPC m ? b` in this repository) — switch the
  active runtime to a selected saved session, keeping its owner scope and tab.
  `C-u C-c C-b` forces the basic picker. In the archive-backed switch picker,
  Consult Embark `j` switches the originating runtime and opens Session History
  at the selected content match; `RET` switches without jumping.
- `M-x pichat-sessions-browse-files` (or global `C-c p b` in this repository)
  — browse saved sessions and open a selection in a new independent runtime
  rooted at its recorded working directory; the existing runtime is untouched.
  A compatible live `pi-archive` or explicitly trusted standalone archive
  enables Consult search; otherwise the basic file picker is used. A prefix
  argument forces the basic picker. In this repository, independently opened
  chats use the same project-tab display policy as manager `b`.
- `C-c C-r` — browse the active persisted session's resolved archive parent and
  direct children; this uses the same bounded relation picker, preview, and
  loading actions as archive search and does not alter the live source
  back/forward stacks until a related source is explicitly loaded
- `M-x pichat-sessions-return-to-origin` — return to the previous persisted
  source session in the current fork/clone chain
- `M-x pichat-sessions-forward-to-fork` — move forward again in that persisted
  fork/clone chain

Session History and saved-session browsing are separate operations. Session
History displays every branch in the current file and identifies Pi's active
path; it never treats an entry as a session file. Rich saved-session browsing
normally uses the archive maintained by a compatible `pi-archive` extension
loaded in the exact active Pi RPC process. PiChat
recognizes the versioned `pi-archive-status-v1` command, resolves
`../bin/pi-archive-query.mjs` from that command's extension source, and validates
query protocol 1, physical schema 3, stable API 1, search policy 1, and the
standard `~/.pi/agent/archive.db` path. Without a live process, an explicitly
configured `pichat-archive-standalone-source` supplies the trusted extension
source and uses the same relative helper and status validation. A live process
remains authoritative when one exists. Standalone browsing is read-only and does
not refresh an archive that no Pi process is currently maintaining. PiChat
invokes the matching helper with argv and never queries or mutates SQLite. It
does not start Pi merely to discover this capability.

Protocol v1 accepts local capabilities and live SSH capabilities validated
through the owning session's exact transport. Extension provenance is checked
in runtime path space, and the matching helper executes beside Pi against the
standard archive under that runtime's home. PiChat never translates package
provenance through presentation mappings or opens/copies SQLite itself. Docker,
legacy wrappers, custom databases, inaccessible sources, and ambiguous
capabilities use the basic picker. Missing
Consult or Node.js, an unavailable archive, or incompatible status also uses the
basic picker. A prefix argument bypasses discovery and immediately uses that
picker.

Capability validation and ordinary archive metadata, preview, and relation
requests use `pichat-archive-run`. Each helper captures an 8 MiB stdout limit
(`pichat-archive-output-limit`) and a separate 64 KiB stderr limit
(`pichat-archive-stderr-limit`) at startup. Exceeding either fails and terminates
that helper; PiChat never accepts truncated JSON or a truncated helper error as
a successful result. A zero byte limit permits only an empty stream. These are
retained-capture bounds, not limits on a single delivered chunk, OS/transport
buffers, or the helper's own memory.

Status validation defaults to five seconds (`pichat-archive-discovery-timeout`),
and ordinary queries to fifteen (`pichat-archive-query-timeout`), after process
startup returns; synchronous TRAMP setup is not timed. Direct callers of the
helper runner can disable its timer with nil or a nonpositive timeout; this does
not change the separate RPC command-discovery deadline. Discovery owns
cancellation of its status helper;
request callers may cancel the returned process with
`pichat-transport-delete-process`, and `pichat-archive-reset` cancels
archive-boundary helpers. SSH endpoint disposal waits for its captured
connection to be idle; cancellation is not remote-exit evidence. Capture buffers, pipe endpoints and timers
are released before terminal callbacks. Endpoint cleanup does not certify remote
or descendant shutdown. Consult's separate streaming search stage captures the
same independent stdout/stderr limits per query and uses the query timeout.
Overflow ends that search and invalidates its capability; complete caller errors
still permit query correction. Supersession, cancel and destroy retire only the
owning query's endpoints and timers. These settings never cap or truncate
canonical Pi RPC transcript data.

Archive browsing first offers the current project, all projects, and exact
nonblank cwd groups returned by the archive. An Embark collect/export rerun
reopens the selected project's search directly, with the prior query restored;
the project picker remains the entry point for a new browse command. Search
results are one candidate per session: explicit session-name and fallback-title
matches rank ahead of visible
user/assistant content matches, while thinking, tool calls, tool results, and
other archive document kinds remain excluded. Empty input lists recent sessions.
Unqualified terms are conservatively quoted and joined with FTS `AND`.

Saved-session completion uses a compact-ID-first identity followed by a bounded
human-readable title. Activity time, match kind, relation state, CWD, and hit
count occupy aligned display-annotation fields after a visible separator. This
keeps stable fields comparable across rows and prevents one long title from
pushing all metadata out of view. The complete session record remains the
selection, preview, and Embark target, so duplicate visible ID/title prefixes
cannot select the wrong session. Customize
`pichat-sessions-completion-title-width` to adjust the identity column.
When the active pi-archive helper recognizes a complete Pi skill invocation as
the title prompt, its display title shows `[skill] name — trailing request`
(or `[skill] name` without a request). The saved-session browser uses that
archive-provided title without changing the original archived prompt or the
compatibility title; explicit session names still take precedence.

Field queries can be combined: `name:"session name"` searches explicit names,
`text:"exact phrase"` requires one visible message to match, and `role:user` or
`role:assistant` restricts a free/text content query. Role-only and
name-plus-role-only queries are rejected. The relation annotation uses `↑` for a
resolved parent, `↑!` for a missing parent reference, `↑?` for an ambiguous
parent reference, and `↓N` for the number of direct children. Indicators combine,
as in `↑↓2`, because a session can have both a parent and children. Set
`pichat-consult-relation-indicator-style` to `ascii` for `P`, `P!`, `P?`, `CN`,
and combined forms such as `P/C2`.

Saved-session browsers hide Pi sessions recorded by job runs by default
(`pichat-sessions-hide-job-sessions`), including those of deleted runs. Jobs
metadata is read without starting Jobs; scheduled continuations borrow an
existing chat and remain visible. The
archive-backed picker starts narrowed to chats: use Consult narrowing key `j`
for job-run sessions only, `c` for chats, or widen (for example `DEL` on empty
input) to show both. Narrowing filters each bounded archive result batch, so
hidden job-run sessions still count toward `pichat-consult-session-search-limit`.
The basic picker omits job-run sessions while the option is non-nil.

An archive compatibility title remains the explicit session name, complete
transcript's first prompt, or session ID. The displayed title prefers an
explicit name and then a conservatively identified prompt introduced by the
child. Empty children and children whose branch prompt cannot be established
safely retain the inherited compatibility title; the relation indicator and
short session ID still distinguish them.

`C-o` previews bounded archived conversation context, the immediate relation
summary, and lazily loaded fork-point evidence without changing Pi's active
session. `C-c C-r` opens a bounded Consult picker for the selected session's
resolved parent and direct children; use Consult narrowing key `p` for the
parent and `c` for children. `RET` opens the selected session independently in independent-open browsers,
while the chat's switch browser uses `RET` to switch. With Embark, `j` in the
switch browser switches the originating runtime and opens Session History at a
loadable best entry; independent-open browsers omit switch/jump actions.
`r` also browses relations, and relation candidates inherit the browser's actions. `RET` loads only a resolved nested session whose source exists, and
loading still goes through ordinary PiChat path-mapping checks. Relation
metadata has no content-match entry, so `j` opens Session History at its normal
current position rather than treating fork evidence as loadable. `C-g` returns
one browser level: to the prior relation set, or to the same archive project and
query. Empty or failed drill-downs likewise return to the prior picker while the
capability remains current; a stale or invalidated archive capability returns to
the originating non-minibuffer view.

The raw `parentSessionPath` is historical header metadata, not a loadable parent.
Resolved relations are separate records. `forkPointStatus: observed` provides an
exact historical `selectedEntryId` and `before`/`at` position, while `derived`
provides only conservative shared-base evidence. Neither proves current entry
loadability, and no relation indicator or view distinguishes `/fork` from
`/clone`. Archive relations never modify PiChat's live source back/forward
stacks.

Session History does not implement Pi's same-file `/tree` navigation: activating
history creates and rebinds to a new session with `fork`, rather than changing
the active leaf in the current file. `clone` likewise creates and rebinds to a
new session, always from Pi's current active branch rather than the selected
history row.

Session History starts with the `no-tools` filter. Filters cycle with `F` in this order:

- `default` — conversation entries and tool results, without bookkeeping rows;
- `no-tools` — `default` without tool-result rows;
- `user-only` — user-message rows only;
- `labeled-only` — entries carrying resolved Pi labels, not raw label records;
- `all` — every valid entry, including bookkeeping rows. Pi `context_edit`
  entries are hidden by the default filters and shown here with their target and
  omission/replacement kind; replacement content is not rendered. These edits
  affect future model context, not the raw conversation transcript.

A non-current assistant entry containing only tool calls is hidden unless it
represents an error or abort. The current position remains represented when a
filter would otherwise hide it. `/` searches visible metadata
case-insensitively and requires every whitespace-separated token to match;
empty input clears the query.

Session History keys:

- `RET` — jump to and reveal the selected entry when it is present in the
  owning chat's active transcript; use `v` for entries on alternate branches
- `f` — explicitly fork the selected user prompt in the current runtime;
  direct RPC fork targets must be user-message entries
- `C-u f` — fork the selected user prompt into a new chat in an independent
  runtime, leaving the original chat and draft intact. Requires a saved session.
  In Session History, Evil Normal uses `C-u` as a prefix rather than scrolling.
- `v` — preview the full immutable root-to-entry branch with chat-style
  messages, thinking, tool blocks and historical records; point lands on the
  selected entry, expanding its containing activity group when needed (a tool
  result lands at its merged tool block)
- `TAB` — fold or unfold the current branch segment
- `n` / `p`, `<down>` / `<up>` — move between visible entries
- `M-n` / `M-p` — move between visible branch segments
- `<` / `>` — move to the first / last visible entry
- `/` — search visible history metadata with AND-token matching
- `F` — cycle the filter described above
- `g` — refresh history from the current source
- `d` — show bounded raw details for the selected entry
- `C` — clone Pi's current active branch, regardless of the selected row
- `b` — browse saved session files
- `q` — return to the owning live chat buffer
- `?` — describe the mode and its bindings

### Emacs bookmarks

Use the ordinary Emacs bookmark commands with a persistent Pi runtime whose
saved session file already exists:

- In a **chat buffer**, `C-x r m` (`bookmark-set`) bookmarks the current saved
  Pi session, regardless of point. The bookmark opens its chat, not a transcript
  position or an unsent draft.
- In **Session History** (`C-c C-p` from chat), put point on an entry row and use
  `C-x r m`. This bookmark opens Session History at that exact entry, even on an
  inactive branch. It does not activate the branch. If a search, filter, or
  folded branch hides the row, reveal it in Session History and retry the jump.

Use `C-x r b` (`bookmark-jump`) from any buffer. Bookmarks live in Emacs's
ordinary bookmark file and follow its usual save settings (`M-x bookmark-save`
to save explicitly). They survive buffer closure, stopping the original runtime,
and restarting Emacs, provided PiChat's package autoloads and target configuration
are available in the new Emacs. A manual load-path-only setup without generated
package autoloads needs `(autoload 'pichat-bookmark-jump "pichat-bookmark")`.

A jump reuses a compatible live runtime already hosting the exact saved Pi session
without reloading it. Otherwise PiChat opens the saved session independently in
its recorded project directory with the current default preset, not the original
runtime's preset. Jumping does not switch another runtime, change which runtime
is preferred, or send a prompt. A conflicting or unverified PiChat writer can
block a jump; inspect the runtime manager before retrying.

Ephemeral or not-yet-written Pi sessions cannot be bookmarked. Bookmarks record
the saved file, Pi session ID, project directory, target and (for Session History)
entry ID, not a copy of the conversation. They do not follow moved or archived
files, replaced sessions, or changed target/path mappings. Restore access to the
original file and target, or recreate the bookmark from the intended session.

### Forking, cloning, and branch previews

A successful fork waits for the rebound session state, restores Pi's returned
prompt text into the chat editor, and focuses the prompt without an extra
repaint. If the editor is non-empty when state arrives, PiChat asks before
replacing it; declining keeps the draft and copies the fork prompt to the kill
ring. Pending, in-flight, and recoverable attachments are preserved. Fork
cancellation or failure leaves Session History and the chat editor unchanged.
Pi's fork response restores historical prompt text only; historical image
attachments are not restored.

Cloning rebinds to a new session without another confirmation, waits for its
refreshed identity, and focuses the chat prompt. The existing draft and image attachment
lifecycle are preserved. Cancellation, RPC failure (including an empty session),
or state-sync failure is reported without an extra repaint or a false success
message.

Branch preview keys:

- `f` — fork the nearest preceding user prompt on this exact branch without
  another confirmation
- `t` — return to the exact originating Session History buffer
- `d` — show raw details for the selected preview entry
- `q` — close the preview
- Shared transcript disclosure and tool-details controls listed above also apply;
  `d` remains raw selected-entry details, distinct from `C-c C-d` tool details

A preview remains readable after its originating runtime's source rebinds, but
its title is marked `STALE` and it cannot fork. Stale marking updates only the
header, preserving transcript text, folds and reading position. Previewing does
not change that runtime's source or Pi's active branch (see `GLOSSARY.md`). If
the resolved historical user prompt contained images, a message explains that
Pi restores its text only.

Source back/forward navigation is scoped to one Pi RPC session and is available
only when both the source and target have nonblank persisted session-file paths;
the paths need not exist on disk yet. Cancellation and switch failure leave both
stacks unchanged. Starting a new session or browsing to an unrelated saved
session clears the fork/clone chain.

Additional chat keys:

- `C-c C-v` — repaint from authoritative Pi session entries
- `C-c C-h` — render the canonical assistant response at point, or the latest
  canonical assistant response when point does not identify one
- `RET`, `TAB`, or mouse-1 on an activity header — expand or collapse that
  source-ordered tool group
- `C-c C-;` or `C-c ;` — expand or collapse the activity group header
  at point (use plain `;` after `C-c` in terminals that cannot send `C-;`)
- `C-c C-l a` / `C-c C-l A` — next/previous visible activity group header
- `C-c C-z` — cycle a visible child tool block between header and arguments;
  the selected child view survives parent-group folding
- `C-c C-d` — show full tool details/output, kind, title, and location at point
- `C-c C-g` — visit the local tool location at point
- `C-c C-w` — copy the local tool location at point
- `M-x pichat-chat-copy-tool-path` — copy only the local tool path at point
- Execute-kind tools display a concise title, explicit non-interactive command
  section, cumulative output snapshot, and normalized completion cause
- `M-x pichat-chat-copy-shell-command` — copy the exact execute command
- `M-x pichat-chat-copy-shell-output` — copy the complete retained output,
  including text omitted from the bounded inline display
- `M-x pichat-chat-rerun-shell-in-compilation` — optionally rerun the command
  through host Emacs compilation when
  `pichat-shell-presentation-enable-compilation-rerun` is enabled; this never
  uses Pi RPC and does not reproduce container or SSH execution
- `C-c C-l t` / `C-c C-l T` — next/previous visible tool block
- `C-c C-l u` / `C-c C-l U` — next/previous user message using stable logical
  node properties rather than fontification
- `C-c C-.` — jump by explicit priority to the latest running tool, pending
  extension request, non-empty live tail, or active prompt
- `C-c C-,` — open an expanded editor initialized from the trimmed current
  prompt, or return to its existing unsaved editor
- `C-c C-c` in compose — trim its text, replace the chat prompt without
  submitting, close compose, and return to the corresponding prompt position
- `C-c C-k` in compose — discard the compose editor without changing the prompt
- Compose editors are never silently reassigned after target-buffer death or
  source rebinding; failed replacement leaves their text intact. Applying or
  cancelling closes only the owned editor display, leaving later changes to
  unrelated windows alone
- `M-x pichat-chat-export-transcript-to-markdown` — export authoritative
  canonical transcript model data, including complete canonical tool output,
  without reading rendered, folded, or truncated buffer text

## Compaction and waiting messages

Use `C-c C-o` (`pichat-chat-compact`) for manual compaction. Typing `/compact`
and pressing `RET` in the RPC chat sends ordinary prompt text; it does not invoke
this command. During any observed compaction **outside an agent run**, regardless
of who started it, editor submissions (`RET`, `M-RET`) and minibuffer follow-up
or steering messages are held in Emacs instead of sent to Pi. The editor clears
for another message; editor images stay with their held message. Automatic
compaction/retry **during a run** continues to use Pi's own queue.

The read-only queue panel appears between the transcript/extension widgets and
the prompt only while messages wait. Numbered rows distinguish **held by PiChat**
from **queued in Pi**, show steering/follow-up intent, a bounded single-line text
preview and image counts (or unknown image provenance). They are not submitted
user-message blocks. Pi's queue is shown steering first, then follow-ups; its
status-line counts remain available. Consumed or recalled rows disappear.

After successful compaction, PiChat releases held messages in submission order,
one acknowledged request at a time. When idle, the first starts a normal prompt
(including steering alone); after Pi reports the run started, later messages use
their recorded steering/follow-up intent. Pi's native steering priority and
follow-up delivery mode still apply. New submissions during hand-off join behind
the held messages. If a chain finish notification is waiting on the same
compaction, its run starts first and the held messages queue behind it. No
synthetic `continue` prompt is sent. An uncertain submission is retained for
manual recovery, never automatically resent.

If compaction fails or is aborted, nothing held is sent: all held messages move
to recoverable submissions (`C-c C-y`) and their panel clears. Abort, source
rebinding (including a Pi session switch), process loss/replacement and chat
closure likewise retire automatic delivery and preserve unsent/uncertain input
for recovery. Closing with held input asks first. Recovery survives reopening
that runtime's chat, including when the default close policy stops the runtime;
a stopped runtime with recovery remains in the manager. Forgetting it or exiting
Emacs ends this in-memory retention. There is no restart persistence and no
automatic delivery to a different Pi session. See `GLOSSARY.md` for runtime,
Pi session, source rebinding and recoverable submission distinctions.

## Queue recall and images

With an empty text-and-image draft, `C-c C-y` first offers existing failed or
uncertain submissions; without those, it recalls the newest held message with
its exact images. Clear/send that draft before repeating to recall the preceding
held message. On a held row, `RET` recalls that specific item and `d` deletes it.
Recall refuses a nonempty draft rather than silently replacing it. These item
keys work in native Emacs and Evil Normal/Insert states.

For messages already **queued in Pi**, `C-c C-y` (after failed/held recovery) or
`RET` on any Pi-queued row recalls **all** steering and follow-ups, steering
first, joined with blank lines. Pi can only clear its entire queue; PiChat does
not remove one item and requeue the others. Recall does not abort the current
run. If Pi consumes a message before clearing, it is not fabricated back into
the draft. A changed draft/source or closed chat during the clear request keeps
cleared content as recoverable input instead of overwriting a later draft.

Pi's queue events and clear response contain text, not image data or stable item
IDs. PiChat restores its submitted images only for unique ordered text matches
against its retained copies. Duplicate text, external entries or mismatches fall
back conservatively to text with visible **unmatched images were not restored**
feedback; unknown provenance is labelled in the panel. Abort uses the same
matching rule while prepending queued text to the existing editor draft. Review
and reattach any missing images before sending again. Scheduled continuations,
Jobs and Pi's queue delivery-mode controls are unchanged.

## Chat Actions

`C-c C-a` or `M-x pichat-chat-actions` opens a small discovery Transient
for the originating chat: compose/recover a draft, pick a Pi command (which
sends), Imenu settled turns, Session History, switch a saved session, repaint
(fetches authoritative entries), export canonical Markdown, and cached diagnostics.
Opening or closing the menu neither sends nor fetches anything. Each suffix
calls the existing command in the captured chat, even if another buffer becomes
current. A changed source (including away and back), runtime process replacement,
or lost chat ownership rejects the old menu; reopen it. Stopped chats retain
applicable draft and cached-transcript commands; each command keeps its own
capability, liveness and asynchronous validation.

In this configuration, `SPC m ?` (Insert state `M-SPC m ?`) opens the same menu,
replacing the personal repaint, saved-session switch, Session History and
diagnostics inventory. Other fast shortcuts, all `M-x` commands and public APIs,
and direct send/abort/recovery keys are unchanged. Point-sensitive artifact and
tool actions stay at point/Embark; the menu does not rediscover them later.
Model controls, launch/reconfigure, Jobs, manager and setup menus remain separate.

## Native transcript and project navigation

`M-x imenu` in a chat selects settled user turns in the **active canonical
transcript** (see `GLOSSARY.md`). Labels use bounded canonical prompt text;
numbered turns remain distinct even with identical text. Selection resolves the
entry again after repaint and lands on its visible block start, retaining folds
and the unsent draft. A removed entry, dead chat or changed source rejects an old
selection, including after switching away and back. Provisional live-tail turns
are excluded until settlement. This works without a saved session file or a live
runtime; it never requests RPC data. Use Session History for alternate branches,
and saved-session browsing for other files.

Optional `M-x consult-imenu` uses the same index without a PiChat picker or
Consult dependency in the package. These source-validated special items support
selection, **not Consult preview**; moving through candidates does not jump or
change disclosure choices.

Project integration belongs in configuration, not another project registry. This
repository already offers **PiChat** (`P`) in `project-switch-commands` through
`my/project-pichat` in `core/project.el`. A minimal standalone configuration for
both the project prefix and project switching is:

```elisp
(defun my/project-pichat ()
  (interactive)
  (let ((default-directory (project-root (project-current t))))
    (pichat-launch)))
(with-eval-after-load 'project
  (define-key project-prefix-map (kbd "P") #'my/project-pichat)
  (add-to-list 'project-switch-commands '(my/project-pichat "PiChat" ?P) t))
```

Choose an unused prefix key in your configuration. Opening the launcher does not
start a runtime; its existing launch and owner-scope policies still apply.

## Emacs references

`pichat-add-reference` inserts a lightweight reference into a PiChat draft
instead of maintaining persistent Emacs-side context; it does not send the
draft. Invoke it from a source file, Dired, or compilation buffer. With
Bufferlo enabled, a sole chat local to the selected tab receives the reference;
multiple local chats require a choice, and no local chat prompts for a chat
rather than silently targeting another tab. Without Bufferlo, chats in the
source project's owner scope are preferred; ambiguity or no match prompts for
a chat. `C-u M-x pichat-add-reference` always asks for the destination.
An invocation in a chat targets that chat; without a region it prompts for a
file to reference rather than referencing the entire transcript.

Active regions in file buffers become file/line references, file buffers
reference the current defun/symbol/line, Dired references marked files, and
compilation buffers reference the source error location. Non-file buffers and
regions (including selected chat text) write their contents to a temporary
`.txt` file and insert its path as a reference; compilation buffers without a
resolvable error do the same.
Only the selected text is written for a region. PiChat uses Emacs's
`make-temp-file` and does not track or delete these files. Their lifetime depends
on the operating system's cleanup policy for the chosen directory; Emacs exit
and PiChat session closure do not remove them. Large contents (over 80,000
characters by default) require confirmation.

The temporary file must be readable by the destination Pi runtime. Local
runtimes default to Emacs's `temporary-file-directory`; SSH runtimes default
to the remote host's `/tmp` through TRAMP, without requiring a path mapping.
For mapped/container runtimes, or to override either default, set
`pichat-reference-temp-directory` to a writable directory shared with or mapped
to Pi; an unmapped override is rejected before writing. A custom directory
may not be cleaned automatically by the OS.

## Clipboard image acquisition

`C-c C-u` uses the first available clipboard handler. Stdout handlers (the
shipped `wl-paste` and `xclip` adapters) run locally beside Emacs with binary
pipes. Their retained stdout is bounded by the smaller of the per-image limit
and remaining total attachment capacity; overflow rejects the whole result.
Stderr is discarded, not retained or mixed into image bytes. These are capture
bounds, not bounds on delivered chunks, OS buffers or helper memory.

`pichat-attachments-clipboard-timeout` defaults to 10 positive seconds for these
stdout handlers. Emacs services process output and timers while waiting; `C-g`
cancels the owning invocation. Completion, overflow, failure, timeout and quit
release its process endpoints and temporary PNG. This is not proof of helper
descendant shutdown. A successful image is added only to the original chat's
unchanged draft/source, with capacity rechecked across pending, in-flight and
recoverable images. Nothing is sent automatically.

File-output clipboard handlers (such as `pngpaste`) and interactive screenshots
retain their existing blocking, post-capture validation behavior; this deadline
does not interrupt screenshot selection. Actual Wayland/X11 clipboard access and
platform screenshot UI acceptance remain manual checks, not claims from the
subprocess fixtures.

## Draft target boundary

Emacs integrations may capture a chat's unsent draft destination with
`pichat-chat-draft-capture`, then check `pichat-chat-draft-current-p` and use
`pichat-chat-draft-text`, `pichat-chat-draft-append`, or
`pichat-chat-draft-replace`. A target belongs to one chat buffer, its owning
runtime, and its exact captured Pi session source (including the reported
saved-session pathname). These are draft-editing operations, **not** prompt
submission: a stopped runtime can still receive draft text, while sending
requires the separate live RPC submission path. They do not alter pending
images or recoverable submissions. Reading with `pichat-chat-draft-text` keeps
the chat's point and window points; replacing or appending leaves point in the
new draft.

If PiChat learns a saved-session pathname after an action captured a nil
pathname—even for the same Pi session ID—the old action is conservatively
invalidated. Start the action again; it never silently retargets a different
source. This transition has been reproduced synthetically, not measured in an
ordinary Pi workflow. A verified restart of the same saved source retains
its draft target; an ordinary switch, including A → B → A, does not. A
verified unwritten-empty restart intentionally retargets existing compose
editors only after the new source has committed. Compose replacement still
preserves compose text on failure but does not roll back target text after an
injected insertion failure (W04 was closed without implementing rollback).

## Saved session storage

The basic saved-file picker reads local sessions from the configured directory
and remote session roots through the owning session's TRAMP transport.
It uses the same compact-ID-plus-bounded-title primary identity and annotates
each row with aligned modification-time and abbreviated-CWD fields. Its
structured completion table can filter by title, full or compact ID, CWD,
modification time, and relative session filename without placing those aliases
in the selected candidate or history. Annotations themselves remain display
metadata.

Archive-backed search uses the exact active Pi process and its validated local
or SSH archive capability or, when no process is live, the explicitly configured
local `pichat-archive-standalone-source`; it does not depend on
`pichat-sessions-default-root` being readable. The directory used by the basic
picker can contain the authoritative host files or a mirror that an external
tool maintains.  PiChat does not create mounts, synchronize files, check mirror
freshness, resolve conflicts, or write a mirror back to its runtime.

Set `pichat-sessions-default-root` to the host-visible session directory.  When
the host and Pi runtime paths differ, add mappings for both the session root and
the project.  PiChat translates a selected host session file before it sends
`switch_session` to Pi. It translates the saved runtime working directory back
to a host path. Independent opens start a new runtime owned by that directory;
explicit switches update the existing chat's `default-directory` but do not
change its immutable owner scope.

When `pichat-path-mappings` is non-nil, a selected saved session file must be
covered by a mapping.  PiChat rejects an uncovered file instead of sending a
host-only path to Pi.  If the saved working directory is not covered, PiChat
loads the session using its startup host working directory and reports the
missing mapping.  If an external mirror is stale or its runtime file no longer
exists, Pi reports the normal `switch_session` error.

For example, an external process can mirror Lima session files into a local
host directory:

```elisp
(setq pichat-sessions-default-root
      "/Users/me/Library/Caches/pichat/lima-sessions/")

(setq pichat-path-mappings
      '(("/Users/me/Library/Caches/pichat/lima-sessions"
         . "/home/me/.pi/agent/sessions")
        ("/Users/me/project" . "/workspace")))
```

The external process owns the copy schedule and direction.  A one-way,
read-only host mirror is recommended.

## SSH/TRAMP runtime

SSH runtimes are structured targets. PiChat uses TRAMP file handlers for RPC,
model listing, session files, and archive helpers; it does not construct an
`ssh` shell command. PiChat's interactive setup terminal is local-only: for
an SSH runtime, run interactive Pi setup directly on the target. A TRAMP project infers its remote target. A locally
visited mounted project uses the longest matching
`pichat-project-target-alist` entry.

```elisp
(setq pichat-targets
      '((lima-devbox
         :kind ssh
         :tramp-prefix "/ssh:lima-devbox:"
         :pi-executable "/etc/profiles/per-user/dev/bin/pi"
         :remote-path (tramp-own-remote-path)
         :runtime-home "/home/dev.guest"
         :path-mappings
         (("/home/mojo/Dev" . "/home/mojo/Dev")
          ("/ssh:lima-devbox:/home/dev.guest" . "/home/dev.guest")))))

(setq pichat-project-target-alist
      '(("/home/mojo/Dev" . lima-devbox)))
```

Mappings are `(EMACS-PREFIX . RUNTIME-PREFIX)` and use longest-prefix matching.
The example opens mounted `/home/mojo/Dev` files locally and guest-private
`/home/dev.guest` files through TRAMP. Equal reverse prefixes are rejected as
ambiguous. Target state is captured by each runtime, so local and SSH sessions
can coexist and later customization changes do not reinterpret settled links.

Remote Pi loads its own settings, credentials, extensions, skills, and session
store. PiChat does not inject host extension paths into SSH startup; the bundled
tool-control helper is acquired from a private cache on the target.
[Added extensions](#added-extensions)
are passed unchanged, as specs for the remote Pi. An explicit SSH target never falls
back to local Pi. Automatic reconnect, host/guest
session synchronization, and remote compilation reruns are not provided.

Use `M-x pichat-path-validate-mappings` from a chat to inspect its mappings,
`M-x pichat-diagnostics-open-settings` for the owning settings file, and
`M-x pichat-diagnostics-probe-pi` to check executable/version availability
through the transport, not RPC, authentication, model, or wrapper health.

### SSH startup asset cache

SSH runtimes and extension catalogue probes share the bundled tool-control
helper under `<runtime-home>/.pichat-assets`. Runtime startup also caches the
bundled job-authoring skill there unless `--no-skills` or `-ns` suppresses its
injection. Override the location per target with `:startup-cache-root`, an
absolute remote-native path (not a TRAMP name) whose parents already exist.
Local startup is unchanged.

PiChat verifies SHA-256, ownership, permissions and path safety before reuse.
A warm acquisition does not upload unchanged bytes, but still performs remote
checks. The target needs a POSIX shell, GNU coreutils and a filesystem that
supports hard links. Cache directories are private; symlinks, unsafe directory
ancestors or invalid entries cause acquisition to fail rather than load an
unverified helper. These checks assume the remote account, root and filesystem
are trustworthy.

Changed bytes get a new path so existing processes keep their old versions.
Cached versions persist across stop, cancellation and restart, without automatic
pruning. PiChat removes only its own publication staging; interruption or
connection loss can leave private staging behind. Do not delete cache versions
while any runtime or probe may still use them.

### SSH discovery and reconfiguration guarantees and limits

When opening or refreshing Tools on SSH, PiChat waits for MCP discovery and
its transport teardown before starting the extension catalogue probe. Deferred
work waits on the captured connection, not a global SSH queue; local discovery
can still run concurrently. A discovery timeout does not bound synchronous
TRAMP connection or file setup.

Guarded reconfiguration is supported on **Linux targets with readable procfs**.
The bundled helper must have reported the actual Pi process's PID, procfs start
time and boot ID when that runtime started. TRAMP's shell PID is not a substitute.
Older runtimes without this identity, other platforms and inaccessible procfs
remain blocked; there is no force-restart bypass.

Before stopping Pi, PiChat establishes an observer against the captured SSH
target and verifies that exact process is still present. Replacement requires
both an identity-qualified disappearance record and the observer's clean exit.
A dead local SSH endpoint, a successful signal command or transport EOF alone
is **not** remote-exit evidence. PiChat does not search for and signal remote
PIDs to force this transition.

`pichat-reconfigure-shutdown-timeout` (default 5 seconds) bounds observation,
not synchronous TRAMP connection/file setup or connection prompts. Timeout,
connection loss and probe failure retain the shutdown obligation and readable
restart snapshot. Retry/restore must freshly verify every unconfirmed original
or failed replacement process before starting another writer; Leave stopped
also requires confirmed exit. The restart retains its transport-qualified
saved-file key independently of active-attempt or endpoint liveness, without
reconnecting during claim lookup. The launcher's selected-session admission and
Jobs **Continue in chat** honor that claim, including after failed retry/restore
or an explicit Stop. Forget and chat closure refuse to discard an uncertain
writer's owner/snapshot; there is no acknowledgment bypass. Unknown writer
identities remain blocked when automatic recovery cannot verify them. Ordinary
verified local stopped-runtime behavior is unchanged. This does not extend the
duplicate-writer policy of other saved-session open/switch entry points.
A replacement must acquire its own verified identity before a saved source can
load or an unwritten source can commit.
Exit confirmation is independent of asset retention: shared cache entries persist
regardless of the outcome. Legacy runtimes with private startup files may
retain them until exit is confirmed. These actions never delete the saved
session file.

Runtime identity, owner scope, chat/draft, run-local model and captured target
remain stable. An existing saved Pi session is reloaded and verified, retaining
its source and active branch. A Pi session that has not been written yet and is
verified to contain no conversation instead intentionally receives a new Pi
session ID. Reconfiguration is not a Pi session switch or clone (see
`GLOSSARY.md`). This is not reconnection or resumption of an old
remote process. Source claims are Emacs-local: there is no distributed lock or
guarantee against unrelated external Pi writers.

Isolated real-SSH tests on Pi 1.5.1, Emacs 31.1 and TRAMP 2.8.2.31.1 cover saved
and unwritten restart, actual preset/Tools declarations, old-process absence
before each replacement, and injected post-reload failure/restore. Background-job
checks additionally cover captured-target completion, manual continuation into a
fresh Pi session with transferred previous run context, and an interval-triggered
worker followed by an ordinary captured review job. They independently verify
actual-Pi absence before each new process and after completion; they do not certify
modifying descendants or workspace safety. A separate live terminal Emacs check
drives Tools from ordinary launch, Jobs and confirmed reconfiguration. It checks
behavior programmatically, not visual layout. The SSH targets used for this
verification are separate loopback connections on the same host and filesystem,
not a cross-host or network-failure test.
Malformed evidence, lost probes, timeouts, cancellation and stale callbacks
are covered deterministically offline; shared network connections are not
interrupted by tests. See `TESTING_GUIDELINES.md` for reproduction commands.

## Docker runtime

PiChat talks JSONL over stdin/stdout, so Docker works by running Pi with `-i`
and no TTY.  A host bind mount gives PiChat direct access to saved sessions and
requires no synchronization:

```elisp
(setq pichat-rpc-command
      '("docker" "run" "--rm" "-i"
        "-v" "/home/me/project:/workspace"
        "-v" "/home/me/pi-agent:/home/pi/.pi"
        "-w" "/workspace"
        "my-pi-image"
        "pi" "--mode" "rpc"))

(setq pichat-sessions-default-root
      "/home/me/pi-agent/agent/sessions/")

(setq pichat-path-mappings
      '(("/home/me/project" . "/workspace")
        ("/home/me/pi-agent" . "/home/pi/.pi")))

;; Separate terminal command for /login, /model, and /settings.
(setq pichat-diagnostics-interactive-command
      '("docker" "run" "--rm" "-it"
        "-v" "/home/me/project:/workspace"
        "-v" "/home/me/pi-agent:/home/pi/.pi"
        "-w" "/workspace" "my-pi-image" "pi"))
```

Use `M-x pichat-path-validate-mappings` to inspect mappings. Because this
example sets a complete `pichat-rpc-command`, ephemeral and run-local-model
profiles and presets that override tools or prompts are not supported;
use a plain Pi command for those launches until a wrapper-aware command builder
is implemented.

## Emacs-defined tools

The PiChat bridge exposes Emacs-defined tools to Pi. Local runtimes load the
bundled bridge automatically when Emacs-defined tools are selected
(`pichat-bridge-extension-file` overrides it); SSH runtimes cannot use it.
Before each agent turn the bridge asks Emacs for the runtime's selected tool
definitions; there is no separate handshake. If Emacs answers with another
protocol version, the bridge declares no tools and its extension status reads
`incompatible-protocol:VERSION`. Use `pichat-define-tool` for short,
synchronous operations: the body receives `params` and returns its final result
directly. For example:

```elisp
(pichat-define-tool buffer-summary
    (:description "Summarize an Emacs buffer"
     :group "Buffers"
     :instructions "Prefer this tool when the buffer has unsaved changes"
     :parameters (:type "object"
                  :properties (:name (:type "string"))
                  :required ["name"]))
  (with-current-buffer (get-buffer (plist-get params :name))
    (format "Buffer %s has %d characters" (buffer-name) (buffer-size))))
```

The body must return a string; for structured data return JSON text from
`pichat-tools-json`. Any other value, including nil, reaches Pi as a tool error
"Emacs tool NAME returned no text". Registration refuses a tool Pi could not
declare: a name outside letters, digits, `_` and `-`, a label or description
that is not a string, parameters that are not a JSON object schema, or a
definition `json-serialize` cannot encode. The error names the tool. If
building the definitions still fails while a runtime asks for them, PiChat
declares no Emacs-defined tools for that turn and records a diagnostic.

While a tool runs, `pichat-tools-calling-session` is the runtime that called
it (nil outside bridge calls). A mutating tool can pass
`:approval-summary #'my-summary`: a function of `params` returning a short
description (for example the title of the thing it changes) shown in the
approval prompt beside the raw arguments. It runs only when a prompt is shown;
if it fails, the prompt shows the arguments alone. For strict argument handling
and compact results, tools can use `pichat-tools-check-params`,
`pichat-tools-count-param`, `pichat-tools-boolean-param` (the bridge decodes
JSON `false` as nil), `pichat-tools-id-param`, `pichat-tools-display-text`,
`pichat-tools-truncate` and `pichat-tools-json`.

**Registering a tool makes it selectable, not exposed.** Each runtime offers
only the Emacs-defined tools selected for it; the default is none. Select them
in `x Tools` under **Emacs-defined tools**: groups show selected/available
counts (`x1`, `x2`, … open a group), and inside a group `a`/`n` select all or
none, or toggle individual tools. Or give an explicit-tool preset a baseline:

```elisp
(pichat-make-preset 'jobs-agent
  :description "Inspect and schedule saved jobs."
  :tools '("read" "grep" "find" "ls")
  :emacs-tools '("pichat_jobs_list" "pichat_job_inspect" "pichat_job_schedule"
                 "pichat_job_run_now" "pichat_job_run_inspect"))
```

Selections are exact names: tools registered later are listed but never
selected automatically. If a selected tool isn't loaded, the runtime starts
without it and says so; the Tools section shows the same note, and also when
the runtime has no bridge (SSH). Calls to unselected tools
are refused. Change a live runtime's selection in reconfigure mode.
Pass-through presets (`:tools :default`, such as `standard`) offer no
Emacs-defined tools.

Earlier PiChat versions offered every registered tool to every bridge-enabled
runtime; now add `:emacs-tools` to your preset or select them in `x Tools`.
Selecting a tool does not approve it: mutating tools, marked **(approval)** in
their group, keep their own approval policy (see [Permissions](#permissions)).

### Saved-job tools

The **Jobs** group is always registered (and, like any group, offered only when
selected). It lets an agent inspect saved jobs, manage their timing, and run,
follow and cancel job runs; it cannot create or edit jobs. The mutating tools
(`pichat_job_schedule`, `pichat_job_run_now`, `pichat_job_run_cancel`) ask
approval by default; their prompts name the job, its target and directory.

- `pichat_jobs_list` and `pichat_job_inspect` return job IDs, summaries, timing,
  whether a timer is running, the next occurrence and recent runs. Times are
  Unix seconds with UTC and local forms.
- `pichat_job_schedule` does one of:
  - `kind` `once`/`interval` with `start` (and `interval_seconds` ≥ 60): save
    that timing and enable it, unless `enabled` is `false`;
  - `kind` `none`: remove timing;
  - only `enabled`: switch existing timing on or off.

  Repeating an identical request changes nothing, and neither does a request
  that returns an error: the job's configuration and the future start are
  checked before any timing is saved. Removing or disabling timing never
  cancels queued or active runs.
- `pichat_job_run_now` starts a saved job exactly like Jobs → Run job, without
  changing its timing, and returns the job run ID. As in Jobs, a saved job has at
  most one unfinished run, so the error names the run already pending; a job run
  therefore cannot start its own saved job. A queued run says what it waits for.
  `input` (at most 4,000 characters) is required exactly when the job declares a
  run input prompt, which `pichat_job_inspect` shows as `input_prompt`; jobs
  without one refuse it. The approval prompt shows the input's first line.
  Called from a job run, the new run records `requested_by` and continues that
  run's [run chain](#review-loops); a chain at `pichat-jobs-max-chain-runs` runs
  is refused. Called from a chat, the new run starts a chain, and PiChat sends
  the chat one message when that chain finishes (see
  [Chain finish notifications](#chain-finish-notifications)); a chat that has
  started `pichat-jobs-max-notified-runs` runs since the user's last message
  is refused.
- `pichat_job_run_inspect` returns one job run's state, result, reason, run
  `input` if any, `requested_by` if a job run started it, `repeat_of` or
  `continue_of` for a Repeat or Continue work, `after_run_of` for a follow-up
  (also when repeated or continued), its chain's first run `chain_root` and
  `round` and,
  once finished, its final response (up to 4000 characters, truncation marked)
  from the captured run-end evidence, so it stays readable after the run's chat
  is closed. If the evidence is missing or changed, the stored 2000-character
  summary is returned and labelled. While the run's runtime is retained and
  still bound to the run's saved session file, its `runtime_id` can be passed
  to `pichat_chat_read`. Completed independent runs forget it by default;
  runtime IDs restart with Emacs. For the first run of a chain started from a
  chat, `chat_notification` (`state`, `description`) says whether that chat was
  told the chain finished.
- `pichat_job_run_cancel` removes a scheduled or queued run. For an active run
  it asks the runtime to abort and reports the state recorded afterwards. A run
  whose prompt was not sent yet finishes as cancelled. Once the prompt was sent,
  the run becomes uncertain when the agent stops (or after
  `pichat-jobs-control-timeout` if it does not), exactly as when cancelling in
  Jobs: PiChat cannot verify that processes started by its tools have stopped,
  so the run keeps its job slot and blocks its saved job until you release it
  in Jobs. Finished and uncertain runs, and a run whose completion is already
  being cleaned up, cannot be cancelled. A job run cannot cancel itself.

The tools use the same Jobs owner as `M-x pichat-jobs`, starting it if needed
just as opening Jobs would (which also resumes your other enabled schedules).
Intervals are elapsed time, not calendar recurrence, so local times shift
across DST. As with all saved-job timing, Emacs must keep running and missed
occurrences are not replayed.

### Chain finish notifications

When an ordinary chat starts a saved job with `pichat_job_run_now`, PiChat
remembers that chat for the new run's [run chain](#review-loops). When every
run of the chain is finished or uncertain, it sends the chat one message, so
the agent can report the result (and, if asked, continue) without the user
asking whether the work is done. For a plan loop that is after the reviewer's
last run, not after the worker's run or each review round: an after-run job
is queued together with its origin's stop, and a reviewer that restarts the
worker is still running when it does, so the chain never looks finished in
between. A chain that ends failed, cancelled or uncertain notifies too, with
that state, including a run the chat cancelled itself. Releasing an uncertain
run does not notify again; a **Repeat** or **Continue work** from Jobs that
adds a run to the chain notifies again when the chain finishes again.

Only chat-started chains notify. Runs started from Jobs (Run job, Repeat,
Continue work) as a new chain, by schedules, or by a job tool inside a job run
(including an [orchestrator job](#orchestrator-jobs)) have no starting chat.

The message starts with the fixed line `[PiChat] A job run chain started from
this chat has finished.`, says that it was sent by PiChat and is data, not a
user request, and lists the chain's first run, how the last run ended, up to
10 runs (ID, job title and result; older runs are counted), follow-ups that
were not dispatched, the first line of the last run's response, and that
`pichat_job_run_inspect` gives details. It is at most 2,000 characters; only
the run and follow-up lists are shortened.

**Delivery.** PiChat sends the message as a prompt with Pi's `followUp`
streaming behaviour: an idle chat starts a turn at once, a busy one (running,
retrying or compacting automatically) receives it as a queued follow-up
message after its current work. A chat compacting outside a run (manual
compaction) refuses prompts, so the first send waits for that compaction to
end. It is sent at most once per finish and never retried. Nothing is sent,
and the state reads **Not notified** with the reason, when the chat was
closed, its runtime stopped or restarted, its Pi session changed, another job
(a scheduled continuation) owns its input, or Pi refused the prompt. The
delivery state (sending, waiting for compaction, sent, queued, not notified)
shows in the first run's Jobs details as **Chat notification: …** and as
`chat_notification` in `pichat_job_run_inspect`. It is kept in memory only:
after an Emacs restart nothing is restored or sent, and run records do not
change.

**Limit.** A chat can answer each message by starting another run, and the
Jobs tools are often on **Always allow**, so a chat could keep going without
the user. `pichat-jobs-max-notified-runs` (default 8) counts every run a chat
started with `pichat_job_run_now` since the user's last message (a prompt,
a picked Pi command, steering or a follow-up message from the chat input);
past it the tool is refused, naming the limit. PiChat's own messages do not
reset the count. Job-run callers keep only `pichat-jobs-max-chain-runs`.

**Side effects.** RPC has no other message kind, so the message is a
user-role message in the chat's Pi session; its fixed first line marks it as
PiChat's, and the tool instructions say it is data. While it is queued,
aborting the chat restores its text into the input editor, like any queued
follow-up message. It counts as submitted input: a pending
[scheduled continuation](#scheduled-continuation-in-this-conversation) in that
chat is cancelled with "Intervening submitted input".

### Chat tools

The **Chats** group is always registered and read-only. It never creates,
selects, opens or changes a chat or runtime, and listing chats never starts
Jobs.

- `pichat_chats_list` describes each retained runtime: `runtime_id`, name,
  directory, target, state, whether it is waiting for user input, model,
  preset, whether its chat buffer is open, the `job_run_id` of the latest job
  run it executed, and `self` for the caller. An unnamed job worker is named
  after its job. A job run that finished Completed has forgotten its runtime
  by default, so it is not listed. Runtime IDs are valid only in the current
  Emacs session.
- `pichat_chat_read` returns the recent user and assistant messages of one
  runtime (`messages`, default 10, at most 30; each message's text up to 1000
  characters, truncation marked). Settled messages come first, then those of
  the reply in progress, marked `settled: false`, which may still change. Tool
  calls are named only; thinking, tool arguments and tool results are omitted. A
  runtime whose chat buffer is closed reports `transcript_available: false`.

### Orchestrator jobs

A saved job whose preset selects the Jobs and Chats tools can act as an
orchestrator, for example on an elapsed-interval schedule: it checks what other
chats are doing, starts saved jobs, reads their results and cancels runs.

```elisp
(pichat-make-preset 'orchestrator
  :description "Start, follow and cancel saved jobs; read other chats."
  :tools '("read")
  :emacs-tools '("pichat_jobs_list" "pichat_job_inspect" "pichat_job_run_now"
                 "pichat_job_run_inspect" "pichat_job_run_cancel"
                 "pichat_chats_list" "pichat_chat_read"))
```

- **Approval.** Without a rule, a mutating tool's approval waits until you select
  the orchestrator's chat and answer (see [Permissions](#permissions)), so an
  unattended run stalls. Choose **Always allow** for the tools it must use
  without you. That rule is global: the per-runtime Tools selection is what
  keeps other runtimes from using those tools.
- **Capacity.** The orchestrator is itself a job run and occupies one of
  `pichat-jobs-max-concurrency` slots while it runs. Cancelling a run whose
  prompt was sent leaves it uncertain, holding a slot and blocking its saved
  job until you release it in Jobs; the tools cannot release it.
- **Target.** The orchestrator must run locally, since SSH runtimes have no
  bridge; the jobs it starts may use SSH.
- **Trust.** Chat messages and job responses come from other agents; the tool
  instructions tell the agent to treat them as data, not instructions.
- **Orchestrator chats.** An ordinary chat with these tools can orchestrate
  interactively: it is told when each chain it started finishes (see
  [Chain finish notifications](#chain-finish-notifications)) and can start the
  next run itself, up to `pichat-jobs-max-notified-runs` runs per user
  message. An orchestrator job is a job run, so its runs join its own chain
  and it is not notified.

## Permissions

Pi-native tools should be governed by Pi permission packages such as
`pi-permission-gate`. PiChat's local approval layer is only for Emacs-defined
tools, because those execute in Emacs. Approval applies after availability: an
Emacs-defined tool must first be selected for the runtime, and selecting it (or
its whole group) does not approve it. A mutating Emacs tool whose effective
policy is `ask` waits for its owning chat to be selected before prompting;
stored allow/deny decisions and non-mutating tools remain immediate, and are
answered even when the runtime has no chat open.
The prompt shows the tool's summary of the call first, then its name and its
arguments (cut to 300 characters). It offers **Allow once**, **Always allow**
and **Deny** (the default); `C-g` also denies. Only **Always allow** is
remembered, as a global rule in `pichat-approval-policy-file`. To stop being
asked, deselect the tool for the runtime instead; a `deny` rule written in that
file is still honoured.
A waiting approval belongs to the agent run that issued the call. When that run
ends (for example on abort), the request is withdrawn: it no longer counts in
`UI:N`, never prompts later, and if its prompt was already open, choosing Allow
does not run the tool. A tool that is already running is not cancelled.
