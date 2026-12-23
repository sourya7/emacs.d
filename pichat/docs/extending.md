# Extending PiChat

Public functions and options for your own configuration and other packages.
Names with a double dash are private and may change. Defining tools for the
agent is covered in [Emacs-defined tools](./emacs-tools.md); terms follow
[GLOSSARY.md](../GLOSSARY.md).

## Header segments

`pichat-chat-header-functions` is a list of functions, global or
buffer-local, that add segments to the chat header. Each takes
`(SESSION WINDOW)` and returns nil or a plist:

- `:id`: a unique symbol;
- `:text`: the segment, one line of at most 256 characters;
- `:compact`: a shorter form for narrow windows;
- `:side`: `left` (default) or `right`;
- `:priority`: higher numbers are kept first (default 0).

Segments never displace context use. A function that fails or returns an
invalid plist only loses its own segment.

```elisp
(defvar my-pichat-plan-left nil) ; nil = unavailable; e.g. set to 62
(defun my-pichat-plan-header (_session _window)
  (when (numberp my-pichat-plan-left)
    (list :id 'plan-left
          :text (format "Plan left %d%%" my-pichat-plan-left)
          :compact (format "Plan %d%%" my-pichat-plan-left)
          :priority 10)))
(add-hook 'pichat-chat-header-functions #'my-pichat-plan-header)
;; After updating the cache asynchronously:
;; (pichat-chat-refresh-header session)
```

The functions run during redisplay: read cached data only, with no network,
RPC, file access or buffer edits. Fetch data elsewhere and call
`pichat-chat-refresh-header` afterwards. Key a cache by what it describes:
account-wide data can be shared, runtime data by SESSION, and data about one
Pi session must be dropped when the runtime loads another (see the draft
target functions below for a guard).

## Draft access

To put text into a chat's draft from elsewhere, capture the target first:

- `pichat-chat-draft-capture`: capture the current chat's draft target.
- `pichat-chat-draft-current-p`: non-nil while the target still belongs to
  the same chat, runtime and Pi session.
- `pichat-chat-draft-text`, `pichat-chat-draft-append`,
  `pichat-chat-draft-replace`: read or change the draft.

These edit the draft only; they never send. They work on a stopped runtime
and leave images and recoverable submissions alone. A target captured before
the runtime loads another Pi session is refused afterwards, even if it loads
the first one again.

## Display

Match a window display category in `display-buffer-alist` to place PiChat
buffers without depending on their names. Your rules take precedence over
PiChat's display defaults. For example, to show reports in the selected window:

```elisp
(add-to-list 'display-buffer-alist
             '((category . pichat-report) (display-buffer-same-window)))
```

- `pichat-chat`: chat buffers.
- `pichat-report`: diagnostics, path mapping reports, and job definition and
  job run details in Jobs and Runs.
- `pichat-preview`: runtime manager and branch previews, rendered response
  views, run transcript previews and artifact previews.
- `pichat-details`: Session History, entry and tool details, reviews of
  extension requests, job response source, job composer details, the job
  import inspector, the diff a question shared
  (`pichat-subagent-view-diff`), and a try's changes and what taking them
  would bring (`pichat-subagent-workspace-diff`,
  `pichat-subagent-take-changes`).
- `pichat-workspace`: the Dired buffer of a question's or try's jj
  workspace (`pichat-subagent-visit-workspace`).
- `pichat-compose`: compose editors, job composer buffers, job instruction
  editors and artifact editing buffers.
- `pichat-result`: artifact result views and Markdown transcript exports.
- `pichat-manager`: the runtime manager.
- `pichat-jobs`: Jobs and Runs, and the job file list.
- `pichat-extensions`: the launcher's added extensions list.
- `pichat-tools`: the Tools list of the launcher, reconfiguration and job
  drafts.

The temporary preview in the archive-backed Consult picker has no PiChat
window display category, so a `pichat-preview` rule in `display-buffer-alist`
does not control it. Consult chooses the preview window and restores the
previous buffer when the preview ends. Placing it separately would bypass
Consult's restoration of that window.

