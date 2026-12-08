# CLAUDE.md

Personal GNU Emacs configuration. `init.el` loads `core/package.el`, then
`user/package.el`.

## Layout

- `core/` — machine-independent configuration
- `user/` — personal and work configuration
- `shared/` — snippets, templates, personas, and other assets
- `pichat/` — in-repo Emacs Lisp package
- `.local/` — generated/runtime state; gitignored

## Conventions

- Packages use **elpaca**, with `use-package-always-ensure` enabled.
- Modules are loaded by basename through `my/load-packages`, not with `require`
  or `load`. Register modules in `core/package.el` or `user/package.el`.
- Conditional module entries use `(basename . CONDITION)`.
- Build repository paths with `my/emacs-local-dir`, `my/emacs-shared-dir`, or
  `my/emacs-main-dir`; do not hardcode them.
- Read dependency source from `.local/elpaca/sources/<package>/` instead of
  guessing APIs.
- Use jj (jujutsu) for commits
- Commit messages are a single summary line only: no body or trailers.
- Before committing, review the diff and commit message for secrets and private
  identifiers (usernames, hostnames, personal paths); use generic placeholders
  unless explicitly required and approved.

## Guidelines

Before writing or reviewing Emacs Lisp, docs or comments, read the relevant
guideline in `docs/`: `DOC_GUIDELINES.md`, `UI_GUIDELINES.md`,
`TRANSIENT_GUIDELINES.md` and `COMPOSABILITY_GUIDELINES.md`. They apply to new
work; existing code that departs from them is not a template.

## In-repo packages

Before changing these packages, read their documentation:

- `pichat/README.md` and the feature guides in `pichat/docs/` (usage),
  `pichat/GLOSSARY.md` (terms),
  `pichat/ARCHITECTURE.md` (layers and dependency direction),
  `pichat/TESTING_GUIDELINES.md` (writing tests) and `pichat/TESTING.md`
  (running them)

When discussing or changing PiChat concepts, always consult `pichat/GLOSSARY.md`
and use its precise terms (especially runtime vs. Pi session vs. saved session
file, open vs. switch, and Session History vs. saved-session browsing).
Reference the glossary when explaining specific concepts. The glossary defines
PiChat concepts only; put commands, configuration, and operational detail in
the matching guide in `pichat/docs/`, and internals in `pichat/ARCHITECTURE.md`.
Never edit `pichat/GLOSSARY.md` unless the user explicitly
requests that change: when a change seems warranted (including a definition made
stale by a behavior change), suggest it and wait for the user to ask for it.

## Verification

- `pichat/`: run `pichat/test/run-tests.sh` (`--full` enables RPC integration
  tests).
- Other standalone packages: byte-compile changed files with their package and
  dependency build directories on `load-path`.
- Verify `core/` and `user/` modules in a live Emacs session; isolated
  byte-compilation is unreliable.
- Do not commit generated `*.elc` files.
