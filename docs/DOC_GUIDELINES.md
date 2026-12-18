# Documentation guidelines

Docs here have two readers: an agent orienting itself before a change, and the
user trying to use or fix something. Emacs adds a third channel that the other
two rely on: the help system. `C-h f`, `C-h v`, `C-h k`, `C-h m` and a menu's
help show docstrings, so docstrings are the user documentation for commands and
options. Both readers want the smallest set of claims that is still true. A
sentence nobody will update is worse than no sentence.

## Where a fact belongs

One fact, one place. Pick by reader, not by convenience.

| Location                | Holds                                           | Does not hold                  |
|-------------------------|-------------------------------------------------|--------------------------------|
| `CLAUDE.md`             | agent commands, conventions, boundaries         | feature descriptions           |
| `docs/`                 | repo-wide guidelines, cross-package topics      | one package's details          |
| `<pkg>/README.md`       | purpose, getting started, commands by task      | internals, test lists          |
| `<pkg>/docs/<topic>.md` | one feature's guide, in the overview shape      | internals, test lists          |
| `<pkg>/ARCHITECTURE.md` | modules, dependency direction, sources of truth | mechanism detail, behavior     |
| `<pkg>/GLOSSARY.md`     | terms and their distinctions                    | commands, configuration        |
| `<pkg>/<TOPIC>.md`      | one procedure, guideline or record              | behavior specifications        |
| `;;; Commentary:`       | what the file is for, where it fits             | change notes, missing features |
| docstring               | the contract for callers and users              | how it is implemented          |
| code comment            | why this line is as it is                       | overviews, procedures          |
| test                    | the behavior specification                      | prose explanations             |
| plan                    | future work, decisions, options                 | anything true today            |
| commit message          | evidence, measurements, rejected options        | what a later reader must find  |

If a fact seems to belong in two places, link instead of copying. From code,
name a file, section, command or option, never a line number.

## Document shapes

1. **Overview** (`<pkg>/README.md`). One paragraph on what the package is and
   who it is for, then how to start, then commands grouped by task. Present
   tense, second person. Limits and guarantees the user relies on belong here,
   stated once where the feature is described. A section the user would not
   read before using the feature is documenting the implementation; move it to
   `ARCHITECTURE.md`, to the Commentary of the file that owns it, or drop it.
   Public functions meant for other packages get their own section.
2. **Procedure** (`<TOPIC>.md`). Numbered steps, one action each plus how to
   tell it worked. Copy-pasteable blocks, placeholders in capitals.
3. **Guideline** (`docs/*_GUIDELINES.md`, `pichat/TESTING_GUIDELINES.md`).
   Principles, then rules, then a review checklist. No inventory of
   individual scenarios: tests name themselves.
4. **Glossary.** One bullet per term, grouped by topic: the term in bold,
   then a sentence or two.
5. **Architecture** (`<pkg>/ARCHITECTURE.md`). For agents and contributors:
   one bullet per module or layer, what it owns and what it may depend on,
   where each kind of state lives, and the invariants every change keeps. Mechanism detail stays in the
   Commentary of the file that implements it.
6. **Record** (`PI_COMPATIBILITY.md`, dated logs). Append-only entries, each
   with a date or version. Versions and measurements are allowed, because
   the entry bounds what they claim. Entries are not rewritten later.

A document that wants to be two shapes is split. A README that outgrows a few
screens is split by feature into `<pkg>/docs/<topic>.md` guides, each with
the overview shape, and the README keeps the overview and an index. A guide
that outgrows a few screens per feature is usually holding internals.

## Docstrings

Emacs' conventions apply (Elisp manual, "Documentation Tips"); `checkdoc`
enforces the mechanics. Beyond them:

- **First line is a complete sentence** that stands alone, because
  `apropos`, completion annotations and menus show only that line.
  Functions are imperative: "Open…", "Return…". Predicates say
  "Return non-nil if…", not "Whether…".
- **Name every argument in capitals** and say what it is, not its type alone.
- **Commands describe what the user sees**: what happens, what the prefix
  argument changes, what is asked. Not captures, tokens, generations or
  validation steps.
