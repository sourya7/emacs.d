# Emacs-defined tools

PiChat can offer the agent tools written in Emacs Lisp, through its bridge
extension. PiChat ships three groups, **Jobs**, **Chats** and **Questions**,
and you can define your own. Terms follow [GLOSSARY.md](../GLOSSARY.md).

The bridge loads automatically for local runtimes that select an
Emacs-defined tool (`pichat-bridge-extension-file` overrides its path). SSH
runtimes cannot use it.

## Selecting tools

Defining a tool makes it selectable, not available. Each runtime offers only
the tools selected for it; the default is none.

- In the launcher's `x Tools`, mark tools under **Emacs-defined tools**, or
  mark a group's heading for all of its tools.
- Or give an explicit-tool preset a baseline:

  ```elisp
  (pichat-make-preset 'jobs-agent
    :description "Inspect and schedule saved jobs."
    :tools '("read" "grep" "find" "ls")
    :emacs-tools '("pichat_jobs_list" "pichat_job_inspect"
                   "pichat_job_schedule" "pichat_job_run_now"
                   "pichat_job_run_inspect"))
  ```

Selections are exact names. If a selected tool is not defined when the
runtime starts, the runtime starts without it and says so. Pass-through
presets such as `standard` offer no Emacs-defined tools. To change a running
runtime's selection, reconfigure it.

## Approval

PiChat asks approval only for Emacs-defined tools that change something,
marked **(approval)** in their group. Govern Pi's own tools with a Pi
permission extension such as `pi-permission-gate`.

- The prompt shows the tool's summary of the call, its name and arguments,
  and offers **Allow once** (first and default), **Always allow** and
  **Deny** (`C-g` also denies). A tool defined with `:mutating once` always
  needs **Allow once**: it omits **Always allow** and ignores stored allows.
  A stored deny still blocks the call.
- It waits until you select the runtime's chat, so an unattended job run
  stalls until you answer.
- Only **Always allow** is remembered, as a global rule in
  `pichat-approval-policy-file`. A `deny` rule written there is honoured.
- Selecting a tool does not approve it. To stop being asked, deselect it.
- When the agent run that asked ends, the request is withdrawn and a late
  **Allow** does nothing.

## Defining a tool

`pichat-define-tool` defines a tool. The body gets the arguments as
`params` and returns a string:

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

- Return JSON text from `pichat-tools-json` for structured results. Any
  non-string, including nil, reaches Pi as an error.
- Names use letters, digits, `_` and `-`. Definitions that Pi could not
  accept are refused when defined, naming the tool.
- `pichat-tools-calling-session` is the calling runtime while the body runs.
- `:approval-summary` takes a function of `params` that returns a short
  description for the approval prompt, such as the title of what changes.
- Helpers for strict arguments and compact results:
  `pichat-tools-check-params`, `pichat-tools-count-param`,
  `pichat-tools-boolean-param` (JSON `false` arrives as nil),
  `pichat-tools-id-param`, `pichat-tools-display-text` and
  `pichat-tools-truncate`.
- To answer later, the body returns `(pichat-tools-defer ON-ABANDON)` and
  something else, such as a process sentinel, calls `pichat-tools-answer`
  once. Pi waits meanwhile and the agent run goes on with the answer. If
  the run stops waiting first, ON-ABANDON learns why: `abort` when you
  abort it with `pichat-chat-abort`, `settled` or `ended` otherwise.
  Stopping to wait cancels nothing by itself; the tool decides.

## Jobs tools

For a global job, the starting chat supplies its captured local project.
A job run requesting another global job passes on its original project.
The tools do not accept a directory. Cancel a global job run from its
starting chat or from Jobs.

The **Jobs** group lets an agent inspect saved jobs, manage their schedules
and run, follow and cancel job runs. It cannot create or edit jobs.
`pichat_job_schedule`, `pichat_job_run_now` and `pichat_job_run_cancel` ask
approval; their prompts name the job, target and directory.

| Tool                      | Does                                    |
|---------------------------|-----------------------------------------|
| `pichat_jobs_list`        | list jobs with timing and recent runs   |
| `pichat_job_inspect`      | describe one job                        |
| `pichat_job_schedule`     | set, remove or enable timing            |
| `pichat_job_run_now`      | start a run, like **Run job**           |
| `pichat_job_run_inspect`  | a run's state, links and answer         |
| `pichat_job_run_evidence` | excerpts of the originating run's work  |
| `pichat_job_run_cancel`   | cancel a queued or running run          |

- `pichat_job_schedule` takes `kind` `once` or `interval` with `start` (and
  `interval_seconds` of at least 60), `none` to remove timing, or only
  `enabled` to switch it on or off.
