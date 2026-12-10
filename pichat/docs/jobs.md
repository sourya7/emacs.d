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
`u`, at most 200 characters). **Run job** then reads the input (at most 4,000
characters) and adds it to the prompt under "Run input". Repeat and Continue
work reuse it. A job with a run input prompt cannot be scheduled. The input
is text, not permission: it grants nothing the instructions and tools do not.

## The Jobs list

`M-x pichat-jobs` shows saved jobs; `TAB` switches to the history of runs.

| Key   | Does                                     |
|-------|------------------------------------------|
| `RET` | open the report                          |
| `C-o` | toggle a preview of the report           |
| `+`   | write a new job                          |
| `r`   | run the job                              |
| `e`   | edit the job                             |
| `h`   | show the job's runs                      |
| `i`   | list authored job files                  |
| `a`   | open Actions for the row                 |
| `f`   | show only rows that need input or review |
| `g`   | redraw                                   |
| `q`   | quit the list window                     |

Under Evil Normal state the same commands are on `g` keys: `g x` runs, `g e`
edits, `g h`, `g a`, `g f`, `g c` new, `g r` redraws and `z v` previews.

The mode line shows active and maximum runs, the number needing attention and
any filter. Results use faces for success, failure, attention and
cancellation; a `·` after a run's name marks a run without a saved job.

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

- At most `pichat-jobs-max-concurrency` (3) runs execute at once, and
  `pichat-jobs-queue-limit` (20) wait.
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

A job can be written as a JSON file and imported:

- project: `<project>/.pi/jobs/*.json`;
- global: `~/.pi/agent/jobs/*.json` (honours `PI_CODING_AGENT_DIR`).

```json
{
  "version": 1,
  "id": "dependency-review",
  "title": "Review dependencies",
  "instructions": "Inspect dependencies and report risks. Do not change files.",
  "model": "provider/model-id",
  "preset": "review",
  "target": {"name": "local"}
}
```

- Required: `version` (1), `id` (lowercase kebab-case), `title`,
  `instructions`, `model` (`provider/model`) and `preset` (a named preset,
  not `default`).
- Optional: `directory` (project files default to the project root; global
  files need an absolute path), `target` (default local), `input` (a run
  input prompt) and `after_job`, such as
  `{"scope": "global", "id": "plan-reviewer"}`, which must name an imported
  job in the same scope.
- Files must be local to Emacs. Use a non-JSON suffix, such as
  `.json.example`, to keep a file out of discovery.

`M-x pichat-job-definitions` (Jobs `i`) lists the files. On a file, `RET`
opens a menu: `i` **Review** shows what importing would create or change,
and `s` **Save** imports it. `r` **Use current settings** takes fresh
settings from the current preset and target. `d` inspects, `o` opens the
file, `g` rediscovers, and `D` shows file problems.

Importing never runs a job or enables a schedule. Reimporting over edits made
in Emacs asks first. Moving a file keeps its identity within the same scope;
deleting it never deletes the saved job. Project files are untrusted data.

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
`pichat-jobs-control-timeout` seconds (30); model work has no timeout.