- `pichat-launch-display-chat-function`: how chats started from the launcher
  are shown.
- `pichat-session-manager-display-chat-function`: how the runtime manager
  shows chats. A custom function can select a frame or tab, then call
  `pichat-session-manager-display-chat-current-tab`.
- `pichat-session-manager-runtime-label`: the manager's label for a runtime,
  including its alias, for use in buffer pickers.

For results that arrive after you move away, see
[Launching runtimes](./launching.md#startup-options).

`pichat-transient-single-column-width` controls when PiChat menus stack
their columns. Set it to zero to leave the column layout to Transient at
all widths. When Transient menu navigation is enabled, the arrow keys stop
at PiChat menu boundaries instead of wrapping.

## Evil

To start chats in Insert state and use Emacs keys in read-only views:

```elisp
(with-eval-after-load 'evil
  (evil-set-initial-state 'pichat-chat-mode 'insert)
  (evil-set-initial-state 'pichat-chat-compose-mode 'insert)
  (evil-set-initial-state 'pichat-view-mode 'emacs))
```

For PiChat bindings in Evil Normal state, enable the optional layer after
Evil loads:

```elisp
(with-eval-after-load 'evil
  (require 'pichat-evil)
  (pichat-evil-setup))
```

The layer keeps Vim motion and search keys. Where a native key would shadow
one, it moves under `g` or `z`. Each feature guide notes its Evil keys.

## Completion

Minibuffer readers of PiChat objects declare a completion category, so
Marginalia, Embark and `completion-category-overrides` can recognize their
candidates. Each category comes with an annotation where PiChat knows more
than the candidate shows.

- `pichat-model`: Pi models, as provider/model (display name and context
  window when Pi reports them).
- `pichat-preset`: preset names, and `default` in the launcher
  (description).
- `pichat-target`: runtime targets: `inferred`, `local` and the IDs in
  `pichat-targets` (kind and TRAMP prefix).
- `pichat-runtime`: chat buffers offered as a destination, such as for
  `pichat-add-reference` (Pi session name, model, project, stopped).
- `pichat-job`: saved jobs (workspace and model). `pichat-jobs-read-job`
  offers the name and the job ID; a job's After this run choice adds the
  job ID only when names repeat, and `None` clears the link.
- `pichat-job-run`: job runs as the task label or job name and the run ID
  (status, job and time), from `pichat-jobs-read-run`; also run chains by
  their first run in `pichat-jobs-chat-chain`.
  `pichat-jobs-candidate-id` returns the ID a candidate names.
- `pichat-session`: saved Pi sessions.
- `pichat-slash-command`: Pi commands, prompt templates and skills.
- `pichat-request-option`: the options a Pi extension offers, in its order.

For example, to match a model by any part of provider/model:

```elisp
(add-to-list 'completion-category-overrides
             '(pichat-model (styles substring)))
```

Prompts keep their input in history variables, so `M-p` recalls earlier
input and `savehist-mode` saves it across sessions: `pichat-model-history`,
`pichat-model-search-history`, `pichat-preset-history`,
`pichat-preset-name-history`, `pichat-target-history`,
`pichat-runtime-history`, `pichat-job-history`, `pichat-job-run-history`,
`pichat-job-name-history`, `pichat-job-workspace-history`,
`pichat-job-input-history`, `pichat-job-input-prompt-history`,
`pichat-job-note-history`, `pichat-job-age-history`,
`pichat-subagent-question-history`, `pichat-session-name-history`,
`pichat-session-search-history`, `pichat-saved-session-history`,
`pichat-command-history`, `pichat-command-arguments-history`,
`pichat-extension-history` and `pichat-extension-input-history`. Launcher
options use Transient's history instead. Fixed choices (queue modes,
thinking levels, timing units, approval answers) and confirmations have
neither a category nor a history.

## Hooks

