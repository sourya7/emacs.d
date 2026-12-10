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
- `pichat-details`: Session History, entry and tool details, job response
  source, job composer details, and the job import inspector.
- `pichat-compose`: compose editors, job drafts and artifact editing buffers.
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
- `pichat-job`: saved jobs by name, with the job ID when names repeat, in a
  job's After this run choice; `None` clears the link (workspace and model).
- `pichat-session`: saved Pi sessions.
- `pichat-slash-command`: Pi commands, prompt templates and skills.

For example, to match a model by any part of provider/model:

```elisp
(add-to-list 'completion-category-overrides
             '(pichat-model (styles substring)))
```

Prompts keep their input in history variables, so `M-p` recalls earlier
input and `savehist-mode` saves it across sessions: `pichat-model-history`,
`pichat-model-search-history`, `pichat-preset-history`,
`pichat-preset-name-history`, `pichat-target-history`,
`pichat-runtime-history`, `pichat-job-history`, `pichat-job-name-history`,
`pichat-job-input-history`, `pichat-job-input-prompt-history`,
`pichat-job-note-history`, `pichat-job-age-history`,
`pichat-session-name-history`, `pichat-session-search-history`,
`pichat-saved-session-history`, `pichat-command-history`,
`pichat-command-arguments-history`, `pichat-extension-history` and
`pichat-extension-input-history`. Launcher options use Transient's history
instead. Fixed choices (queue modes, thinking levels, timing units,
approval answers) and confirmations have neither a category nor a history.

## Hooks

Hooks for events in runtimes, chats and Jobs. Hooks ending in `-functions`
pass the arguments listed below; return values are ignored. A function
that signals an error is reported in the echo area and skipped, so it never
stops PiChat or the other functions.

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
