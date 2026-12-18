# Emacs UI guidelines

How packages in this repository talk to the user: which Emacs surface to use,
how buffers and windows behave, and how keys, feedback and faces work. The
aim is that a new view feels like Emacs, so the user's configuration, theme
and other packages (Vertico, Consult, Embark, Evil, `display-buffer-alist`)
apply to it without extra code. Menus have their own guideline in
`TRANSIENT_GUIDELINES.md`; extension points are in
`COMPOSABILITY_GUIDELINES.md`.

Main references, in the Elisp manual: "Tips and Conventions", "Major Mode
Conventions", "Key Binding Conventions" and "The Zen of Buffer Display".

## Principles

1. **Built-in surfaces first.** Minibuffer completion, special-mode buffers,
   `tabulated-list-mode`, the echo area, header lines and buttons cover
   nearly every need. A custom widget layer is a cost every later change
   pays.
2. **The user owns windows, keys and focus.** Code asks to show a buffer; the
   user's rules decide where. Code never takes focus or opens a prompt
   because something finished in the background.
3. **Terminal first.** This Emacs is a terminal build, sometimes on a narrow
   phone terminal. Nothing may depend on images, mouse, tooltips, child
   frames, variable-pitch fonts or more than 80 columns. Graphics are an
   enhancement.
4. **Never block the command loop.** Process and network work is
   asynchronous; the UI shows that it is running and stays usable.

## Choosing a surface

| Need                                | Surface                                                   |
|-------------------------------------|-----------------------------------------------------------|
| Pick one of many                    | `completing-read` with a category and annotations         |
| Pick several                        | `completing-read-multiple`, or a list buffer with marks   |
| Short text                          | `read-string` with a history variable                     |
| Yes or no                           | `y-or-n-p`; `yes-or-no-p` only for irreversible loss      |
| Two to four one-off choices         | `read-multiple-choice`                                    |
| Short result or confirmation        | `message` in the echo area                                |
| Browse records, sort, act on rows   | `tabulated-list-mode` (whole buffer) or `vtable` (inline) |
| Read a report or details            | read-only `special-mode` buffer, folds, buttons           |
| Write text or a multi-field draft   | a compose buffer, `C-c C-c` to finish, `C-c C-k` to abort |
| Options for one command             | a Transient menu                                          |
| Context for the current view        | the header line                                           |
| A state that persists while working | a short mode-line lighter or chat-local line              |

`vui` (declarative components) is installed and used by `json-explore`. Use it
only for views whose interactive state really needs it, such as dashboards
with many live parts. It is a dependency and a second programming model;
packages that do not depend on it today do not start for one view.

## Minibuffer

- Every `completing-read` over the package's objects passes completion
  metadata with a `category` (`pichat-session`, `pichat-job-run`), so
  Marginalia, Embark and Consult can recognize the candidates. Add an
  `annotation-function` or `affixation-function` for the details a user
  needs to choose, and `group-function` when candidates fall into groups.
- Do not build a custom completion UI, and do not require Consult or Vertico.
  Plain `completing-read` works with all of them. A Consult source is an
  optional extra in an integration file.
- Give every prompt a history variable, so `M-p` works and `savehist` can
  keep it.
- Defaults go in the DEFAULT argument and the prompt shows them the Emacs
  way: "Model (default opus): ", via `format-prompt`.
- Prompts happen in `interactive` forms, not deep in the function, so the
  function can be called from Lisp with arguments.

## Buffers

- **Read-only views** derive from `special-mode` (or a package parent mode
  derived from it). `g` re-reads through `revert-buffer-function`, `q` runs
  `quit-window`. Do not bind `g` to a command that bypasses
  `revert-buffer`, or `auto-revert` and `revert-buffer` stop working.
- **Lists** use `tabulated-list-mode`: sortable columns, `tabulated-list-id`
  per row, refresh that keeps point on the same row. Marks use the built-in
  tag column (`tabulated-list-put-tag`) with `m`, `u`, `U`, `x`, as Dired
  and Ibuffer do.
- **Reports** are plain text with a heading per part. Collapsible parts use
  `outline-minor-mode` or one package-wide fold helper; buttons
  (`insert-text-button`) for links, reachable with `TAB` and `S-TAB`.
- **Titles** of read-only views go in the header line, in bold. The body
  starts with content and does not repeat the title. A title wider than the
  window is cut off. Put the full text in `help-echo` and keep it reachable
  elsewhere, such as the list the view was opened from.
- **Compose buffers** derive from `text-mode` or the content's mode
  (`markdown-mode`), finish with `C-c C-c`, abort with `C-c C-k`, and show
  that in the header line, as `log-edit` and `with-editor` do.