Hooks for events in runtimes, chats and Jobs. Hooks ending in `-functions`
pass the arguments listed below; return values are ignored. A function
that signals an error is reported in the echo area and skipped, so it never
stops PiChat or the other functions.

Loading PiChat adds nothing to these hooks. PiChat adds its own functions
when their owner starts: the Jobs list and reports their refresh, the
chain delivery when a chat first starts a run chain, and chats and Session
History their diagnostics sections, each when the first one opens.

- `pichat-runtime-started-functions` `(RUNTIME)`: a runtime's Pi process
  started; it may not accept input yet.
- `pichat-runtime-stopped-functions` `(RUNTIME REASON)`: the process
  stopped or failed to start. REASON is `stopped` when PiChat stopped it,
  `error` when it exited on its own. Reconfiguration runs both hooks, as it
  restarts the process.
- `pichat-runtime-source-changed-functions` `(RUNTIME PREVIOUS-ID)`: the
  runtime loaded another Pi session, whose ID and file the runtime now
  holds (`pichat-session-id`, `pichat-session-session-file`). PREVIOUS-ID
  is nil for the first Pi session after the runtime starts.
- `pichat-runtime-registry-changed-functions` `(CHANGE RUNTIME)`: a runtime
  was retained (`added`) or forgotten (`removed`), became or stopped being
  the preferred runtime (`default-changed`), or changed its name, model or
  other cached details (`updated`).
- `pichat-runtime-forgotten-functions` `(RUNTIME)`: a runtime left the
  runtime manager.
- `pichat-chat-source-reset-hook`: runs in a chat buffer when it drops the
  previous Pi session's transcript. Add functions buffer-locally to discard
  what you derived from that Pi session in one chat.
- `pichat-job-run-finished-functions` `(RUN)`: a job run finished; RUN is a
  copy of its record (`:id`, `:job-id`, `:result`, `:reason`, `:summary`).
  Cancelled and failed runs finish too; an uncertain job run finishes when
  you release it.
- `pichat-job-executor-changed-functions` `(EXECUTOR)`: jobs, job runs or
  their execution changed.
- `pichat-job-executor-chain-finished-functions` `(EXECUTOR ENTRY CHAIN)`
  and `pichat-job-executor-chain-forgotten-functions` `(EXECUTOR ENTRY)`:
  a run chain started from a chat finished, or its entry was dropped
  because its first run was deleted. They deliver the chain finish
  notification.
- `pichat-diagnostics-section-functions` `(RUNTIME)`: return extra sections
  for the diagnostics report, as a list of `(TITLE . RECORDS)`. Every
  function contributes; one that fails shows as a "Diagnostics provider
  failed" section. Return cached data only: the functions run while the
  report is built.
- `pichat-chat-header-functions`: see Header segments above.

For example, to note in the echo area when a job run finishes:

```elisp
(add-hook 'pichat-job-run-finished-functions
          (lambda (run)
            (message "Job run %s: %s" (plist-get run :id)
                     (plist-get run :result))))
```

## Lisp functions

Functions for other packages and your configuration, grouped by owner.
Their docstrings give the arguments and the contract. Other names without
a double dash are public too, but mainly serve PiChat's own files.

Runtimes:

- `pichat-session-list`, `pichat-session-by-runtime-id`: the runtimes in
  the runtime manager, and one by its ID.
- `pichat-start-session`, `pichat-stop-session`, `pichat-forget-session`:
  start, stop or forget a runtime. A started runtime asks Pi for its state
  itself and becomes idle without further calls.
- `pichat-session-default-p`, `pichat-set-default-session`: the preferred
  runtime of a runtime's scope.
- `pichat-scope-for-directory`, `pichat-project-root`: the owner scope and
  project a directory belongs to.
- `pichat-saved-session-file-key`, `pichat-saved-session-file-writer`:
  which runtime writes a saved session file, to avoid starting a second
  writer.

Chats:

- `pichat-chat-open`, `pichat-chat-owned-buffer`: show a runtime's chat,
  or return it without showing it.
