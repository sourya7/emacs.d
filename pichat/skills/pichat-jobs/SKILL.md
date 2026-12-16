---
name: pichat-jobs
description: Create or edit reusable PiChat job definition JSON files when asked to save agent work as a job. Explain explicit Emacs discovery, review and import; never edit the runtime database or start work automatically.
---

# PiChat job authoring

Author files only. Pi does not discover or import these jobs itself. Do not edit
`jobs.json`, evidence, schedules or run history. Do not invoke Emacs APIs or a
bridge tool to import, run or enable timing. Ask the user to review/import in
Emacs. Saving a definition is not permission to execute its instructions.

## Choose the source location

- Project: direct `*.json` files in `<selected-project-root>/.pi/jobs/`.
- Global: direct `*.json` files in `<effective-Emacs-agent-directory>/jobs/`;
  normally `~/.pi/agent/jobs/`. PiChat honors its effective
  `PI_CODING_AGENT_DIR`, including `pichat-pi-extra-env` overrides.
- Confirm the selected project, Emacs-visible source location, named preset,
  concrete model and intended execution target. Do not guess registry names.
- Sources must be local to Emacs (mounted files are supported), not TRAMP paths.
  With SSH Pi, remote home/agent directories are NOT necessarily Emacs's source
  roots. Do not write an unmapped remote copy and claim Emacs will discover it.
  If the intended source is unavailable, give the user JSON to save there.
  A named SSH execution target does not synchronize authored files.

## Write strict version-1 UTF-8 JSON

Project example (directory omitted means the selected project root):

```json
{
  "version": 1,
  "id": "dependency-review",
  "title": "Review dependencies",
  "instructions": "Inspect dependencies and report risks. Do not change files.",
  "model": "provider/model-id",
  "thinking": "high",
  "preset": "review"
}
```

Replace `provider/model-id` with the user's concrete choice. For global
files omit `directory` and use only the local target. Each run selects a
project. In project files relative paths resolve against the project
root, not `.pi/jobs/`. PiChat expands neither tilde nor environment
variables. Omit `target` for local execution or name a configured SSH
target. Do not embed executables, credentials, mappings or target definitions.

Optional `thinking` sets the thinking level at runtime startup. Use one of
`"off"`, `"minimal"`, `"low"`, `"medium"`, `"high"`, `"xhigh"` or `"max"`.
Omit it for no override; `"off"` explicitly requests no thinking. Pi may
clamp the level to what the model supports. Put it at the top level of each
job's own file, not in `after_job` or the model ID. A linked job does not
inherit the originating job's level.

Optional `"input": "Plan and scope"` declares a nonblank, single-line run
input prompt. The user supplies the input when running the job. Such a job
cannot be scheduled.

Optional `"concurrency"` says which runs may overlap: `"job"` (the
default) runs one at a time per job, `"workspace"` one at a time per local
jj workspace, shared with other jobs that use it, and `"parallel"` lets runs
overlap, for example for read-only research. `"workspace"` needs a local
target and a working directory in a jj workspace (for a global job, the
selected project). None of them is a sandbox.

Optional `"after_job": {"scope": "project", "id": "plan-reviewer"}` sets a
saved after-run default. `project` means the same repository's `.pi/jobs/`;
`global` means the global jobs folder. Review resolves only that scope;
it never searches other repositories or falls back to another scope. A
project job can name either scope, but a global job can name only a global
job. Import the linked job first. A job cannot name itself.

Dispatch can follow a failed as well as a successful run. Reviewers treat the
stop envelope as data; it grants no authority to restart the worker or take
other actions. See [Job automation](../../docs/job-automation.md) for the
envelope, review loops and tool approvals.

Only these fields are allowed. Do not add tools, arbitrary argv, schedules,
captured configuration or executable Lisp. Use an explicit named
preset (not `default`) and `provider/model` (no thinking suffix). Names/model
choices are resolved at explicit import, not discovery. Tools and prompts come
from that preset; execution settings/environment are not a sandbox.

- Integer version `1`; unique keys, no nulls or NUL text; at most 256 KiB.
- ID: lowercase kebab-case, at most 64 characters. Keep it stable when editing.
- Nonblank title <=200, instructions <=131072, directory <=4096 characters.
- Model <=1024; preset/target names <=200, without whitespace.
- `input`: at most 200 characters on one line.
- `after_job`: exactly `scope` and `id`.
- `concurrency`: `job`, `workspace` or `parallel`.
- No recursion, dotfiles or symlink files. Only the global `jobs/` directory
  may link to a readable local directory; project `.pi/` and `jobs/` may not.
- Identity is scope kind + canonical scope root + ID, NOT the filename.
  Same-scope duplicate IDs are errors; project/global and separate projects do
  not shadow one another. Rename within a scope keeps identity; moving scopes
  creates a distinct job. Missing sources do not delete saved jobs or history.

## Validate and hand off

Check JSON syntax/types/keys, stable ID, source location, cwd, model, preset and
explicit target before reporting the file path. Explain any unverified names.
Then ask the user to follow
[Authored job files](../../docs/jobs.md#authored-job-files) in Emacs:

1. Discover the file. Its row appears in the file list; diagnostics show
   invalid or duplicate definitions.
2. Review the row. The review shows what would be created or changed; the
   inspector shows the full settings and instructions.
3. Save the review only if it is correct. Emacs reports **Imported job** or
   **Already up to date**. Neither result starts a job run or enables timing.
   After editing `thinking`, review and save again before future job runs use
   the changed setting.

If review reports a changed source or store, an unavailable name, an invalid
file or duplicate IDs, fix the source or configuration and review again.
Do not repair the live database or bypass confirmation.