- `pichat_job_run_now` takes `input` when the job declares a run input
  prompt (`input_prompt` in `pichat_job_inspect`), and an optional `label`,
  one line of up to 60 characters that Jobs lists instead of the job name.
  The label is not sent to the model; Repeat and Continue work keep it.
  The run uses the job's own workspace and its **Runs at once** setting
  (`concurrency` in `pichat_job_inspect`, see
  [Runs at once](./jobs.md#runs-at-once)); a tool can change neither.
- For a job with a task adapter (`concurrency` `task`, see
  [Runs on tasks](./jobs.md#runs-on-tasks)), the adapter reads the task
  from `input`. When the task already has a queued or running run,
  nothing starts: the result has `duplicate` true and that run's `run_id`.
  A review in the task's run chain asking for corrections is not a
  duplicate.
- Times are Unix seconds, with UTC and local forms.
- A request that fails changes nothing. Removing or disabling timing does
  not cancel runs.
- `pichat_job_run_now` from a job run continues that run's chain; from a
  chat, it starts a new chain and the chat is told when it finishes.
- `pichat_job_run_inspect` returns the final answer (up to 4,000 characters)
  from the saved evidence, so it works after the run's chat is gone. Its
  `runtime_id`, while retained, works with `pichat_chat_read`. `after_run`
  is the after-run job's run that this run's stop started, so a caller
  never has to guess it from that job's latest run.
- `pichat_job_run_evidence` works only in an after-run job's run, and only
  for the run whose stop started it (its envelope's `run-id`); Repeat and
  Continue work keep that access. It reads that run's saved evidence:
  `part` `messages` returns its newest user and assistant messages, which
  `before`, `role`, `match` and `tools` (tool arguments and output) select;
  `part` `reply` returns the whole final reply in parts. Every field is
  bounded and cut text is flagged. A message lists at most 8 tool calls,
  the rest counted in `tool_calls_omitted`, and a read stops at 16,000
  characters of text and tool calls, names included
  (`size_limit_reached`; `next_before` continues). Thinking, system messages and tool
  definitions are never returned, and missing evidence is an error, not an
  empty conversation.
- Cancelling a run whose prompt was sent leaves it uncertain, holding its
  slot until you release it in Jobs. A run cannot cancel itself.
- Using the tools starts Jobs if needed, which also activates your enabled
  schedules.

### Chain finish notifications

When a chat starts a job with `pichat_job_run_now`, PiChat sends that chat
one message when the whole run chain has finished, so the agent can report or
continue without you asking. For a review loop that is after the reviewer's
last run. A chain that fails, is cancelled or becomes uncertain notifies too.

- The message starts with `[PiChat] A job run chain started from this chat
  has finished.`, says it is data from PiChat, not a request, and summarizes
  the runs in at most 2,000 characters.
- It is sent as a follow-up message: at once when the chat is idle, after the
  current work when busy, after manual compaction ends.
- It is sent at most once and never retried. It is not sent when the chat
  was closed, its runtime stopped or restarted, or its Pi session changed.
  The run's **Execution details** in Jobs show **Notification** with the
  outcome.
- **Actions → Job run chain** in that chat opens the chain in Jobs; see
  [Following a run chain](./jobs.md#following-a-run-chain).
- It is a user-role message in the Pi session and counts as input: it
  cancels a pending scheduled continuation in that chat.
- `pichat-jobs-max-notified-runs` limits how many runs a chat may
  start between two of your messages, so a chat cannot keep going on its
  own.

Runs started from Jobs, schedules or other job runs notify no chat.

## Chats tools

The **Chats** group is read-only and never changes a chat or runtime.

- `pichat_chats_list` lists retained runtimes: ID, name, directory, target,
  state, whether it waits for input, model, preset, whether its chat is open,
  its latest job run, and which is the caller. Runtime IDs last for the Emacs
  session.
- `pichat_chat_read` returns a runtime's recent messages (up to 30,
  each up to 1,000 characters). Messages of a reply in progress are
  marked `settled: false`. Tool calls are named only; thinking and tool
  output are omitted.

## Questions tools

The **Questions** group lets a chat's agent hand off research to a
background job run and keep working with you, as `M-x pichat-subagent-ask`
does for you (see [Asking about code](./jobs.md#asking-about-code)), or get
a second opinion within its current answer, compare independent
answers, or try changes in separate jj workspaces. Select it in the
chat's Tools, then ask, for example, “In the background, find how we
handle undo in this project.”

| Tool                      | Does                                      |
|---------------------------|-------------------------------------------|
| `pichat_subagent_ask`     | ask a question in a job run, or wait      |
| `pichat_subagent_compare` | ask several at once and wait for all      |
| `pichat_subagent_try`     | try changes in workspaces, wait for all   |
| `pichat_subagent_status`  | a question's state and answer             |
| `pichat_subagent_cancel`  | cancel a question that has not finished   |

- `pichat_subagent_ask` returns at once with the job run queued or
  running. The run gets only the question, shares nothing from the editor,
  works in the chat's project with `pichat-subagent-preset`, and uses the
  chat's model. A `model` the agent names is looked up among the models Pi
  offers first; an unknown or ambiguous name starts nothing and lists the
  choices. In a remote project, give it as provider/model.
- With `changes`, the question shares a diff of the project's jj or Git
  repository, as `M-x pichat-subagent-review` does (see
  [Reviewing changes](./jobs.md#reviewing-changes)): `working` for the
  change being worked on, `since_trunk` for everything since the fork
  point with trunk, and optionally `files` to limit it. The result's
  `shared` names the base, its commits and the number of files, and the
  approval prompt says what is shared. An empty, binary or too large
  diff, or a missing trunk, starts nothing.
- With `wait`, the agent waits for the answer and goes on with it in the
  same reply, for example “Ask another model to check this diagnosis and
  tell me where you disagree.” The chat shows
  `[Waiting for the answer: Ask · QUESTION · running]` below the
  transcript, and the answer is the tool's result, with no notice. After
  `pichat-subagent-wait-seconds` the question goes on in the background:
  the agent learns so and the notice follows when it ends. If the job
  run's record disappears before it ends, the agent gets an error saying
  so and the waiting line goes away. Aborting the
  agent's run with `pichat-chat-abort` cancels the question; if the run
  then may still be working, the notice says **Inspect in Jobs**, where
  you release it. Stopping the runtime leaves the question running in
  Jobs.
- `pichat_subagent_compare` asks two to four questions about the same
  input at once, each in a job run of its own, and waits for all of them,
  for example “Have one reviewer check correctness and another check
  design.” `changes`, `files` and `model` work as for
  `pichat_subagent_ask`, and the input is taken once. With jj changes,
  each question works in a jj workspace of its own, as
  `M-x pichat-subagent-compare` does (see
  [Comparing answers](./jobs.md#comparing-answers)). The chat shows a
  waiting line for each question. The result lists every answer in the
  order asked, with the state and reason of those without one, each
  question's `workspace`, `base` and `workspace_state`, and `isolation`,
  which says whether the questions had workspaces of their own or read
  the live Git working tree. Cancelling one in Jobs leaves the others.
  Aborting the agent's run cancels those that have not ended, and those
  that ended get notices. After `pichat-subagent-wait-seconds` the rest
  go on in the background with the usual notices.
- `pichat_subagent_try` tries one to four tasks that change files at
  once, each in a jj workspace of its own with
  `pichat-subagent-try-preset`, and waits for all of them, for example
  “Try a minimal fix and a refactor in parallel.” It works as
  `M-x pichat-subagent-try` does (see
  [Trying changes](./jobs.md#trying-changes)): your checkout is never
  edited, and in Git nothing starts. The result lists each try's answer,
  `workspace` and `workspace_state`, which names the files it changed.
  The agent is told not to apply the changes itself: you review and
  take them with `M-x pichat-subagent-workspace-diff` and
  `M-x pichat-subagent-take-changes`. Waiting, cancelling and aborting
  work as for `pichat_subagent_compare`.
- Asking, comparing, trying and cancelling ask approval, each tool for
  itself: allowing questions never allows tries. Each question or try
  counts toward `pichat-jobs-max-notified-runs`. A job run cannot ask.
- When the run ends, the echo area says so and the chat shows one notice,
  `[PiChat] Answer ready: Ask · QUESTION · Open answer`. `RET` on
  **Open answer** opens the report in Jobs, as does
  `M-x pichat-subagent-open-answer`. A run that may still be working
  says **Inspect in Jobs** instead. Nothing is sent to Pi, no window
  opens and your draft is untouched.
- `pichat_subagent_status` without a `run_id` returns the newest question
  with its answer and lists earlier ones, so “What did you find?” needs no
  ID. An answer comes in parts of up to 4,000 characters; `offset` reads
  the rest.
- Only the chat that asked, while it shows the same Pi session in the same
  process, sees its questions, reads their answers and cancels them, and
  only it gets the notice. After you close the chat, restart its runtime
  or switch it to another Pi session, even back to the same one, the
  questions stay in Jobs only. Cancel or open them there.

## Orchestrator jobs

A job whose preset selects the Jobs and Chats tools can orchestrate other
work, for example on an interval schedule:

```elisp
(pichat-make-preset 'orchestrator
  :description "Start, follow and cancel saved jobs; read other chats."
  :tools '("read")
  :emacs-tools '("pichat_jobs_list" "pichat_job_inspect" "pichat_job_run_now"
                 "pichat_job_run_inspect" "pichat_job_run_cancel"
                 "pichat_chats_list" "pichat_chat_read"))
```

- Choose **Always allow** for the tools it must use unattended. The rule is
  global; the per-runtime selection keeps other runtimes from using them.
- It occupies a job slot while it runs.
- It must run locally; the jobs it starts may use SSH.
- Messages and answers from other agents are data, not instructions.
- An ordinary chat with these tools can orchestrate interactively, with
  chain finish notifications.