- `pichat-chat-canonical-entry-cache`, `pichat-chat-live-transcript`: the
  settled transcript and what Pi has streamed since.
- `pichat-chat-source-token`, `pichat-chat-source-generation`: identify the
  Pi session a chat shows, to check later that it still shows it.
- `pichat-chat-pending-work`, `pichat-chat-queue-counts`: unfinished
  submissions, extension questions, synchronization and queued messages.
- `pichat-chat-set-status`, `pichat-chat-clear-status`: a status line of
  your own below the transcript.
- `pichat-chat-add-notice`: a local notice, which may hold buttons, below
  the transcript, only while the chat shows the Pi session you name by its
  source generation. It is never sent to Pi.
- `pichat-chat-refresh-header` and the draft functions above.
- `pichat-reference-format-location`, `pichat-reference-format-block`:
  reference lines and the block that lists them, as
  `pichat-add-reference` inserts them.

The object at point, for commands, menus and Embark targets:

- `pichat-session-manager-runtime-at-point`: the runtime manager row.
- `pichat-jobs-id-at-point`: the saved job or job run row in Jobs and Runs.
- `pichat-sessions-entry-id-at-point`: the Session History entry.
- `pichat-chat-artifacts-at-point`: the code block or other artifact in a
  chat.

Commands that act on a given object instead of the one at point, when
called from Lisp: `pichat-add-reference` (a chat buffer),
`pichat-session-manager-name` and `pichat-session-manager-stop` (a
runtime, without asking), `pichat-artifact-result-copy-report` and
`pichat-artifact-result-share` (a result view), and the Jobs commands that
take a TARGET, such as `pichat-jobs-run`.

Jobs:

- `pichat-jobs-store`: the job store, without starting Jobs.
- `pichat-jobs-executor`: the job executor; nil until Jobs starts, unless
  you ask to start it.
- `pichat-job-record`, `pichat-job-executor-store`: read a job or job run.
- `pichat-job-project` captures a local project root for a global job.
  Pass that value as `:project` to `pichat-job-executor-submit-options`
  with `:job-id` and any declared `:input`. Capture it before changing
  buffers. `:directory` is only for choosing another jj workspace of
  the same repository. Neither option is a model input.
- `pichat-job-executor-notify-changed`: tell observers after changing the
  store yourself.
- `pichat-jobs-selected-runs`: the job runs selected with
  `pichat-jobs-mark`, in the order selected; `pichat-jobs-target-runs`:
  the selection, else the run at point or in a report, else one read by
  completion. Use them for commands that act on several runs.
- `pichat-jobs-read-run`, `pichat-jobs-read-job`: read a job run or saved
  job by completion and return its ID.
- `pichat-jobs-run-answer`: a job run's captured answer, or nil;
  `pichat-jobs-copy-answers` copies several to the kill ring.

