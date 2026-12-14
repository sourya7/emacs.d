# Presets and tools

A preset is a named choice of tools, prompts and optionally a model, applied
when a runtime starts. The launcher's `x Tools` and `l Extensions` adjust it
for one runtime. Terms follow [GLOSSARY.md](../GLOSSARY.md).

## Built-in presets

| Preset     | Tools                                                    |
|------------|----------------------------------------------------------|
| `manual`   | `read`, `grep`, `find`, `ls`, `edit`, `write`; no `bash` |
| `coding`   | the above plus `bash`                                    |
| `review`   | read-only built-in tools                                 |
| `standard` | whatever Pi selects by default                           |

`pichat-default-preset` sets the preset for new runtimes. In the launcher,
choosing a preset with `p` starts an independent runtime; the `default`
choice reuses the preferred runtime whatever preset it has.

A preset belongs to the runtime, not to its Pi session. Changing a definition
affects runtimes started afterwards; to apply it to a running one, reconfigure
it (see [Launching runtimes](./launching.md)).

## Defining a preset

Define presets in your init file:

```elisp
(pichat-make-preset 'manual
  :description "Inspect and edit files without built-in bash."
  :tools '("read" "grep" "find" "ls" "edit" "write"))
(setq pichat-default-preset 'manual)
```

Keys, each at most once:

