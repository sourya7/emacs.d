# Jobs

A job is reusable instructions plus captured execution settings: workspace,
preset, tools, model and target. Each time it runs, a **job run** starts a
fresh independent runtime, sends the instructions and records the answer.
After-run jobs, review loops and schedules are in
[Job automation](./job-automation.md). Terms follow
[GLOSSARY.md](../GLOSSARY.md).

## Writing a job

`M-x pichat-job-new` (Jobs `+`) opens a job composer buffer for the
current project, where you write the instructions. Above the text it shows
the workspace, target, preset and model, from your defaults. It starts
nothing until you choose to:

- `C-c C-c` **Run once** runs the text without saving a job, and its report
  takes the buffer's place;
- `C-c C-s` **Save job** saves it without running it, and opens the job's
  report;
- `C-c C-o` **Options** shows the other settings (below);
- `C-c C-k` **Discard** discards the draft, after asking.

Running and saving ask only for what is missing: a model when none is
configured, and a name when saving, suggesting the first line. Quitting
any of these questions starts and saves nothing and keeps the text. The
model list loads in the background; if you leave the draft before it
arrives, PiChat asks nothing, starts nothing and keeps the draft for
you to run again. Running and saving always use the whole text, also
when the buffer is narrowed. While a composer buffer is open,
`pichat-job-new` shows it again.

The options menu edits the same draft. Its keys:

| Key | Field            | Key | Field             |
|-----|------------------|-----|-------------------|
| `n` | Name             | `p` | Preset            |
| `i` | Instructions     | `m` | Model             |
| `d` | Workspace        | `x` | Tools             |
| `a` | After this run   | `t` | Target            |
| `u` | Run input prompt | `v` | View all settings |
| `c` | Runs at once     |     |                   |

It also has `r` **Run once** and `s` **Save job**. `i` and `C-g` return to
the text with the draft kept. Changing the preset asks before resetting the
chosen tools.

Repeat, Continue work, Save as job and editing a saved job (Actions
**Edit…**) open the same menu over the report or list. There, `i` opens
the instructions in an editor where `C-c C-c` applies and `C-c C-k`
cancels, and `C-g` discards the draft. In the settings review and authored
import inspector, `t` returns to the menu; `q` quits the window without
reopening the menu.

Starting a job from a chat does not use that chat's runtime, draft or images.

## Asking about code

`M-x pichat-subagent-ask` asks a question in a one-off job run, so you can
keep editing while it works. No chat or saved job is needed, and none opens.

- With an active region, the question includes the selected text as the
  buffer shows it, unsaved edits included, with its file and lines. Without
  one, the question is about the project and includes nothing from the
  buffer. The prompt says which, as in `Ask about lines 12-30 of src/a.el,
  unsaved:`.
- The text is copied when you ask, so later edits do not change the
  question. A selection longer than `pichat-subagent-max-selection` is
  refused.
- The run works in the buffer's project with the tools and prompt of
  `pichat-subagent-preset`. That preset may offer only the built-in `read`,
  `grep`, `find` and `ls` tools. Any other tool is refused before anything
  starts, and the message names it: `edit`, `write`, `bash`, Pi's default
  tools, and extension, Emacs-defined or MCP tools, which PiChat cannot
  prove read-only. The run uses the preset's model, else
  `pichat-default-model`, and asks for a model only when neither is set.
- Runs lists it as **Ask · QUESTION**. When it ends, the echo area says
  whether the answer is ready, failed or needs inspection.
  `M-x pichat-subagent-open-answer` opens the report of the latest
  question; with `C-u`, choose among the questions of this Emacs session.
  In the report, `w` copies the answer and **Actions → Continue in chat**
  continues the conversation.

