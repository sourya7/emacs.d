# Sessions

Pi saves each conversation as a saved session file. PiChat offers two
different views: **Session History** shows the entries and branches inside
the current Pi session, and **saved-session browsing** picks among session
files. Terms follow [GLOSSARY.md](../GLOSSARY.md).

## Session History

`C-c C-p` in a chat opens Session History for its current Pi session. It
lists every branch and marks Pi's active path.

| Key         | Does                                                         |
|-------------|--------------------------------------------------------------|
| `RET`       | jump to the entry in the chat, if it is on the active branch |
| `v`         | preview the branch from the root to this entry               |
| `f`         | fork from the selected user prompt in this runtime           |
| `C-u f`     | fork into a new independent runtime                          |
| `C`         | clone the active branch, whatever row is selected            |
| `TAB`       | fold the current branch segment                              |
| `n`/`p`     | next / previous entry                                        |
| `M-n`/`M-p` | next / previous branch segment                               |
| `<`/`>`     | first / last entry                                           |
| `/`         | search; every word must match                                |
| `F`         | cycle the filter                                             |
| `d`         | show the entry's raw details                                 |
| `g`         | refresh                                                      |
| `b`         | browse saved sessions                                        |
| `t`         | return to the chat                                           |
| `q`         | quit the window                                              |

Filters, starting with `no-tools`:

- `default`: messages and tool results;
- `no-tools`: messages only;
- `user-only`: your messages;
- `labeled-only`: entries with Pi labels;
- `all`: every entry, including bookkeeping and context edits.

Session History does not move Pi's active leaf within the file the way Pi's
`/tree` does: forking and cloning create a new Pi session.

### Fork and clone

- **Fork** creates a Pi session from a user prompt and puts that prompt's
  text in the draft for editing. A non-empty draft asks first; declining
  copies the prompt to the kill ring. Images of the old prompt are not
  restored.
- **Clone** copies the active branch into a new Pi session.

`M-x pichat-sessions-return-to-origin` and
`pichat-sessions-forward-to-fork` move back and forward along the fork and
clone chain of this runtime. Starting a new session or switching to an
unrelated one clears the chain.

### Branch preview

`v` opens a read-only preview of one branch, with point on the selected
entry. It uses the transcript keys described in [Chat](./chat.md), plus:

- `f`: fork from the nearest user prompt above;
- `t`: return to Session History;
- `d`: raw entry details;
- `q`: close.

If the runtime loads another Pi session, the preview stays readable, is
marked `STALE` and can no longer fork.

## Browsing saved sessions

| Command                            | Opens the selection                    |
|------------------------------------|----------------------------------------|
| `M-x pichat-sessions-browse-files` | in a new independent runtime           |
| `C-c C-b` in a chat                | in this runtime, replacing its session |
| `b` in the runtime manager         | in a new independent runtime           |
| `s` in the launcher                | staged for the launch; nothing opens   |

A new runtime starts in the session's recorded directory with the default
preset. Switching keeps the runtime's scope and preset. A prefix argument
(`C-u`) forces the basic picker.

### Archive search

With Consult and a `pi-archive` extension loaded in the chat's Pi process,
browsing can search the archive. Turn it on, and Embark actions in its
picker, with:

```elisp
(setq pichat-sessions-use-consult t)
(with-eval-after-load 'pichat-consult
  (with-eval-after-load 'embark
    (pichat-consult-embark-setup)))
```

Then browsing works like this:

1. Pick the current project, all projects, or a directory.
2. Type search terms; all must match. Empty input lists recent sessions.
   - `name:"…"` searches session names;
   - `text:"…"` needs one message to contain the phrase;
   - `role:user` or `role:assistant` limits content matches.
3. `C-o` previews the conversation. `RET` opens or switches.

Each row shows a short ID, title, time, match kind, directory and relations:
`↑` parent, `↓N` children, `↑!` missing and `↑?` ambiguous parent. Set
`pichat-consult-relation-indicator-style` to `ascii` for `P`, `C2` and so on.

- `C-c C-r` in the picker (or `r` in Embark) lists the selected session's
  parent and children; Consult narrowing `p` and `c` filter them. `C-g` goes
  back one level.
- In the switch picker, Embark `j` switches and opens Session History at the
  match.
- Sessions of job runs are hidden by default
  (`pichat-sessions-hide-job-sessions`). Narrow with `j` for job-run sessions,
  `c` for chats, or widen to see both.
- `C-c C-r` in a chat browses the current session's parent and children.

Without a live Pi process, set `pichat-archive-standalone-source` to the
trusted `pi-archive` extension directory for read-only search. While
`pichat-sessions-use-consult` is `nil`, and without Consult, Node.js or a
compatible archive, PiChat uses the basic picker. Browsing related sessions
(`C-c C-r` in a chat) uses Consult whatever the option says.

Archive queries time out after `pichat-archive-query-timeout` seconds (15)
and return at most `pichat-consult-session-search-limit` sessions, hidden
job-run sessions included.

### Basic picker

The basic picker lists files under `pichat-sessions-default-root`, or the
SSH host's session directory for SSH runtimes. Completion matches title, ID,
directory, time and file name. `pichat-sessions-completion-title-width` sets
the title column in both pickers.

## Path mappings

When Emacs and Pi see files at different paths, for example a container or
a mirrored directory, set the session root as Emacs sees it and map both the
sessions and the projects:

```elisp
(setq pichat-sessions-default-root "/home/me/pi-mirror/sessions/")

(setq pichat-path-mappings
      '(("/home/me/pi-mirror/sessions" . "/home/pi/.pi/agent/sessions")
        ("/home/me/src/project" . "/workspace")))
```

Mappings are `(EMACS-PATH . RUNTIME-PATH)`; the longest matching prefix wins.
With mappings set, a session file outside every mapping is refused rather
than sent to Pi with a path it cannot read. PiChat does not mirror or
synchronize files; keep a one-way, read-only mirror with an external tool.
`M-x pichat-path-validate-mappings` shows a chat's mappings.

## Bookmarks

Standard bookmarks work for persistent runtimes whose session file exists:

- `C-x r m` in a chat bookmarks the Pi session; jumping opens its chat.
- `C-x r m` on a Session History row bookmarks that entry; jumping opens
  Session History there, without activating its branch.

`C-x r b` reuses a live runtime that hosts the session, or opens it in a new
runtime with the default preset. Bookmarks record the file, session ID,
directory, target and entry, so they break when the file moves. Without
package autoloads, add
`(autoload 'pichat-bookmark-jump "pichat-bookmark")`.
