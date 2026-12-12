# Jobs

A job is reusable instructions plus captured execution settings: workspace,
preset, tools, model and target. Each time it runs, a **job run** starts a
fresh independent runtime, sends the instructions and records the answer.
After-run jobs, review loops and schedules are in
[Job automation](./job-automation.md). Terms follow
[GLOSSARY.md](../GLOSSARY.md).

## Writing a job

`M-x pichat-job-new` opens the job composer. It starts nothing until you
choose to.

| Key | Field            | Key | Field             |
|-----|------------------|-----|-------------------|
| `n` | Name             | `p` | Preset            |
| `i` | Instructions     | `m` | Model             |
| `d` | Workspace        | `x` | Tools             |
| `a` | After this run   | `t` | Target            |
| `u` | Run input prompt | `v` | View all settings |

Then:

- `r` **Run once** runs it without saving a job;
- `s` **Save job** saves it (it needs a name) and opens its report;
- `C-g` discards the draft.

In the settings review and authored import inspector, `t` returns to the
menu; `q` quits the window without reopening the menu.

Instructions open in an editor where `C-c C-c` applies and `C-c C-k`
cancels. Choose a model if none is configured. Changing the preset asks
before resetting the chosen tools.

Starting a job from a chat does not use that chat's runtime, draft or images.

### Run input

A job can ask for input each time it runs, such as "Plan and scope" (field
`u`). **Run job** then reads the input and adds it to the prompt under
"Run input". Repeat and Continue work reuse it. A job with a run input
prompt cannot be scheduled. Input is text, not permission.

## The Jobs list

`M-x pichat-jobs` opens the list in one of three views. `TAB` shows the
next one and `S-TAB` the previous one:

- **Current** lists what needs you first, then running runs, then waiting
  ones in queue order, then up to 10 recent results. A selected or marked
  row stays while its run exists, even past that limit. Jobs opens here.
- **Runs** lists every job run, newest first.
- **Jobs** lists saved jobs with their latest run.

Jobs reopens in the view you chose last. `pichat-jobs-initial-view` sets
the view for the first time.

| Key   | Does                                         |
|-------|----------------------------------------------|
| `RET` | open the report                              |
| `C-o` | toggle a preview of the report               |
| `b`   | go to what the run waits for or its question |
| `+`   | write a new job                              |
| `r`   | run the job                                  |
| `e`   | edit the job                                 |
| `h`   | show the job's runs                          |
| `i`   | list authored job files                      |
| `a`   | open Actions for the row                     |
| `f`   | show only runs that need attention now       |
| `g`   | redraw                                       |
| `q`   | quit the list window                         |

Under Evil Normal state the same commands are on `g` keys: `g x` runs, `g e`
edits, `g b`, `g h`, `g a`, `g f`, `g c` new, `g r` redraws and `z v`
previews.

The mode line names the view and the next one, and shows the number needing
attention, active and maximum runs and any filter. Results use faces for
success, failure, attention and cancellation; a `·` after a run's name
marks a run without a saved job. A run started with a task label (see
`label` in [Emacs tools](./emacs-tools.md)) shows the label instead of the
job name. Run input never appears in the list.

### What needs attention

A status starting with `!` needs you now:

- **Needs input**: the run asks a question in its chat. `b` opens the chat;
  the list keeps its row.
- **Needs inspection**: see [Uncertain runs](#uncertain-runs).
- **Failed**, **Needs review**, or a follow-up that did not start, while it
  is recent (`pichat-jobs-recent-days`) and no later run of the same job, no
  Repeat and no Continue work replaced it. Older or replaced ones stay in
  Runs without `!`.

Under `f`, a selected or marked run stays listed after it stops needing
you, for example once you answer its question, until you change the view
or filter. It loses its `!` and leaves the count.

A waiting run says why: **Waiting: run limit** when every slot is taken,
**Waiting: same job** when an earlier run of its job goes first. `b` moves to
that run, or to the first active run for the run limit, and says what it
waits for. When the list does not show that run, `b` opens its report.

### Deleting

- `M-x pichat-jobs-delete` deletes the selected job after confirmation. Its
  runs stay. A job with unfinished runs cannot be deleted.
- `M-x pichat-jobs-delete-run`, or **Actions → Delete run…**, deletes one
  finished run. A run that other runs refer to is deleted with its whole run
  chain: **Actions → Delete chain…**.
- In Runs, `m` (or `d`, as in Dired) marks a run with its chain for
  deletion, `u` unmarks, `U` unmarks all and `x` deletes the marked runs
  after one confirmation. The same keys work in Evil Normal state.
  **Actions → Mark old runs…** (`M-x pichat-jobs-mark-old-runs`) marks
  completed runs older than N days; with `C-u`, every finished run.
- After deleting, PiChat offers to remove run records' evidence files that
  nothing refers to any more. `M-x pichat-jobs-collect-evidence` does that
  later.

Deleting never removes saved session files or chats, and nothing is deleted
automatically. Sessions of deleted runs stay hidden from saved-session
browsing.

## Reports

A run report shows the outcome and the rendered answer first. **Details**
expands the instructions, settings, timeline and related runs. A job report
shows the instructions, the latest run, the schedule and the workspace.

Reports have no buttons besides folds and links. Open **Actions** with `a`,
or `g a` in Evil Normal state. Press `C-g` to leave the menu without closing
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
`w` (Evil `g y`) copies the answer's Markdown and `g` (Evil `g r`)
refreshes.

- **Repeat** may repeat file changes and other effects of the first run.
- **Preview conversation** shows the conversation as it was when the run
  ended, without starting Pi.
- **Continue in chat** starts an ordinary runtime with the run's preset and
  tools and loads its saved session, so new messages extend that file. It
  does not change the report. If the run's own stopped runtime still hosts
  the session, PiChat asks to stop it first.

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
- A saved job has at most one unfinished run.
- Workspaces are not locked: two jobs in one directory can conflict. Use
  separate checkouts when that matters.
- Jobs are not available with complete command wrappers or ephemeral
  sessions, and an explicit target never falls back to local.

### Uncertain runs

When PiChat cannot tell whether a run's work has stopped, for example after
cancelling a running turn, losing the process or failing to save the answer,
the run shows **Needs inspection**. It keeps its slot and blocks its job.
Check what it did, then use **Release reservation…** with a note. Releasing
records your acknowledgement; it does not stop tools or retry. For SSH runs,
**Recheck remote Pi exit** checks whether Pi has exited.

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