Questions (see [Asking about code](./jobs.md#asking-about-code)):

- `pichat-subagent-capture-context`: what a question about the current
  buffer shares; `pichat-subagent-context-description` says it in a few
  words.
- `pichat-subagent-instructions`: the instructions for a question.
- `pichat-changes-capture`: the working change or the changes since
  trunk of a jj or Git repository as one bounded diff;
  `pichat-changes-files` lists the changed files,
  `pichat-changes-description` names what was compared and
  `pichat-changes-repository` finds the repository.
  `pichat-subagent-changes-context` makes a question's context of them,
  `pichat-subagent-review` asks it, and `pichat-subagent-run-diff` reads
  back the diff a job run got.
- `pichat-subagent-submit`: ask a question in a new job run and return its
  ID; `pichat-subagent-model` is the model it uses without asking.
- `pichat-subagent-delegate`: ask a question from a chat, as the
  Questions tools do, optionally with changes, or with a reply function
  that gets the answer while the chat's agent waits for it;
  `pichat-subagent-stop-waiting` ends that wait, cancelling the question
  only for an abort, and `pichat-subagent-waiting-reason` says why a
  queued question has not started;
  `pichat-subagent-chat-context` and `pichat-subagent-delegation-model`
  give what it shares and the model it uses,
  `pichat-subagent-resolve-model` looks a model name up.
- `pichat-subagent-submit-all`: ask several questions about one context
  in job runs of their own, as `pichat-subagent-compare` does, with jj
  changes each in a workspace of its own; `pichat-subagent-isolation`
  says how they are kept apart, `pichat-subagent-comparison` returns the
  comparison a run belongs to, `pichat-subagent-run-workspace` a run's
  workspace and `pichat-subagent-show-answers` shows their reports side
  by side. `pichat-subagent-delegate-all` asks them from a chat, as
  `pichat_subagent_compare` does, and may wait for all answers.
  `pichat-subagent-read-compare-context` and
  `pichat-subagent-read-questions` read what the command asks.
- `pichat-changes-workspace-add`: a jj workspace with the files of a
  capture's recorded commit, which does not touch the user's change;
  `pichat-changes-workspace-changed` says whether it still holds only
  them, and `pichat-changes-workspace-remove` removes it then, or always
  when forced.
- `pichat-subagent-try-all`: try tasks that change files, each in an
  editable jj workspace of its own made from
  `pichat-subagent-try-context`, as `pichat-subagent-try` does, with
  `pichat-subagent-try-preset`; `pichat-subagent-try-instructions` gives
  their instructions and `pichat-subagent-read-tasks` reads them.
  `pichat-subagent-delegate-try` tries them from a chat, as
  `pichat_subagent_try` does. `pichat-subagent-workspaces` lists the
  workspaces not yet removed, also those of earlier Emacs sessions, and
  `pichat-subagent-read-workspace-run` reads a run that has one.
- `pichat-changes-working-copy`: a jj repository's working change,
  recorded, without a diff. `pichat-changes-workspace-files` and
  `pichat-changes-workspace-diff` give an editable workspace's edits;
  `pichat-changes-workspace-trial` merges them onto the checkout's
  working-copy commit in a new commit, without touching any file, and
  `pichat-changes-workspace-take` squashes that trial into it, or
  `pichat-changes-workspace-drop-trial` abandons it.
- `pichat-subagent-chat-requests`, `pichat-subagent-chat-request`: the
  questions a chat asked in the Pi session it shows now;
  `pichat-subagent-request-run`, `pichat-subagent-answer` and
  `pichat-subagent-cancel` read or cancel one.

Saved sessions: `pichat-sessions-emacs-file` and
`pichat-sessions-runtime-file` translate a saved session file's name
between Emacs and a runtime.

## External prompts

`pichat-external.el` lets your own code send prompts from outside Emacs, such
as messages from another device, to one chat you choose:

- `pichat-external-bind`: accept prompts for a chat and return a binding ID.
- `pichat-external-submit`: queue a prompt for a binding, optionally with
  images. Its callback reports when the prompt starts, when it waits for you
  in the chat, and its result. Its help lists the statuses.
- `pichat-external-unbind`: stop accepting prompts.
- `pichat-external-find-binding`, `pichat-external-session-binding`: look up a
  live binding.

Prompts wait until the chat is idle and leave your draft alone. You can keep
using the chat. Only the answer to the external prompt is reported. Text that
starts with a slash is sent as text, not run as a command.

A binding ends when the runtime stops or restarts, the chat closes, or the
runtime loads another Pi session. Bind again to continue.

External prompts use the chat's own tools. In a chat with `bash`, whoever can
send a prompt can run commands as you.

## Project commands

PiChat keeps no project registry of its own. To add it to `project.el`:

```elisp
(defun my/project-pichat ()
  (interactive)
  (let ((default-directory (project-root (project-current t))))
    (pichat-launch)))
(with-eval-after-load 'project
  (define-key project-prefix-map (kbd "P") #'my/project-pichat)
  (add-to-list 'project-switch-commands '(my/project-pichat "PiChat" ?P) t))
```

## Inspection

`pichat-debug.el` returns runtime state as Lisp data; see
[Diagnostics](./diagnostics.md).
