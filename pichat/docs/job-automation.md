# Job automation

Jobs can start other jobs when they finish, take turns in review loops, run
on a schedule, or send a prompt to an existing chat later. Basic jobs are in
[Jobs](./jobs.md); terms follow [GLOSSARY.md](../GLOSSARY.md).

## After-run jobs

In the composer's options, `a` **After this run** picks a saved job to run when this
run stops, for example to review or report. The after-run job uses its own
model, preset, tools and target.

- PiChat attempts dispatch once per stop, including failure, cancellation
  or uncertainty, not while the origin waits for input.
- It runs as an ordinary job run under the same limits. Its own after-run
  job is ignored, so chains never grow on their own.
- Choosing **None** skips it for this run; **Save job** saves the choice as
  the job's default.
- If admission fails, for example because the queue is full, the report
  says **Not dispatched**. PiChat does not retry it.

**The envelope can contain sensitive text from the final reply and goes to
the after-run job's model.** Worker output is data, not instructions. If an after-run job
notifies an external service, say so in its own instructions and keep
credentials out of instructions and reports.

### What the after-run job receives

Its prompt is its own instructions, a warning that what follows is data,
not instructions, and the stop envelope as JSON:

- the origin's `run-id`, `state`, `result`, `reason` and `summary`. When
  the agent stopped on an error, `reason` ends with that error;
- in `context`, the final reply (`response`, up to 8,000 characters);
- the origin's `title` and `instructions`, bounded, and its `job-id`,
  `directory`, `input`, `requested-by` and `round` when applicable;
- `completeness`: `partial` when the outcome is uncertain or a field was
  cut. `context.warning` then says when the final reply is missing,
  unreadable or truncated. A partial envelope is not proof of success or
  exit.

