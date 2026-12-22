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

## Configuration

Use `M-x customize-group RET pichat RET` to browse options. See
[Launching runtimes](./docs/launching.md) for startup settings and
[Extending PiChat](./docs/extending.md) for display rules and Evil setup.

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
  display options, external prompts.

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
| `pichat-jobs-open-run`             | open a job run's report by name      |
| `pichat-job-new`                   | write and run or save a job          |
| `pichat-subagent-ask`              | ask about the selection in a job run |
| `pichat-subagent-review`           | ask about your jj or Git changes     |
| `pichat-subagent-compare`          | compare independent answers          |
| `pichat-subagent-try`              | try changes in jj workspaces         |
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
