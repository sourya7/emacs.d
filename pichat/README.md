# PiChat

PiChat is an Emacs frontend for the Pi coding agent. It runs Pi in RPC mode
and gives each Pi process a chat buffer, with a runtime manager, saved-session
browsing, reusable jobs and Emacs-defined tools around it. It is for people
who want to drive Pi from Emacs, including over SSH and from a terminal Emacs
on a narrow screen.

Terms such as runtime, Pi session, saved session file and Session History
have exact meanings; see [GLOSSARY.md](./GLOSSARY.md).

## Requirements

- `pi` on `PATH`, or on the SSH target you use. Tested releases are listed in
  [PI_COMPATIBILITY.md](./PI_COMPATIBILITY.md).
- Transient.
- Optional: `markdown-mode` (Markdown faces and rendered responses), Consult
  and a `pi-archive` Pi extension (saved-session search), Embark and Avy
  (actions on code blocks and links), Evil, and Docker (Mermaid rendering).
  Loading PiChat turns none of them on; each guide says how.

## Getting started

1. Make the package and its autoloads available, for example with
   `use-package` and your package manager.
2. Open a project file and run `M-x pichat`. PiChat starts Pi for the project
   and shows its chat buffer.
3. Type a message and press `RET` to send it. `S-RET` inserts a newline.
4. Press `C-c C-a` for a menu of chat actions, and `C-h m` for every key.

`M-x pichat` reuses the same runtime next time. To start another one, choose
a preset, model or tools, or run Pi on an SSH host, use `M-x pichat-launch`.

To check that Pi starts at all, run `M-x pichat-smoke-test`.

Some results take a moment: Session History, a saved session, a launched
runtime, the model list or the saved-session picker. They open where you
asked for them. If you have moved to another buffer or are in the minibuffer
by then, PiChat leaves your windows alone: the echo area names the buffer that
holds the result, and a picker waits until you return to the buffer you
started from.

## Configuration

Common options, all in the `pichat` Customize group:

- `pichat-default-preset`: tools and prompts for new runtimes; see
  [presets](./docs/presets.md).
- `pichat-append-system-prompt`: instructions added to every runtime's system
  prompt.
- `pichat-pi-extra-env`: environment variables for every Pi process PiChat
  starts, without changing Emacs's own environment:

  ```elisp
  (setq pichat-pi-extra-env '(("PI_OFFLINE" . "1") ("PI_TELEMETRY" . "0")))
  ```

- `pichat-pi-extra-args`: extra arguments for every Pi process.
- `pichat-targets` and `pichat-project-target-alist`: run Pi over SSH; see
  [remote runtimes](./docs/remote.md).
- `pichat-transient-single-column-width`: PiChat menus stack their columns in
  frames narrower than this. Set it to 0 to use Transient's own column
  setting at every width. When menu navigation is enabled, `<down>` and
  `<up>` stop at the menu boundaries instead of wrapping.

### Evil

PiChat does not depend on Evil. To start chats in Insert state and leave
read-only views in Emacs state:

```elisp
(with-eval-after-load 'evil
  (evil-set-initial-state 'pichat-chat-mode 'insert)
  (evil-set-initial-state 'pichat-chat-compose-mode 'insert)
  (evil-set-initial-state 'pichat-view-mode 'emacs))
```

`pichat-view-mode` is the parent of all PiChat read-only views. For Normal
state bindings in those views instead, load the optional layer:

```elisp
(with-eval-after-load 'pichat
  (require 'pichat-evil)
  (pichat-evil-setup))
```

The layer keeps Vim motion and search keys. Where a native key would shadow
one, it moves under `g` or `z`: `g y` copies, `g r` refreshes, `g a` opens
Actions, `z v` toggles a preview and `z a` folds. In chats, `[[`/`]]`,
`[a`/`]a` and `[t`/`]t` move between user messages, activity groups and tool
blocks. Each guide notes keys that differ under Evil.

This repository also binds `SPC m` menus in `user/pichat.el`; they are
personal configuration, not part of the package.

## Guides

- [Chat](./docs/chat.md): sending, queues, images, the transcript,
  rendered responses.
- [Code blocks and links](./docs/artifacts.md): copying, editing and
  running code from answers.
- [Launching runtimes](./docs/launching.md): the launcher, models,
  reconfiguring, the runtime manager.
- [Presets and tools](./docs/presets.md): presets, the Tools list,
  extensions, MCP tools.
- [Sessions](./docs/sessions.md): Session History, saved-session browsing,
  fork, bookmarks.
- [Remote runtimes](./docs/remote.md): SSH targets, path mappings, Docker.
- [Jobs](./docs/jobs.md): reusable instructions run in the background.
- [Job automation](./docs/job-automation.md): after-run jobs, review loops,
  schedules.
- [Emacs-defined tools](./docs/emacs-tools.md): tools written in Lisp,
  approvals, the Jobs and Chats tools.
- [Diagnostics](./docs/diagnostics.md): the troubleshooting report and
  setup helpers.
- [Extending PiChat](./docs/extending.md): header segments, draft access,
  display options.

For contributors: [ARCHITECTURE.md](./ARCHITECTURE.md) describes the code
layout, [TESTING_GUIDELINES.md](./TESTING_GUIDELINES.md) how to write tests
and [TESTING.md](./TESTING.md) how to run them.

## Main commands

| Command                            | Does                                 |
|------------------------------------|--------------------------------------|
| `pichat`                           | open the project's chat, starting Pi |
| `pichat-global`                    | the same outside any project         |
| `pichat-launch` (`C-u M-x pichat`) | choose preset, model, tools, target  |
| `pichat-session-manager`           | list and manage all runtimes         |
| `pichat-sessions-browse-files`     | open a saved session                 |
| `pichat-jobs`                      | list jobs and job runs               |
| `pichat-job-new`                   | write and run or save a job          |
| `pichat-add-reference`             | reference code at point in a draft   |
| `pichat-show-diagnostics`          | open the troubleshooting report      |
| `pichat-stop-session`              | stop the chat's Pi process           |

## Safety

PiChat is a frontend, not a sandbox.

- Pi's own tools are governed by Pi and its permission extensions. PiChat
  only asks approval for Emacs-defined tools.
- Running a code block from an answer executes it with your permissions,
  outside any Pi permission check.
- Extensions, presets' prompt files and job files run or are read with your
  permissions. Add only what you trust.
- Transcripts, job records and the diagnostics report can contain prompts,
  paths and credentials. Review them before sharing.