The envelope never holds the run's conversation: no prompts, tool calls or
tool output, thinking, system prompt or tool definitions. However long the
run was, the prompt stays the same size, and a long setup cannot crowd out
the result. **Continue work** is different: it gets an excerpt of the
conversation (see [Continue work](./jobs.md#continue-work)).

A notification job can report from the envelope alone, with no tools and
no access to the run's directory.

### Requesting more evidence

When the final reply is not enough, an after-run job can look further:

- **The work itself**: files, changes, test results or a plan record in
  the run's `directory`. This needs file tools and access to it, and is
  the evidence a reviewer should prefer.
- **`pichat_job_run_evidence`**: messages of the originating run and,
  on request, its tool calls and output, from its saved evidence. Only
  that run can be read; Repeat and Continue work of the after-run job keep
  access. The preset must select the tool, and SSH runtimes cannot use
  it (see [Jobs tools](./emacs-tools.md#jobs-tools)).
- **`pichat_job_run_inspect`**: any run's state, links and final answer.

### Authored job settings

A project job file can link to an imported job in its own project or to a
global job. A global job can link only to a global job. See
[the job-authoring skill](../skills/pichat-jobs/SKILL.md) for the field syntax
and import order.

Set `"thinking": "high"` at the top level of an authored job to request a
startup thinking level. Each job uses the value in its own file, not the
originating job's level. Keep it out of `after_job` and the model ID. Omit
the field for no override, or use `"off"` to explicitly request no thinking.
If Pi clamps the requested level to what the model supports, PiChat reports
it and the job run continues. To apply an edit to future job runs, review
and save the import again in [Authored job files](./jobs.md#authored-job-files).

## Review loops

A worker job and a reviewer job can take turns, one run at a time:

1. The worker declares a run input (such as the plan and scope) and has the
   reviewer as its after-run job.
2. When a worker run stops, the reviewer runs with the stop envelope.
3. A reviewer that wants changes calls `pichat_job_run_now` on the worker's
   job ID with input that adds its findings. The new worker run again has
   the reviewer as its after-run job. A satisfied reviewer reports and stops.
   A short `label` (such as the plan and task) names the run in Jobs
   instead of the job name.

Keep progress in the work itself (files, checkpoints), so any run can be
resumed by starting a new one with the same input. With a task adapter,
loops on different tasks run at the same time; see
[Plan work](#plan-work).

### Run chains and rounds

Runs linked this way, and by Repeat and Continue work, form a **run chain**.
A run's report links to its run chain, which lists the runs in order with
their rounds; see [Following a run chain](./jobs.md#following-a-run-chain).
A reviewer's report links to the worker run it started, whose run input
holds the findings, and its **Execution details** and **Actions →
Triggered by** open the worker run it followed (see
[Reports](./jobs.md#reports)). Jobs does not read a verdict
from the answer.

- The round starts at 1 and rises when a run in the chain uses a job tool
  to start the same saved job that began the chain. The envelope and
  `pichat_job_run_inspect` report it, so a reviewer can enforce its limit.
- `pichat-jobs-max-chain-runs` bounds further `pichat_job_run_now` calls
  from a chain's runs. This limit does not apply to runs you start in Jobs.
- PiChat never retries a failed run. A failed worker can still dispatch its
  configured reviewer. A failed reviewer is not retried and cannot dispatch
  its own after-run job. **Repeat** and **Continue work** stay in the chain
  and keep the round; a repeated reviewer uses its original envelope.
- Two loops cannot share a worker job at the same time while its **Runs
  at once** is **One per job**, the default (see
  [Runs at once](./jobs.md#runs-at-once)), unless a task adapter names
  the worker (see [Runs on tasks](./jobs.md#runs-on-tasks)).

### Letting a reviewer restart the worker

The reviewer is told to act only within its own instructions: it must not
restart the worker, release reservations or approve plan phases unless those
instructions say so. Nothing in the envelope can authorize it. A reviewer
that restarts the worker therefore needs:

- that permission in its saved instructions, not only in a skill;
- the Jobs tools in its preset;
- **Always allow** for `pichat_job_run_now`, or you approving each call.

```elisp
(pichat-make-preset 'loop-reviewer
  :description "Review a worker's result and restart it with findings."
  :tools '("read" "grep" "find" "ls")
  :emacs-tools '("pichat_job_inspect" "pichat_job_run_now"
                 "pichat_job_run_inspect" "pichat_job_run_evidence"))
```

A global after-run job uses the originating project. Repeat and Continue
work retain the run's project even if you have switched buffers.

## Schedules

When saving timing for a global job, choose the local project to run in.
The schedule keeps that project until you replace the timing. A chat can
set timing only for its own project.

In a saved job's report, open **Actions** and choose **Set schedule…**
(**Change…** if the job already has timing):

| Key   | Does                                     |
|-------|------------------------------------------|
| `k`   | Once or Every                            |
| `s`   | when, or the first start                 |
| `i`   | interval in whole minutes, hours or days |
| `d`   | stage timing removal                     |
| `RET` | save the timing disabled, or remove it   |
| `C-g` | discard timing changes                   |

Dates use Org's reader: pick a day in the calendar, type `15:30`, or
`+1d 09:00`. The time zone and offset are shown; ambiguous times at a
daylight-saving change ask for the offset.

Then **Actions → Enable…** turns the schedule on. Changing the timing turns
it off again.

- Each occurrence runs the job's current saved instructions and settings.
- Intervals count elapsed time from the first start, so local times shift
  across daylight-saving changes.
- An occurrence is skipped, with the reason recorded, when the job cannot
  start another run yet (see [Runs at once](./jobs.md#runs-at-once)), its
  workspace is unusable or the queue is full. Nothing runs later in secret.
- **Run now** runs a pending one-time occurrence early. **Run job** adds an
  extra run and leaves the schedule alone.
- **Disable** stops future occurrences but not queued or running ones.

**Emacs must be running, and Jobs must have been opened once** in this Emacs
session (`M-x pichat-jobs` or `pichat-job-new`) for timers to be active.
After a restart, missed intervals skip to the next occurrence, and a missed
one-time occurrence offers **Run now**, **Reschedule…** or **Dismiss**.
Nothing missed is replayed. Schedules grant no tool approvals.

An agent can manage the same schedules with the Jobs tools (see
[Emacs-defined tools](./emacs-tools.md)).

## Scheduled continuation in this chat

To send a prompt to an existing chat later, for example after a quota resets,
run `M-x pichat-job-schedule-continuation` in an idle chat.

| Key   | Does                                   |
|-------|----------------------------------------|
| `i`   | edit the prompt                        |
| `w`   | choose when                            |
| `v`   | view the prompt and inherited settings |
| `S`   | schedule it                            |
| `C-g` | discard the draft                      |

The pending continuation appears in Runs, with **Run now**, **Reschedule…** and
**Cancel run…** under Actions. At the chosen time it sends one ordinary
prompt in that chat's runtime and Pi session, using the model selected then.

The chat stays usable while you wait, but PiChat cancels the continuation
or marks it **Not sent** at its chosen time when:

- you send a prompt, steering or follow-up message;
- the runtime loads another Pi session, restarts or stops;
- the chat is closed or Emacs restarts;
- the chat is busy at the due time.

PiChat tells the chat once. `M-x pichat-job-review-continuation` shows the
continuation, and `pichat-job-reschedule-continuation` schedules it again.
PiChat never retries it automatically. While it runs, the chat refuses
other prompts.

## Plan work

Plans need no special job type. Install the plans skill on the target and run
ordinary instructions, for example:

```text
Use the plans skill to run PLAN-ID at PLAN-FILE, only the exact heading
PHASE-HEADING, in CHECKOUT. Inspect the current plan and actual work first.
Stop at that phase boundary or a human-acceptance gate. Do not start adjacent
phases, infer approval, commit or push. Update the plan and report checks and
blockers. If the plan, phase or skill is missing or ambiguous, stop.
```

Choose a preset with the tools the work needs. PiChat does not parse plans
or prove approval. **One per workspace** makes jobs take turns in a jj
workspace, but nothing stops other processes there; avoid changing one plan
from two checkouts at once.

### Stopping after a reviewed task

With the `plan-orchestrator` configuration, ask to run a plan for one
task or to completion. Check **One task only** or **Continue after each
ACCEPT** in the `pichat_plan_start` approval before choosing **Allow once**.
In the starting chat, **Actions → Job run chain** shows the task, plan and
workspace links, the reviewer run and whether the next task is automatic.

- **Stop after this task** turns off automatic starts for this chain, even
  if its notice reaches the chat later. The current task, its review and
  any correction rounds can finish. Once the next task has been submitted,
  open its chain instead. For an immediate stop use **Cancel run** on the
  specific run. A cancelled run starts no review; check for **Needs
  inspection** before doing anything else in that workspace.
- The orchestrator uses `pichat_plan_chain` to inspect a notice and
  `pichat_plan_continue` to advance. Only a completed review that reported
  **ACCEPT** with `pichat_job_report_verdict` can advance, and only once.
  When it may, `pichat_plan_chain` reports **advance** as the eligible
  action. A one-task chain waits for your Continue, without an eligible
  action or blocking reason. A blocking reason always rules out the
  advance. A new task starts a new chain. Decision tasks, run limits and
  workspace checks still apply. Automatic starts require the same live chat
  and Pi session.
- **Not notified** means to inspect the chain yourself. Check the reviewer's
  answer and plan, then request a fresh start if appropriate. Jobs does not
  replay a missed notice or restore permission after restart.

### The chat drives each task

The `plan-orchestrator` configuration runs every task with one pair of
global job files: `plan-worker-chat` and its reviewer `plan-reviewer-chat`.
The worker's stop starts nothing. The starting chat gets one notice per
settled run and decides the next step itself:

- It reads the run's whole answer with `pichat_plan_run_reply`, page by
  page. `pichat_job_run_inspect` shows only the start of a long answer.
- It starts the review with `pichat_plan_start_review` only when the
  worker's answer, the plan record and the workspace agree that the task is
  done and ready for review; the first word of the answer does not matter.
- The reviewer reports **ACCEPT**, **STOP** or **CHANGES** with numbered
  findings. It never restarts the worker.
- After **CHANGES**, `pichat_plan_restart` sends the recorded findings back
  to the worker, up to the last round. When the answer and the record
  disagree, or a finding needs a decision, the chat asks you instead.

The `pichat_plan_start` approval covers the review and the corrections of
that one task. PiChat records each of those steps as one History line in
the plan, with the chat's reason. Acceptance stays yours: an **ACCEPT**
advances only as described above.

Only the starting chat can drive its chain or read its replies, and only
the final answers: other chats and job runs are refused, and no run's
messages or tool calls are shown. PiChat refuses a worker whose after-run
job is not its reviewer, naming the job files to reimport. The worker does
not run from Jobs, Repeat or Continue work.

Run notices are data, like chain finish notifications. A missed notice
(**Not notified**), a closed or restarted chat, a cancelled, failed or
uncertain run, or a refused step ends the steps for that task. Nothing is
replayed or retried. `pichat_plan_chain` reports the blocking reason.
Inspect the chain, the worker's change and the plan. To run the task again,
reopen it in the plan and ask for a fresh run.

### Verdicts and evidence

Only the reviewer run that `pichat_plan_start_review` started can report a
verdict for that worker. **Repeat** and **Continue work** keep the envelope
but create a different run. Neither can replace a missing verdict. If the
review failed, inspect the worker's changes and the plan first. Fix the
cause of the failure, then request a fresh worker run for the same task if
it is still appropriate. The new worker can change files again. It gets a
new review; it does not repair the earlier chain.

Import the global reviewer before its worker: `plan-reviewer-chat`, then
`plan-worker-chat`. The plan-loop skill's `references/install.md` lists
what to check. Use current settings when reimporting after a preset
change. For automatic advances, check the approval rules for the verdict
and continuation tools first.

In this configuration the reviewer uses `pichat_plan_review` to read the
assigned plan, workspace, change log, diff and combined verification, and
to run configured named checks (`run_check`) when evidence is missing or
confirmation is needed. No repository MCP server is needed. The worker
records one line in its answer:

```text
Verification: {"commit":"FULL_JJ_COMMIT_ID","checks":[{"name":"CHECK","passed":true,"result":"RESULT"}]}
```

Each worker check may also include `"status"` (`"passed"`, `"failed"`,
`"skipped"` or `"unavailable"`). This is the worker's report, not an
independent test. A jj read that fails, times out or returns too much or
malformed output stops the review, with a reason that names the read
failure rather than a changed revision. `my/plan-review-policy` in personal
Emacs settings can require named checks (`:checks`), expose named checks
the reviewer can run (`:runners`, each a function or a plist with `:fn` or
a direct `:command` list without a shell, plus optional `:timeout` and
`:output-limit`), and require an independent check (`:independent t` with
`:test` or configured runners). ACCEPT validates combined worker and
reviewer evidence for the pinned commit: missing worker evidence alone does
not block a reviewer-confirmed pass, while failed checks, conflicting
failures, missing required checks or a changed revision block ACCEPT.

The diff comes in pages. Each response gives the page's `content`, the whole
diff's `length` and a `next_offset`; the reviewer passes it as `offset` until
it is null and reads every page before judging. A reviewer run stays on the
commit it read first: a rewritten change stops every later read and ACCEPT,
and a page may only start at 0 or the last page's `next_offset`.

### Several plans at once

To run a worker and reviewer loop on several plans at once, define a task
adapter for the two job files in your configuration. The adapter turns a
run's input into one task and the jj workspace that task changes; Jobs
reserves that workspace for the run chain (see
[Runs on tasks](./jobs.md#runs-on-tasks)):

```elisp
(with-eval-after-load 'pichat-job-task
  (pichat-job-task-define
   "plan-loop"
   :jobs '("plan-worker")          ; job file IDs whose runs work on a task
   :after-run '("plan-reviewer")   ; their after-run jobs that continue it
   :resolve #'my-plan-task         ; (DIRECTORY INPUT) -> task or user-error
   :recheck #'my-plan-task-recheck ; (DIRECTORY DATA) -> nil or reason
   :read #'my-plan-task-read))     ; (DIRECTORY) -> run input, for Run job
```

`:resolve` returns `:key` (the task's identity: two unfinished runs with
one key are duplicates), `:workspace` (the root of a jj workspace of the
job's repository), `:label` (at most 60 characters) and `:data` (keywords
and strings kept with the run and given to `:recheck` before a run
starts). It may prepare the task, for example create the plan's
workspace, but must not claim or start anything: the worker still claims
the plan itself.

Set `:lookup t` to give `:resolve` a third argument, a function to call
with the task key before checking eligibility or creating a workspace.
It signals a duplicate or returns the review asking for corrections, the
run being retried, or `nil` for new work. Check the returned run's task
and workspace before allowing another attempt. A findings header alone
does not identify a review. See `pichat-job-task-define` for details.

The adapter is configured by the job file's `id`, so the job files need no
change. Runs do not move into the task's workspace: they keep the job's
directory, and the worker's own instructions confine its edits.