- `:description`: shown with the preset.
- `:tools`: which tools the runtime gets.
  - omitted or `:default`: Pi's own selection (a pass-through preset);
  - `nil`: no built-in tools;
  - a list of built-in names (`read`, `grep`, `find`, `ls`, `edit`, `write`,
    `bash`) and extension tool groups: `(SOURCE "tool" ...)` for exact tools
    of one extension, or `(SOURCE . :all)` for every tool it registers (see
    [Extension tools](#extension-tools)).
- `:extensions`: extensions every runtime of the preset loads with `-e`: a
  path (absolute, `~/…` or `./…`), an `npm:` spec or a git source. Works
  with any `:tools`.
- `:emacs-tools`: Emacs-defined tool names (see
  [Emacs-defined tools](./emacs-tools.md)). Needs an explicit `:tools` list.
- `:mcp`: `(SERVER . TOOL)` pairs. Needs an explicit `:tools` list.
- `:model`: `provider/model`, or `default` for Pi's own choice.
- `:system-prompt`: replaces Pi's base system prompt.
- `:append-system-prompt`: adds to it.

An invalid definition is refused with a message, both when made and when
used. A bare word in `:extensions`, such as `project_search`, is refused as a
tool name; write a local directory as `./name`.

### Prompts

A prompt is a string, `(:file ABSOLUTE-PATH)`, or a list of those. Files are
read by Emacs when a runtime starts and sent as text, also to SSH runtimes.

`pichat-append-system-prompt` adds shared instructions to every preset:

```elisp
(setq pichat-append-system-prompt
      "Prefer bare URLs over descriptive Markdown links.
Prefer bullets unless a table materially helps comparison.
Keep tables narrow and pad columns for monospace readability.")
```

The preset's additions come first, then these. Running runtimes keep the text
they started with.

## Choosing tools

`x Tools` in the launcher opens a list of every tool the runtime could have,
in sections for **Built-in tools**, **Extension tools** (grouped per
extension), **MCP servers** (grouped per server) and **Emacs-defined tools**
(grouped as defined). The preset's choices start marked. Section headings
show discovery progress and errors, and group headings show how many of their
tools are marked.

| Key             | Does                                           |
|-----------------|------------------------------------------------|
| `m` / `u`       | mark / unmark the tool, option or group        |
| `t`             | toggle the mark at point                       |
| `M` / `U`       | mark all eligible tools / unmark all           |
| `R`             | reset to the preset                            |
| `r`             | discover tools again                           |
| `RET`           | apply to the launch, restart or job draft      |
| `q` / `C-c C-k` | discard and return without applying            |

Killing the list buffer also discards.

- Marking a heading marks the eligible tools under it; unmarking it unmarks
  them all. `M` leaves Emacs-defined tools alone.
- Lines are cut at the window edge; `C-h .` shows a row's whole description.
- Pass-through presets such as `standard` cannot use the list.
- Selections are exact tool names. Tools registered later are not added,
  except for an extension with **Include future tools** marked.
- The list configures a new runtime, a restart or a job; it never changes a
  running process. Discovery stops when the list is applied, discarded or
  killed.

**Discovery runs extension code.** To list tools, PiChat starts a temporary
Pi process with the same target, directory, prompts and extensions, without
saving a session. Extensions run their startup code there. Discovery times
out after `pichat-tool-discovery-timeout` seconds.

### MCP tools

Each MCP tool shows its exposure. Tools with `direct`, `codemode` or
`deferred` exposure can be selected; hidden, disabled or disconnected ones
cannot. Indirect tools need `codemode` or `tool_search` to reach them; PiChat
adds one for the launch if you did not select it. An explicit-tool preset
with no MCP tool selected starts Pi with `--no-mcp`.

An explicit-tool preset can select MCP tools and pin a model:

```elisp
(pichat-make-preset 'web-search
  :description "Read files and search the web through Ketch."
  :tools '("read" "grep" "find" "ls")
  :mcp '(("ketch" . "search") ("ketch" . "fetch"))
  :model "anthropic/claude-sonnet-4-5")
```

Before a new runtime starts, its MCP choices are checked against the target;
an unavailable one cancels the launch. PiChat also waits for the selected
MCP tools to register in the runtime before sending the first prompt.
If registration times out, check `pi mcp list` in the runtime directory
on the target, project trust and whether the server starts there.

A preset's model is used when you
choose the preset with `p`; `m` overrides it for one launch.

### Extension tools

Extension tools are grouped by the extension that registered them:

- packages from Pi settings, by their source, such as
  `npm:@pi-vault/pi-guardrails@1.2.3`;
- extensions added with `l`, by the spec you typed;
- other path-loaded extensions, by directory or file;
- **Pi built-in** for tools shipped with Pi, such as `codemode`;
- **Unattributed** for tools PiChat cannot attribute.

A preset names tools by that SOURCE. For example, after configuring a trusted
package that registers `project_search`:

```elisp
(pichat-make-preset 'project-review
  :description "Read files and use the configured project search tool."
  :tools '("read" "grep" "find" "ls"
           ("git:github.com/owner/project-search" "project_search")))
```

A preset that also loads extensions, such as a secrets guard that only has
hooks:

```elisp
(pichat-make-preset 'manual-guarded
  :description "Manual tools with the secrets guard loaded."
  :tools '("read" "grep" "find" "ls" "edit" "write"
           ("npm:@pi-vault/pi-guardrails@1.2.3"
            "guardrails_status" "guardrails_policy"))
  :extensions '("~/pi-ext/protect-secrets.ts"
                "npm:@pi-vault/pi-guardrails@1.2.3"))
```

`(SOURCE . :all)` selects every tool the extension registers, including ones
a later version adds:

```elisp
(pichat-make-preset 'manual-guarded-all
  :tools '("read" "grep" "find" "ls" "edit" "write"
           ("npm:@pi-vault/pi-guardrails@1.2.3" . :all))
  :extensions '("npm:@pi-vault/pi-guardrails@1.2.3"))
```

Pi needs exact names, so launching such a preset from the launcher runs
discovery first; a failed discovery cancels the launch. Other starts, such as
jobs, refuse it unless the tools were chosen in `x Tools`. In the Tools list,
mark **Include future tools** under the extension.

Marked tools are enabled and verified when the runtime starts; a missing one
fails the start. PiChat does not re-enable tools that an extension later
disables.

## Added extensions

`l Extensions` loads extra extensions for one runtime, on top of those Pi
loads by itself. The list groups rows as Added, Recent and Discovered. It
opens without running discovery. `r` starts discovery and leaves you in the
list; the header shows its progress or error.

| Key             | Does                                           |
|-----------------|------------------------------------------------|
| `+`             | Add a path, `npm:NAME[@VERSION]` or git source |
| `a` / `-`       | Add a recent spec / remove an added spec       |
| `m` / `u`       | Mark / unmark the added spec at point          |
| `t`             | Toggle the mark at point                       |
| `RET`           | Apply and return to launch or reconfiguration  |
| `q` / `C-c C-k` | Discard and return without applying            |

Killing the list buffer also cancels.

- Only checked extensions load, and they make the launch independent.
- **Recent** keeps the last three specs in `pichat-recent-extensions`.
- **Discovered** lists what Pi loads by itself. Extensions with only hooks do
  not appear there or in `x Tools`, though they do load.
- Their tools still need marking in `x Tools` for explicit-tool presets.
- On SSH targets, specs are passed to the remote Pi unchanged: paths are on
  the remote host, and packages install there.

The launch is refused when an added extension duplicates one Pi already
loads, or when Pi reports that it failed to install or load. Two exceptions
pass silently, because Pi does not report them: with `--offline` or
`PI_OFFLINE=1`, an `npm:` or git spec that was never downloaded is skipped.

**Extensions run with your permissions,** already during discovery. Pi
installs `npm:` and git specs on first use and updates unpinned ones on every
start, discovery included. Pin an exact npm version or git commit so the tools
you checked stay the same.

Pi loads extensions only when it starts, so an edited extension takes effect
after a new launch or a reconfiguration.

## Saving presets

To keep a configuration, set it up in the launcher and press `c`
(**Save preset as…**), then enter a name. Replacing an existing name asks
first. Nothing is launched.

- The saved preset has the effective tools, the source preset's prompts, the
  model, and the source preset's extensions plus the checked added ones.
- Target, scope, persistence and the conversation are not saved.
- Saved presets are kept in `pichat-saved-presets` in your `custom-file`, and
  take precedence over a Lisp definition with the same name. Saving refuses
  when `custom-file` has unsaved edits, changed on disk or cannot be parsed.
- Rename or delete them with `M-x customize-option RET pichat-saved-presets`.

## What presets do not limit

An allowlist limits which tools Pi offers, but the selected tools may still
run code or change files, and extensions may add other ways to do so. Code
blocks you run from answers bypass Pi's tools entirely (see
[Code blocks and links](./artifacts.md)). Presets are a workflow, not a
sandbox.
