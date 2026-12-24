# CLAUDE.md

Personal GNU Emacs configuration. `init.el` loads `core/package.el`, then
`user/package.el`.

## Layout

- `core/` — machine-independent configuration
- `user/` — personal and work configuration
- `shared/` — snippets, templates, personas, and other assets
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

## PiChat

PiChat has its own repository, checked out in `~/Dev/pichat`
(`my/pichat-directory`). Change the package there, following its `AGENTS.md`.
Only personal setup belongs here: `user/pichat.el` and `user/pichat-plan-*.el`
(`docs/plan-loop.md`). Both must be skipped when the checkout is missing.

Do not name the private Git server in this repository.

When discussing or changing PiChat concepts, use the terms in its `GLOSSARY.md`
exactly. Never edit that file unless the user explicitly asks.

## Guidelines

Before writing or reviewing Emacs Lisp, docs or comments, read the relevant
guideline in `~/Dev/pichat/docs/`: `DOC_GUIDELINES.md`, `UI_GUIDELINES.md`,
`TRANSIENT_GUIDELINES.md` and `COMPOSABILITY_GUIDELINES.md`. They apply to new
work. Existing code that departs from them is not a template.

## Verification

- `user/pichat-plan-*.el`: run `user/test/run-plan-tests.sh`.
- Standalone packages: byte-compile changed files with their package and
  dependency build directories on `load-path`.
- Verify `core/` and `user/` modules in a live Emacs session; isolated
  byte-compilation is unreliable.
- Do not commit generated `*.elc` files.