A chat's agent can ask the same way with the **Questions** tools, while
you keep talking to it, or wait for the answer as a second opinion in its
current reply; see [Questions tools](./emacs-tools.md#questions-tools).

### Reviewing changes

`M-x pichat-subagent-review` asks a question about the changes in the
buffer's jj or Git repository, such as “Look for missing tests”. Choose
what to share:

- **working change** (`w`): in jj, the working-copy change `@` against
  its parent; in Git, your uncommitted edits, staged or not, against
  `HEAD`. Untracked Git files are left out and counted.
- **since trunk** (`s`): everything since the fork point with trunk,
  the working change included. In jj, trunk is jj's `trunk()`; in Git,
  `origin/HEAD`, else a local `main`, `master` or `trunk`. Without one,
  nothing starts; no other base is used instead.

With `C-u`, choose files among the changed ones. The question prompt
names the base, its commits and the changed files, as in `Ask about the
jj working change kxqzlmnp (commit 3f2a…), 2 files: calc.el, test.el`;
a long list ends with a count of the rest. `RET` alone asks for a
review.

- The diff has files as saved. The prompt counts open buffers with
  unsaved edits; save them first to include those edits.
- jj records every new file that no ignore file covers, so Emacs
  auto-save and lock files (`#calc.el#`, `.#calc.el`) can be part of the
  working change and appear among its files. Ignore them in jj, or
  choose files with `C-u`.

- The diff is taken when you choose, before the question is queued. The
  run gets it in its instructions and works in the repository root, where
  it reads files as they are when it runs, which may be after later
  edits. The instructions tell it that the diff is what you asked about.
- An empty diff, binary data, text that is not UTF-8 and a diff longer
  than `pichat-changes-max-diff` are refused before anything starts.
  Binary files appear by name only. Remote projects are not supported.
- Runs list it as **Review · QUESTION**. `M-x pichat-subagent-view-diff`
  shows the diff the run got in `diff-mode`, for the latest review, or
  in Jobs for the run at point; with `C-u`, choose a run. Compare it with
  the diff you see.
- **Repeat** sends the same diff again, except for compared runs whose
  workspace is gone (see [Comparing answers](#comparing-answers)). To
  review newer changes, run `pichat-subagent-review` again.

### Comparing answers

`M-x pichat-subagent-compare` asks several questions about the same
input at once, each in a job run of its own, so you can compare
independent answers, such as one review for correctness and one for
design.

- With an active region, the questions share the selected text.
  Otherwise choose **working change** (`w`) or **since trunk** (`s`), as
  in [Reviewing changes](#reviewing-changes), or **project** (`p`), which
  shares nothing. With `C-u`, choose files among the changed ones.
- Type one question per prompt, up to four. After the second, `RET`
  alone starts them.
- The input is taken once, before anything is queued, and every
  question gets the same.
- With jj changes, each question works in a jj workspace of its own
  under `pichat-subagent-workspace-directory`, with the files the diff
  leads to. None of them sees your later edits or another's work. Your
  checkout keeps its files and its working-copy change: a workspace is a
  new change on the same parents, not a child of yours. The echo area
  names the commit and the workspaces; `jj workspace list` shows them
  as `pichat-…`.
- Questions about selected text or the project need no checkout and get
  none. In Git, questions about changes share your live working tree,
  and the echo area says so.
- Jobs runs as many at once as `pichat-jobs-max-concurrency` allows; the
  others wait in Runs. Cancel one there and the others go on.
- The echo area says when each ends, then `Comparison ended, 1 of 2
  answers ready`. `M-x pichat-subagent-show-answers` shows the reports
  of the latest comparison side by side, each in a window of its own
  with the display category `pichat-report`; the report of a question
  without an answer says why. With `C-u`, choose two runs. `q` leaves
  each.
- When a run has finished, its workspace is removed if it holds only the
  files it was made with. A workspace whose files changed, or whose run
  needs inspection or was deleted, stays, and the echo area names it and
  its directory, as in `Workspace pichat-1a2b3c4d kept: DIR (REASON)`.
  Workspaces of questions unfinished when Emacs exits stay as well;
  `jj workspace list` shows them all, and the run's report in Jobs names
  its workspace.
- `M-x pichat-subagent-remove-workspace` removes a kept workspace, for
  the run at point in Jobs, else one you choose, also after a restart.
  It first names any edits in it and then needs `yes`. A run that has not
  finished, or may still be working, keeps its workspace. Without the
  command, run `jj abandon NAME@` in your checkout to drop its commit,
  described `PiChat review workspace`, then `jj workspace forget NAME`,
  and delete its directory last. `jj workspace forget` alone would leave
  that commit in `jj log`.
- **Repeat**, **Continue work** and **Continue in chat** of a compared
  run whose workspace is gone are refused: the run's instructions name
  that workspace and its commit. Run `pichat-subagent-compare` again
  instead.

A chat's agent compares the same way with `pichat_subagent_compare`; see
[Questions tools](./emacs-tools.md#questions-tools).

### Trying changes

`M-x pichat-subagent-try` has agents change files for you, such as a
minimal fix and a refactor side by side, each in a jj workspace of its
own, while you keep editing your checkout.

- Type one task per prompt, up to four. After the first, `RET` alone
  starts them. The first prompt names your working change, as in
  `Try in workspaces of the jj working change kxqzlmnp (commit 3f2a…);
  task 1:`. With an active region, each try also gets the selected text.
- Each task runs in a job run of its own, **Try · TASK** in Runs, with
  the tools and model of `pichat-subagent-try-preset`, which may edit
  files and run commands. It works in a new jj workspace under
  `pichat-subagent-workspace-directory` with the files of your working
  change as saved when you start: save first to include unsaved edits.
  Your checkout and working change are never edited, and in Git nothing
  starts.
- A workspace keeps a try's files apart from yours, not its permissions:
  a try that runs commands can reach every file you can. Its instructions
  tell it to edit only its workspace and to leave jj alone.
- The echo area names the workspaces, says when each try ends, and keeps
  a try's workspace when it changed files, as in `Workspace
  pichat-1a2b3c4d kept: DIR (fix.el changed)`. A try that changed
  nothing has its workspace removed. A try that may still be working
  keeps it as well.

Look at a try with ordinary Emacs commands. Each command acts on the run
at point in Jobs or its report, else asks which run, among those whose
workspace is left, also after a restart.

- `M-x pichat-subagent-visit-workspace` opens the workspace in Dired,
  where file, project and version control commands work on its files.
- `M-x pichat-subagent-workspace-diff` shows the try's changes in
  `diff-mode`, against the files it started with. Its directory is the
  workspace, so diff commands visit the try's files. Its report in Jobs
  has the try's own summary.
- `M-x pichat-subagent-take-changes` brings a finished try's changes
  into your working change. First it shows them in `diff-mode` as jj
  merges them with your working change, and the prompt names the files
  that would hold conflicts and those you changed since the try started.
  On `y`, jj squashes them into your working change, which keeps its
  description; your own edits stay, and conflicts appear in the files as
  jj conflict markers. Buffers visiting those files are reverted unless
  they have unsaved edits. With `C-u`, choose files. The workspace keeps its
  changes, so the other tries stay available to compare.
- `M-x pichat-subagent-remove-workspace` removes a try's workspace when
  you are done. It names changes you have not taken and needs `yes` for
  those; `jj op log` still lists the abandoned commits. Nothing is
  removed, taken, landed or pushed otherwise.

A chat's agent tries changes the same way with `pichat_subagent_try`;
see [Questions tools](./emacs-tools.md#questions-tools).

To keep a run that you started once, use **Save as job…** in its report.
Give the job a run input prompt (`u`) if each run should ask for new input.

### Runs at once

**Runs at once** (`c`) says which runs of a saved job may overlap:

- **One per job** (the default): one unfinished run of the job at a time.
  **Run job** is refused while one exists.
- **One per workspace**: one run at a time in each jj workspace, shared by
  every job with this setting. **Run job** asks which jj workspace of the
  job's repository to use, offering the job's own first and naming the run
  that holds each busy one. The run works in the same subdirectory there.
  The job's workspace must be a local jj workspace.
- **Independent**: runs overlap, for example read-only research. This is
  not a sandbox: runs that change files can still conflict.

Every run still counts against the run limit and the queue. A run that
waits for its workspace shows **Waiting: workspace busy**; work queued later
for other workspaces starts past it, and requests for one workspace start in
the order they were made. Jobs knows the workspace from jj's own files, so a
symlink or a subdirectory names the same workspace, and the same workspace
name in another repository does not. A workspace the repository no longer
lists (after `jj workspace forget`), a copy, or one whose repository is on
another machine is refused. If the job's subdirectory in the workspace you
chose leads out of it, for example through a symlink, nothing is queued.
Before a run starts, Jobs checks its workspace again; if it changed, was
forgotten or was created again at the same path, the run fails with the
reason instead of starting elsewhere.

Jobs coordinates only runs in its own store: other processes, chats and
other Emacs sessions can still use the workspace. Changing the setting
never lets a new run overlap one started under the old setting. Repeat and
Continue work keep the run's setting and workspace. A run that is running
or uncertain keeps its workspace directory, even if the workspace is renamed
or created again there meanwhile; an uncertain run keeps it until you
release it.

### Runs on tasks

A **task adapter** in your configuration can make each run of a job work
on one task the adapter knows, such as one plan task, in that task's own
jj workspace (see [Plan work](./job-automation.md#plan-work)). Such a job
shows **Runs at once: One per task workspace**; Jobs cannot change it and
its job file stays as it is.

- **Run job** asks the adapter for the task (for plans: the plan, then one
  of its tasks) instead of plain run input. The adapter checks the task
  and names its workspace; the run itself keeps the job's directory.
- Each run reserves its task's workspace for its run chain. The after-run
  job the adapter names (for example a reviewer) and the corrections it
  asks for go before other waiting runs. Every other run for that
  workspace, also of jobs with **One per workspace**, shows **Waiting:
  workspace busy** until the chain is done. Runs on other tasks overlap,
  within the run limit.
- Runs in the same chain also take turns. Only the after-run job started
  by an uncertain run can report on it before you release that run.
  Repeating an earlier review waits like any other new run.
- Starting a task that already has a queued or running run starts nothing
  and opens that run's report. Its review asking for corrections is not
  such a duplicate.
- Before a run starts, Jobs asks the adapter again and checks the
  workspace. If either changed, the run fails with the reason and its
  after-run job still reports.
- **Repeat** and **Continue work** check the task again and take their
  turn like a new run.
- The run's report is headed by the task's label and shows its workspace.

A saved job with several unfinished runs does not stand for one of them:
`b` and the run chain on its row ask you to choose the run in Runs.

### Run input

A job can ask for input each time it runs, such as "Plan and scope" (field
`u`). **Run job** then reads the input and adds it to the prompt under
"Run input". Repeat and Continue work reuse it. A job with a run input
prompt cannot be scheduled. Input is text, not permission.

## The Jobs list

`M-x pichat-jobs` opens the list in one of two views. `TAB` or `S-TAB`
switches between them:

- **Runs** lists every job run: what needs you first, then running runs,
  then waiting ones in queue order, then all others, newest first.
  Sorting by a column replaces this order until you switch views. Jobs
  opens here.
- **Jobs** lists saved jobs with their latest run.

Jobs reopens in the view you chose last. `pichat-jobs-initial-view` sets
the view for the first time. Switching views drops the filters and the
deletion flags; the selection stays.

The tab line above the column headings stays in place while you scroll.
It names both views, the active one in brackets, then the filter, then
the totals:

```text
[Runs]  Jobs                             42 runs · 2 need attention
[Runs]  Jobs  Job: Plan worker     8 of 42 runs · 1 needs attention
Runs  [Jobs]          12 jobs · 4 scheduled · 2 runs need attention
```

- In Runs, the totals count every run and those that need attention.
- Under a filter they count what it shows: **Job:** (`h` in Jobs) and
  **Needs attention** (`f`) give the shown runs of all runs, **Chain:**
  (`h` in a run chain report) the chain's runs. Attention counts only the
  runs that the job or chain filter covers.
- In Jobs, the totals count saved jobs, those with an enabled schedule
  and the runs that need attention.
- In a narrow window, totals shorten, as in `8/42 · ! 1`, then give way,
  the last first. A long filter is shortened; hovering shows it whole.

**Actions → Clear filters** returns to all runs. The list keeps its own
tab line when `global-tab-line-mode` is on, and other buffers keep your
tab-line settings.

| Key   | Does                                         |
|-------|----------------------------------------------|
| `RET` | open the report                              |
| `C-o` | toggle a preview of the report               |
| `j`   | open another run's report by completion      |
| `b`   | go to what the run waits for or its question |
| `l`   | open the run's run chain                     |
| `+`   | write a new job                              |
| `r`   | run the job                                  |
| `e`   | edit the job                                 |
| `k`   | cancel the run, after confirmation           |
| `h`   | show the job's runs                          |
| `i`   | list authored job files                      |
| `a`   | open Actions for the row                     |
| `f`   | show only runs that need attention now       |
| `m`   | select the run                               |
| `w`   | copy the selected runs' answers              |
| `d`   | flag the run's run chain for deletion        |
| `x`   | delete the flagged runs, after confirmation  |
| `u`   | remove the run's mark and flag               |
| `U`   | remove every mark and flag                   |
| `g`   | redraw                                       |
| `q`   | quit the list window                         |

Under Evil Normal state the same commands are on `g` keys: `g x` runs, `g e`
edits, `g b`, `g l`, `g h`, `g a`, `g f`, `g j`, `g k`, `g c` new, `g y`
copies answers, `g r` redraws and `z v` previews. `m`, `d`, `u`, `U` and `x`
stay as they are.

The mode line names the buffer and shows `Idle` or the active runs and the
run limit, then the queued, selected and flagged runs when there are any.
The selected count includes runs the list does not show. A narrow window
shows short forms, such as `1/3  Q:1  *:2  D:1`; hovering explains them.

Results use faces for success, failure, attention and cancellation; a `·`
after a run's name marks a run without a saved job. A run started with a
task label (see `label` in [Emacs tools](./emacs-tools.md)) shows the label
instead of the job name. Run input never appears in the list.

### What needs attention

A status starting with `!` needs you now:

- **Needs input**: the run asks a question in its chat. `b` opens the chat;
  the list keeps its row.
- **Needs inspection**: see [Uncertain runs](#uncertain-runs).
- **Failed**, **Needs review**, or a follow-up that did not start, while it
  is recent (`pichat-jobs-recent-days`) and you have not retried it with
  Repeat or Continue work. Older or retried ones stay in Runs without `!`.
  Other runs of the same job, for example the same worker on another plan,
  never clear it: each run's problem stays until you retry that run or it
  is no longer recent.

Under `f`, the run at point and listed runs that are selected or flagged
stay listed after they stop needing you, for example once you answer a
question, until you change the view or filter. They lose their `!` and
leave the count. A refresh never adds selected or flagged runs the filter
hid; they stay selected or flagged.

A waiting run says why: **Waiting: run limit** when every slot is taken,
**Waiting: same job** when an earlier run of its job goes first, **Waiting:
workspace busy** when another run holds or waits earlier for its workspace,
or a run chain keeps it (see [Runs at once](#runs-at-once) and
[Runs on tasks](#runs-on-tasks)). `b` moves to that run, or to the first
active run for the run limit, and says what it waits for. When the list does
not show that run, `b` opens its report. Its report names the workspace and
links to the run it waits for; **Cancel run…** cancels only the waiting run.

### Selecting runs

As in Dired, marks select and flags delete. `m` selects the job run at
point, and only that run, not its run chain; the list shows `*`. The
selection stays while Emacs runs: in every view, in reports, after a
refresh and when a filter hides the row. It never starts or deletes
anything.

- `w` copies the answers of the selected runs, or of the run at point when
  none is selected, each under a heading with the run's label and ID, in
  the order you selected them. Runs without a captured answer are left out
  and counted. **Actions → Copy N selected answers** does the same.
- In a run report, `m` selects the run and `u` deselects it; **Actions →
  Select** or **Deselect** too. In a run chain report, `m` and `u` act on
  the run at point.
- `j` opens any run's report by completion, from the list, a report or
  `M-x pichat-jobs-open-run`. `M-x pichat-jobs-open-job` does the same for
  saved jobs. Candidates show the label and the ID, so runs with the same
  label stay apart.
- From any buffer, `M-x pichat-jobs-mark`, `pichat-jobs-unmark`,
  `pichat-jobs-copy-answers` and `pichat-jobs-cancel` read a run by
  completion when there is none at point; copying uses the selection first.
- `u` removes the mark and the flag of the run at point, `U` removes every
  mark and the list's flags.

### Deleting

- `M-x pichat-jobs-delete` deletes the job at point after confirmation. Its
  runs stay. A job with unfinished runs cannot be deleted.
- `M-x pichat-jobs-delete-run`, or **Actions → Delete run…**, deletes one
  finished run. A run that other runs refer to is deleted with its whole run
  chain: **Actions → Delete chain…**.
- In Runs, `d` flags the run at point with its whole run chain
  for deletion; the list shows `D`, also over a selected run. `x` deletes
  the flagged runs, and only those, after one confirmation, which counts
  flagged runs a filter hides. Selected runs that are not flagged stay
  selected. Flags end when you change the view. **Actions → Flag old
  runs…** (`M-x pichat-jobs-flag-old-runs`) flags completed runs older
  than N days; with `C-u`, every finished run.
- After deleting, PiChat offers to remove run records' evidence files that
  nothing refers to any more. `M-x pichat-jobs-collect-evidence` does that
  later.

Deleting never removes saved session files or chats, and nothing is deleted
automatically. Sessions of deleted runs stay hidden from saved-session
browsing.

## Reports

A report's header line names the job, or a run's task label and then its
job's name. When the window is too narrow for it, the header line is cut
off, and hovering over it shows the whole title.

A run report starts with a heading, then the **Answer**, then two folds,
**Instructions** and **Execution details**. A job report shows the
instructions, the latest run, the schedule and the workspace.

```text
Completed · ACCEPT                       Dec 12, 23:07 MST
5m 42s · claude-opus-5-5                 Run 2 of 2
Workspace  ~/work/pichat-job-context/
```

The heading shows only what the run recorded:

- The status: whether the run completed, failed, was cancelled, needs
  inspection or is still waiting or running, with the local time of that
  state. **Completed** means the run ended normally, not that its work
  was accepted.
- A task reviewer's verdict, **ACCEPT**, **CHANGES** or **STOP**, after the
  status, once the reviewer has completed. A completed task reviewer that
  reported none shows **Verdict not reported**: read the **Answer**, do
  not assume acceptance. Jobs never reads a verdict from the answer.
- How long the run took from start to finish, without its time in the
  queue, and the model it ran with.
- For a run in a run chain, its place, such as **Run 2 of 2**, which opens
  the run chain (see [Following a run chain](#following-a-run-chain)).
- For a run on a task, the task's workspace.

Below it, only when they apply:

- **Latest:** the run chain's latest run, on an earlier run's report.
- **Started:** each run this run started with `pichat_job_run_now`, with
  its round. **Run input it gave** unfolds the input it passed, such as a
  reviewer's findings. The run this after-run job followed is **Actions →
  Triggered by**.
- An after-run job that did not start, and for an uncertain run what holds
  its slot and what to check (see [Uncertain runs](#uncertain-runs)).
- **Previous run context is partial or unavailable** when the stop event
  this run received was incomplete; **Execution details** say what is
  missing. A Continue work whose earlier conversation was cut says so too.

Below the **Answer**, the folds open and close independently with `TAB`
or `RET` on their line, and stay as they are when the report refreshes:

- **Instructions**: the job's instructions, the run input and the
  additional instructions of Continue work. Long text shows its first
  lines; `TAB` or `RET` on it shows the rest.
- **Execution details**: what started the run, linking the run it came
  from (**After run**, **Repeat of**, **Continue work of** or **Requested
  by**), the stop event a Repeat or Continue work kept from the earlier run,
  the chat notification, the after-run job, then the preset, target and
  directory, and the run's times. Times on another day than the heading's
  keep their date and zone.

```text
▾ Execution details

  Trigger      After run · Plan loop: worker
  Preset       plan-reviewer
  Target       local
  Directory    ~/project/

  Queued       23:01:35
  Started      23:01:36
  Finished     23:07:18
```

IDs, tool lists, the provider of the model and how runs take turns are in
**Actions → Inspect raw settings…**; what PiChat recorded about the
runtime is in **Actions → Diagnostics**.

`TAB` and `S-TAB` move between links and buttons; `RET` follows one. A few
buttons offer the next step and do exactly what the Actions entry of the
same name does, with the same questions: **View chat** for a run waiting
for input, **Continue work…** for a failed, cancelled or released run,
**Save as job…** for a finished run that is not a saved job's, and the
inspection steps of an uncertain run. A button the run no longer
supports redraws the report instead. Showing a result never starts work.

Every command is in **Actions**: `a`, or `g a` in Evil Normal state. Its
heading names the run's label, result, any verdict and the start of its
ID, which tells runs with the same label apart. On a narrow frame the ID
stays: the label is shortened first, and a missing verdict then reads
**No verdict**. Press `C-g` to leave the menu without closing
the report.

| Action                    | Does                                 |
|---------------------------|--------------------------------------|
| **Run job**               | start another run of the job         |
| **Edit…**                 | edit; `RET` saves, `C-g` discards    |
| **Set schedule…**         | see Job automation                   |
| **Repeat…**               | run again with the original settings |
| **Continue work…**        | continue a failed or stopped run     |
| **Continue in chat**      | open the conversation in a runtime   |
| **Save as job…**          | save a one-off run as a job          |
| **Preview conversation**  | read the captured conversation       |
| **View chat**             | show the run's chat while it runs    |
| **Cancel run…**           | cancel a queued or running run       |
| **Release reservation…**  | resolve an uncertain run (`R`)       |
| **Inspect raw settings…** | show the full record                 |
| **Diagnostics**           | show the runtime report              |

Actions also lists related runs that exist: previous run, triggering run,
requesting run, after-run run, blocking run and the run chain. In reports,
`w` (Evil `g y`) copies the answer's Markdown, `l` (Evil `g l`) opens the
run chain, `m` and `u` (Evil `g m`, `g u`) select and deselect the run, `j`
(Evil `g j`) opens another run, `k` (Evil `g k`) cancels the run and `g`
(Evil `g r`) refreshes.

- **Repeat** may repeat file changes and other effects of the first run.
- **Repeat**, **Continue work** and **Continue in chat** need the run's
  local directory; once it is removed they are refused and name it.
- **Preview conversation** shows the conversation as it was when the run
  ended, without starting Pi.
- **Continue in chat** starts an ordinary runtime with the run's preset and
  tools and loads its saved session, so new messages extend that file. It
  does not change the report. If the run's own stopped runtime still hosts
  the session, PiChat asks to stop it first.

### Following a run chain

A run that belongs to a run chain (see
[Job automation](./job-automation.md#run-chains-and-rounds)) shows its place
in its report's heading, for example **Run 3 of 4 · round 2**, and links to
the chain's latest run when that is another one. That place, `l` in a
report or on a list row, and **Actions → Run chain** open the run chain
report:

- how many runs, the latest round, when the chain started and, once it
  ended, how long it took;
- **Now:** the runs that have not finished, or **Ended:** and the last run;
- every run in the order it started, with its status, how long it ran, the
  run it followed (after-run job, requested by, Repeat or Continue work)
  and its round when there is more than one, and an after-run job that did
  not start.

`RET` on a run opens its report, and `q` there comes back to the same run;
`n` and `p` move between runs. Quitting the chain leaves the Jobs list as it
was, with its row, view and filters. `h` (Evil `g h`) instead shows the
chain's runs in Runs until you switch views.

In a chat that started run chains with `pichat_job_run_now`, **Actions →
Job run chain** (`M-x pichat-jobs-chat-chain`) opens them, asking which one
when there are several. In a job run's own chat it opens that run's chain.
Chains started from a chat are remembered while Emacs runs and the chat
keeps its Pi session.

### Continue work

**Continue work…** on a failed, cancelled or released run opens the composer
with the original settings. You can change the model and add guidance, but
not the workspace or target. The new run gets the original instructions and
up to 32,000 characters of the previous run's conversation, and is told to
inspect the current state before acting. That context can include sensitive
tool output and is sent to the chosen model.

## How a run executes

- A run starts its own runtime and Pi session; it does not take over your
  current chat or change the preferred runtime.
- It uses the settings captured when the job was saved or edited, including
  the preset's prompts, tools and extensions. Your environment, credentials
  and installed extension code are live, not frozen.
- The run's chat accepts answers to extension prompts, but not new messages.
  A run waiting for your input shows **Needs input** and keeps its slot.
- A run is finished only after Pi settles and PiChat has saved its answer.
  It then stops its runtime. A run that **Completed** also forgets the
  runtime and kills its chat, unless the chat is shown in a window or
  `pichat-jobs-forget-completed-runtimes` is nil. Failed and cancelled runs
  keep theirs.

### Limits

- `pichat-jobs-max-concurrency` limits how many runs execute at once;
  `pichat-jobs-queue-limit` limits how many wait.
- **Runs at once** decides how runs of one job, and runs in one jj
  workspace, take turns; see [Runs at once](#runs-at-once) and
  [Runs on tasks](#runs-on-tasks). Otherwise directories are not locked:
  two jobs in one directory can conflict.
- Jobs are not available with complete command wrappers or ephemeral
  sessions, and an explicit target never falls back to local.

### Uncertain runs

When PiChat cannot tell whether a run's work has stopped, for example after
cancelling a running turn, losing the process or failing to save the answer,
the run shows **Needs inspection**. It keeps its slot and blocks its job,
or for a run on a task, that task's workspace.
Its report shows how many slots are in use, which waiting runs it blocks,
and what to check: its conversation (**View chat** or **Preview
conversation**), what PiChat recorded (**Diagnostics**) and its workspace.
For SSH runs, **Recheck remote Pi exit** checks whether Pi has exited.
Then use **Actions → Release reservation…** with a note. Releasing records
your acknowledgement; it does not stop tools or retry.

## Authored job files

You can import a project or global JSON definition into a saved job. See
[the job-authoring skill](../skills/pichat-jobs/SKILL.md) for file locations,
schema, examples and how to name an after-run job.

`M-x pichat-job-definitions` (Jobs `i`) lists the files. On a file, `RET`
opens a menu: `i` **Review** shows what importing would create or change,
and `s` **Save** imports it. In a reviewed menu, `r` **Use current
settings** stages settings from the current preset and target; you still
have to save. `d` inspects, `o` opens the file from the initial menu, and
`C-g` leaves without saving. In the list, `g` rediscovers and `D` (Evil
`g D`) shows file problems.

Global jobs run in a local project, not the folder you imported from.
Jobs asks for the project. `M-x pichat-jobs-run-in-project` uses the
current buffer's project. A chat uses its own project; the model cannot
choose a directory. For old fixed-directory global definitions, remove
`directory` before reimporting.

Use **Edit…** to change a saved global job for all projects. The workspace
stays **Selected project** and the target stays local. **After this run**
offers other global jobs from the same agent directory. Saving changes
neither the JSON file nor existing runs.

The global `jobs/` directory can link to a local directory. Review shows
its resolved file. If you change the link target, rediscover and review again.

Importing never runs a job or enables a schedule. Reimporting over edits
made in Emacs asks first; edits made in Emacs do not write back to JSON.
Moving a file keeps its identity within the same scope; deleting it never
deletes the saved job. Reimport leaves existing run records and evidence
intact. Project files are untrusted data.

PiChat gives its runtimes a `pichat-jobs` skill so the agent can write these
files; it cannot import or run them. `--no-skills` turns that off.

## Storage

Job records live in `pichat-jobs-file`, and each run's evidence (answer and
conversation) in `<pichat-jobs-file>.evidence/`. Both are private to you and
may contain sensitive prompts and tool output. Use one Emacs per file;
PiChat refuses to overwrite a file changed by another. Back up the evidence
directory together with the records.

Opening Jobs after an Emacs restart cancels queued runs and pending
continuations, and marks runs that may have been running as uncertain.
Nothing is replayed. Control requests time out after
`pichat-jobs-control-timeout` seconds; model work has no timeout.
