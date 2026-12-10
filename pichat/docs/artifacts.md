# Code blocks and links

Settled assistant prose contains artifacts: code blocks, links, tables and
LaTeX. PiChat offers Embark actions on them, including running code. Terms
follow [GLOSSARY.md](../GLOSSARY.md).

This needs Embark, and Avy for hint selection; the package requires
neither. Turn the actions on with:

```elisp
(with-eval-after-load 'embark
  (with-eval-after-load 'pichat-chat
    (require 'pichat-artifacts-embark)
    (pichat-artifacts-embark-setup)))
```

## Selecting an artifact

- Put point on an artifact and invoke Embark.
- Or run `M-x pichat-chat-select-visible-artifact` to put Avy hints on the
  visible artifacts and open the chosen one's Embark menu.

Only settled prose counts: not your prompt, tool output or a streaming reply.
An active region takes precedence.

## Actions

| Artifact            | Key | Does                               |
|---------------------|-----|------------------------------------|
| code block          | `c` | copy the body (default)            |
|                     | `f` | copy with the fence lines          |
|                     | `e` | edit a copy in the language's mode |
|                     | `r` | run it (see below)                 |
| `[label](url)` link | `o` | open with the configured browser   |
|                     | `x` | open in an external browser        |
|                     | `c` | copy the destination               |
|                     | `?` | describe the destination           |
| pipe table          | `c` | copy the source                    |
|                     | `p` | preview it aligned, read-only      |
| LaTeX               | `c` | copy the LaTeX                     |
|                     | `p` | preview the source, read-only      |

- LaTeX means single-line `$…$`, `$$…$$`, `\(…\)` or `\[…\]`.
- Code blocks need a closing fence of at least three backticks or tildes.
- Links open only for schemes in `pichat-response-view-safe-link-schemes`.
- Ambiguous tables, nested links and currency amounts are not recognized.
- `q` closes a preview. Previews never change the chat.

## Running code

**Running is not sandboxed.** Code runs with your permissions and can read
files and credentials, use the network and change your system. Pi's tool
permissions do not apply. Run only code you trust.

`r` runs a code block by its language:

| Language                   | Runs with  | Runs on                          |
|----------------------------|------------|----------------------------------|
| `python`, `python3`, `py`  | `python3`  | the runtime's host               |
| `javascript`, `js`, `node` | `node`     | the runtime's host               |
| `sh`, `shell`, `bash`      | `sh`       | the runtime's host               |
| `mermaid`, `mmd`           | Docker     | this machine                     |
| `elisp`, `emacs-lisp`      | this Emacs | this Emacs (local runtimes only) |

- An unknown or missing language asks for a runner. `bash` blocks run with
  `sh`, so ask the agent for `sh`-compatible code.
- "The runtime's host" is where Pi runs: this machine for a local runtime,
  the SSH host and runtime working directory for an SSH runtime, even when
  the project is also mounted locally. If that host is unreachable, the run
  fails; it never falls back to this machine.
- A block stays runnable after its chat loads another session or closes.

### The result view

The result opens in a window and shows the host, directory, code, output and
exit status.

| Key | Does                                                      |
|-----|-----------------------------------------------------------|
| `s` | put a report into the chat's draft and return to the chat |
| `w` | copy the report (Evil `g y`)                              |
| `q` | close; stops a running process                            |

- Nothing is sent automatically: review the draft and send it yourself.
- `s` needs the original chat on the same Pi session; otherwise copy with `w`.
- Processes time out after `pichat-artifact-runner-timeout` seconds
  (default 120).

### Long output

- The view shows up to `pichat-artifact-runner-output-limit` characters
  (default 65,536); the report includes up to
  `pichat-artifact-result-share-limit` (default 4,000) per section.
- Output over either limit is also saved to a private file, whose path is in
  the report so Pi can read it: in Emacs's temporary directory, or `/tmp` on
  the SSH host. Set `pichat-artifact-runner-output-directory` for a directory
  Pi can reach in a container.
- Saved output is capped at `pichat-artifact-runner-output-max-bytes`
  (32 MiB); the report says when it is incomplete.
- PiChat does not delete these files. Remove sensitive output yourself.

### Mermaid

Mermaid renders with Docker on this machine, also for SSH runtimes. The image is
`pichat-artifact-mermaid-image`. If it is missing, the result view says so and
waits: press `P` there, or the Download image button, to confirm and pull it;
quit the view to discard the run. The daemon must be local; remote Docker
contexts are refused. The container has no network, sees only a temporary
directory, and has CPU, memory and size limits.

The resulting PNG stays in Emacs's temporary directory and is shown in the
view where images are supported. For SSH runtimes the report does not offer
the local PNG path to Pi.

After a successful render the view also shows the diagram as text, so a
terminal Emacs gets a readable result too. A flowchart lists its links
between node labels, such as `Start -> Ship [Yes]`. A sequence diagram
lists its messages, notes and blocks. Statements the outline cannot read
are shown as they are. Other diagram types have no outline; the submitted
source at the top of the view is their text form.

### Emacs Lisp

Emacs Lisp runs in this Emacs with lexical binding, in a temporary buffer in
the chat's directory. The view shows `print` and `princ` output and the last
value or error, bounded by `pichat-artifact-elisp-output-limit`.

It runs synchronously with **no timeout**: an endless loop blocks Emacs, and
side effects are not undone on error. It is refused for SSH runtimes.
