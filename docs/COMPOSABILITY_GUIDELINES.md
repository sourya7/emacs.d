# Composability guidelines

How packages in this repository fit into Emacs so that other packages, the
user's config and later work can build on them without changing their code.
Emacs composes through a small set of shared protocols: commands, hooks,
completion metadata, buffers in standard modes, and named integration
variables. A package that speaks these protocols gets Embark actions,
Consult previews, keyboard macros, bookmarks and `display-buffer` rules for
free. A package that invents its own has to reimplement each of them.

Main references: the Elisp manual's "Coding Conventions", "Hooks",
"Advising Functions" and "Generic Functions"; Embark's and Consult's
manuals; https://karthinks.com/software/fifteen-ways-to-use-embark/

## Principles

1. **Functions do the work, commands read arguments.** A command is a thin
   `interactive` form over a function that takes explicit arguments. Lisp,
   Embark, keyboard macros, menus and tests all call the same function.
2. **Use the standard integration point before inventing one.** Emacs
   already has a variable or hook for most extension needs (see the table
   below). A bespoke registry is justified only when none fits.
3. **Loading changes nothing.** Requiring a file defines things. Behavior
   starts when the user enables a mode, calls a command or sets an option.
   This is an Emacs coding convention, and it is what makes optional
   integrations safe.
4. **Data first, UI second.** State lives in plain Lisp values (structs,
   plists) with accessor functions. Buffers are views over that data and are
   never its only copy.
5. **Packages extend through declared points, not advice.** Advice on
   another package's functions is for the user's own config. A package that
   needs a change in a dependency adds a hook upstream, or works around it in
   one documented place.

## Commands and targets

- Every command can run without the UI it usually starts from: given
  arguments in Lisp, the "thing at point" in its mode, or a prompt as the
  last resort. That order (argument, point, prompt) matches Magit and Dired.
- Each mode that shows domain objects has one function returning the object
  at point (`pkg-run-at-point`). Commands, menus, Embark targets and
  `thing-at-point` providers all use it.
- Commands act on the region or marked items when that is the natural
  meaning, and say so in their docstring.
- Command bodies do not depend on the selected window or buffer beyond what
  their `interactive` form captured.

## Completion as a protocol

- Every set of domain objects offered in the minibuffer has a completion
  category (`pichat-session`, `pichat-job`, `pichat-job-run`). The category is
  the contract that Embark keymaps, Marginalia annotators and Consult
  sources hang off.
- Candidates are strings that identify the object and survive copying (an ID
  or a unique label); richer data rides in text properties or a lookup by ID.
- The package provides the plain completion table and annotation function.
  Consult sources, Embark keymaps and Marginalia annotators live in optional
  integration files.

## Standard integration points

| Need                             | Use                                           |
|----------------------------------|-----------------------------------------------|
| Find objects or code in a buffer | `imenu-create-index-function`                 |
| Headings, folding                | `outline-regexp` or `outline-search-function` |
| Return to a view later           | `bookmark-make-record-function`               |
| Refresh a view                   | `revert-buffer-function`                      |
| Step through results (`M-g n`)   | `next-error-function`, or `compilation-mode`  |
| Thing at point                   | `thing-at-point-provider-alist`               |
| Embark target                    | `embark-target-finders` (integration file)    |
| Help at point                    | `eldoc-documentation-functions`               |
| Jump to definition or references | `xref-backend-functions`                      |
| Completion in a buffer           | `completion-at-point-functions`               |
| Project root                     | `project-current`, `project-find-functions`   |
| Mouse context menu               | `context-menu-functions`                      |
| Where buffers appear             | `display-buffer` with a `category`            |
| Copy something                   | the kill ring (`kill-new`)                    |
| Remember inputs                  | history variables and `savehist`              |

Producing output in a standard mode is an integration point too: a diff in
`diff-mode` can be applied hunk by hunk, grep results in `grep-mode` can be
edited with wgrep, an Org or Markdown report can be exported.

## Hooks

- Run hooks at events another package might care about: a record changed,
  work started, work finished, a view refreshed. Name them by Emacs
  convention: `pkg-thing-hook` takes no arguments, `pkg-thing-functions`
  takes arguments listed in its docstring.
- Hooks are `defvar`, or `defcustom` with `:type 'hook` when users set them
  through Customize. Their docstring says when they run, with what, and
  whether the return value matters.
- Use `run-hook-with-args-until-success` for "first provider wins"
  extension points (finders, resolvers).
- A hook function failing must not break the package: wrap calls where a
  failure would leave state half-updated, and report the error.
- Prefer one well-placed hook over several options that toggle pieces of
  behavior.

## Backends and generic functions

- When an implementation is meant to vary (transports, model backends,
  storage), define the interface with `cl-defgeneric` and dispatch on a
  struct or symbol, as `xref` and `project` do. Document each generic's
  contract in its docstring.
- Keep the interface small and in terms of the domain, not of the first
  implementation.

## Optional integrations

- Each optional dependency gets its own file (`pkg-embark.el`, `pkg-evil.el`,
  `pkg-consult.el`). The core never `require`s an optional package at top
  level; it uses `declare-function` and `(featurep 'x)` checks only where
  unavoidable.
- The user enables an integration explicitly (a setup function, a minor
  mode, or `with-eval-after-load` in `user/`), so removing the dependency
  never breaks the core.
- Integration files add to the dependency's declared extension points
  (Embark keymaps, Consult sources, Evil key definitions). They do not
  patch the dependency's functions.

## Public and private API

- `pkg-name` is public: other packages and the user may call it, so its
  arguments and docstring are a contract. `pkg--name` is private and may
  change at any time.
- Make something public when a second caller exists or is planned, not
  before. Keep public functions few, with explicit arguments and no reliance
  on the current buffer unless that is the point.
- Interfaces built for agents (Emacs-defined tools, JSON specs) call the same
  public functions as commands. They never have their own copy of the logic.

## Asynchronous work

- Asynchronous functions take a callback (or return an object with a
  cancel function) and never call back into a buffer that has been killed
  or a target that has changed; they check first.
- Finishing work runs an abnormal hook with the result, so other code can
  react without polling.
- Long-lived work belongs to an owner (a buffer, a runtime, a run) and is
  cancelled when the owner goes away.

## Review checklist

1. Can every new command be called from Lisp with arguments?
2. Is there a standard integration point for this, and is it used?
3. Does loading any file change behavior?
4. Is there advice on another package's functions? Why is there no hook?
5. Do new minibuffer candidates have a category?
6. Is optional-dependency code in its own file and enabled explicitly?
7. Do events another package would care about run a documented hook?
8. Is the logic shared between commands, menus and agent tools?