- **Standard modes for standard content**: diffs in `diff-mode`, file
  locations in `compilation-mode` or `grep-mode` so `next-error` works,
  Markdown in `markdown-mode`. The user's tools then work in the result.
- **Names** follow one pattern per package, `*Pkg Thing: detail*`, so one
  `display-buffer-alist` rule can match them. Internal buffers start with a
  space.
- **Mode docstrings** end with `\\{pkg-thing-mode-map}`, so `C-h m` lists the
  keys.

## Windows and display

- Show buffers with `display-buffer` or `pop-to-buffer`, passing an action
  with a category: `(display-buffer buf '(nil (category . pichat-report)))`.
  The user matches `(category . pichat-report)` in `display-buffer-alist`
  instead of buffer names. Document the categories in the package's user docs.
- Do not call `switch-to-buffer`, `delete-other-windows` or
  `display-buffer-in-side-window` directly, and do not save and restore
  window configurations. A side window or a fixed layout is a default the
  user can override, written as a `display-buffer` action.
- Leave with `quit-window`, which uses the window's `quit-restore`
  parameter to undo exactly what `display-buffer` did. A package-specific
  return mechanism needs a written reason why `quit-window` fails.
- Background events (a run finished, a process died) update buffers in
  place and may add a line or a message. They never display a buffer, select
  a window or start a minibuffer prompt. A question that arrives in the
  background waits until the user visits the buffer it belongs to.

## Keys

- Major modes for editing use `C-c C-LETTER` and `C-c` punctuation.
  `C-c LETTER` is reserved for users everywhere; packages do not bind it, nor
  global keys. Global entry points are bound in `user/`.
- Read-only modes use single letters with their usual meaning:

  | Key         | Meaning                      |
  |-------------|------------------------------|
  | `RET`       | open or visit the thing      |
  | `TAB`       | fold or unfold               |
  | `n` / `p`   | next / previous item         |
  | `g`         | refresh (`revert-buffer`)    |
  | `q`         | quit the window              |
  | `w`         | copy the thing's text or ID  |
  | `k` / `d`   | cancel / delete (asks first) |
  | `m` `u` `x` | mark, unmark, act on marks   |
  | `?`         | the mode's menu or help      |

- Prefer `[remap COMMAND]` over a new key when the package's version replaces
  a standard command (`[remap kill-ring-save]`, `[remap revert-buffer]`).
- Evil bindings live in a separate optional file in the evil-collection
  style, never in the main mode definition.

## Feedback and errors

- `user-error` for something the user can fix, `error` for a bug. The text
  says what is wrong and what to do: "Run finished, nothing to cancel". It
  starts with a capital and has no final period.
- Prefer one direct sentence. Do not join clauses with semicolons. Say what
  happened once and keep only what the reader needs to know or do next;
  drop a follow-up that explains where a record lives or what happens by
  itself unless the user must act. When both facts are needed, use two short
  sentences: "Job changed. Reopen Actions", not "Job changed; reopen
  Actions". Write "Stop requested", not "Stop requested; Jobs shows how it
  ends". Semicolons are still fine in code, data, examples and key notation.
- `message` for short results. Pass arbitrary text as `(message "%s" text)`.
  Do not echo progress of background work on every step; show it in the
  buffer it belongs to.
- Synchronous loops longer than a moment use `make-progress-reporter`.
- Running asynchronous work is visible where the user looks: a status in the
  view's header line, a row state in a list, a lighter.

## Faces and text

- Faces are `defface` with `:inherit` from standard faces (`shadow`,
  `success`, `warning`, `error`, `link`, `font-lock-*-face`), so themes
  style them. No hard-coded colors.
- Never rely on color alone: a state also has a word or glyph ("✓ done",
  "failed").
- Information in `help-echo` is also reachable without a mouse: in the echo
  area via a command, or in the text.
- Glyphs are limited to ones common terminal fonts render (`✓ · … › ▶`).
  Nerd Font icons are optional and decorate text that stands without them.

## Options and state

- `defcustom` for what a user would plausibly change, with an exact `:type`
  and the package's `:group`. Test knobs and internal limits are `defvar` or
  constants.
- One option per behavior; prefer a hook or a function-valued option over a
  growing set of booleans.
- Histories go to `savehist`; resumable views provide a bookmark record
  (`bookmark-make-record-function`). Do not write private state files for
  either.

## Review checklist

1. Is this the simplest built-in surface for the need?
2. Does it work in an 80-column terminal without a mouse?
3. Is every buffer shown with `display-buffer` plus a category, and left with
   `quit-window`?
4. Can a background event steal focus or open a prompt?
5. Do completions declare a category, and prompts a history?
6. Do keys follow the table, with no `C-c LETTER` and no global bindings?
7. Do faces inherit from standard faces, with state also shown in text?