- **Options say what changes for the user** and what the meaningful values
  are. Do not repeat the default in prose; `C-h v` shows it. One line on why
  the default is what it is, only when it is surprising.
- **Keys come from substitution**, never literal text: `\\[command]` for a
  binding, `\\<map>` to select the map, `\\{map}` in a mode docstring. They
  stay true when bindings or user config change.
- **Internal functions** (`pkg--name`) get one line, more only when the
  contract is not obvious from the name and arguments.
- **Menu prefixes** get a one-line purpose. Detail belongs to the suffix
  commands, whose help the menu shows.

## Vocabulary

- Use the package glossary's terms exactly, and one word per concept. If the
  glossary says "job run", code and docs do not also say "attempt".
- New user-facing terms are proposed to the user, not invented in passing.
- Words that usually signal a problem: *exact, captured, validated,
  deliberately, intentionally, safely, properly, robust, simply, just,
  ensure*. They tend to defend the code instead of informing the reader. Say
  what happens, or what the reader must do.

## Drift rules

Order of preference: a command that shows the answer, then a name the reader
can look up, then a value written out.

- **Never a line number.** Name the file and the function, option or section.
- **No copied defaults or limits.** Name the user option; help shows its value.
- **No counts** that change when something unrelated is added ("12 presets",
  "40 commands"). Drop the number or give the command that prints it.
- **No version numbers** outside records and the code that pins them. A
  minimum version the user must install may appear in a requirements list.
- **No measurements** outside a record; they belong in the commit message.
- **No plans, TODOs or "not yet".** Those live in a plan. "Do not do X, it
  breaks Y" is a constraint and stays.
- **No change history.** No "renamed from", "formerly", "no longer", "the
  former suites were combined". The commit log holds that. Migration advice
  for old configuration goes in the obsolete option's
  `make-obsolete-variable` message, where the user meets it.
- **No test claims** in user docs ("covered by tests on version X"). Tests
  and `PI_COMPATIBILITY.md` hold that.
- **No absent-feature notes** ("there is no adapter for X") unless a reader
  would otherwise waste time looking for it; then state the constraint once.

## Comments in code

- Follow Emacs' comment levels: `;` at end of line, `;;` for code, `;;;` for
  file headers and outline headings.
- Comment the constraint, not the syntax. If a line looks arbitrary and is
  not, say why beside it.
- Mark load-bearing ordering and values where they are set: a hook depth, a
  `let` that must bind before a call, a property another module reads.
- About five lines at most. Longer rationale goes in the Commentary or the
  README, with a one-line pointer.
- No narrative ("we used to", "after debugging"), no commented-out code, no
  restating the function name in prose.
- The drift rules apply to comments too.

## Style

- Wrap Markdown and comments at 80 columns, docstrings at the mode's fill
  column. Code blocks, tables and URLs are not wrapped.
- Docstrings and comments use two spaces after a sentence, as Emacs does;
  Markdown uses one.
- Sentence-case headings, no emoji, bare URLs, present tense, active voice.
- Prose does not join clauses with semicolons. Use two sentences instead.
  Semicolons are fine in code, data, examples and key notation.
- Tables only to compare more than two things on the same axes; narrow and
  padded for monospace.
- Fenced blocks declare a language (`elisp`, `sh`, `text`).
- User-facing messages and errors start with a capital and have no final
  period, per Emacs convention.

## Review checklist

Apply to every doc, docstring or comment change, including an agent's.

1. Is this the one place the fact belongs, in the right shape?
2. Does it copy something code or help already shows (defaults, keys, limits)?
3. Any line numbers, counts, versions, test output or history?
4. Would the user read this before using the feature? If not, is it in the
   right place?
5. Does it use the glossary's terms, one word per concept?
6. Does every docstring's first line stand alone?
7. Is it present tense, with no plans?
8. Is the prose wrapped, and does the document keep to one shape?
9. Does any new sentence join clauses with a semicolon?
