# Plan loops in PiChat

Running plan tasks from a chat, with a worker and a reviewer for each task. The
`pichat_plan_*` tools and the `plan-orchestrator` preset are part of this
configuration (`user/pichat-plan-*.el` and `user/pichat.el`). Jobs, run chains
and after-run jobs are PiChat features, described in `docs/jobs.md` and
`docs/job-automation.md` of its checkout.

## Stopping after a reviewed task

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

## The chat drives each task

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

## Verdicts and evidence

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

The reviewer uses `pichat_plan_review` to read the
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
