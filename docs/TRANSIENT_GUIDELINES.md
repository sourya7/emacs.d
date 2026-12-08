# Transient guidelines

Transient menus are for two jobs: showing what can be done here, and building
one command call from a few options. They are not forms, list pickers or
state machines. These rules come from the Transient manual, from Magit (the
reference design), from Casual (thin menus over existing commands) and from
docker.el (menus that mirror a list's keys). Where PiChat's current menus
differ, the rule below wins for new work.

Reference: https://www.gnu.org/software/emacs/manual/html_mono/transient.html

## Principles

1. **Every suffix is a real command.** It has a name, a docstring and an
   `interactive` form, and works from `M-x` and from a key binding without
   the menu. Transient layouts are not customized like keymaps, so a command
   reachable only through a menu cannot be rebound or composed (Embark,
   keyboard macros, `repeat`).
2. **The menu is a view.** Opening or closing it changes nothing and contacts
   nothing. Work happens when a suffix runs.
3. **Values live where Transient expects them.** Options of the command being
   built are infix arguments; settings stored elsewhere use a variable infix
   class; the object acted on is the scope. Nothing else.
4. **Design for 80 columns and a terminal.** This Emacs runs in terminals,
   including narrow phone terminals. A menu that needs a wide frame is too
   big.

## When to use a menu

| Need                                           | Use                                                     |
|------------------------------------------------|---------------------------------------------------------|
| A few frequent actions on the thing at point   | mode keymap; a menu may mirror it                       |
| Discover a mode's less frequent commands       | a dispatch menu over existing commands                  |
| One command with several options               | prefix with infix arguments                             |
| Pick one item from many                        | `completing-read` with a category                       |
| Pick several items from a long or dynamic list | a list buffer with marks, or `completing-read-multiple` |
| Multiline text or a multi-field draft          | a compose buffer (`C-c C-c` / `C-c C-k`)                |
| One yes/no or a short one-off choice           | `y-or-n-p` or `read-multiple-choice`                    |

Signs a menu is being used for the wrong job: page keys, more than about 25
suffixes, suffixes generated from data the user does not control, a "pending"
state, or the menu reopening itself after every step.

## Values, scope and state

- **Infix arguments** (`transient-switch`, `transient-option`) hold options
  of the command being built. Suffixes read them in `interactive` with
  `transient-args`, so the same command also works outside the menu with
  saved or default values. History, `C-x s` (set) and `C-x C-s` (save) come
  free.
- **Variable infixes** (`transient-lisp-variable`, or a subclass of
  `transient-variable`) show and set a value that lives elsewhere: a user
  option, a buffer-local setting, a config file. Magit's branch configuration
  and gptel's model settings work this way.
- **Scope** is the object the menu acts on: a branch, a run, a chat. Pass it
  with `(transient-setup 'PREFIX nil nil :scope OBJ)` and read it with
  `(transient-scope 'PREFIX)`. In suffix bodies always pass the prefix; the
  argument-free form is only for predicates and descriptions while the menu
  is set up.
- **Drafts with structure** (multiline instructions, a list of tools) do not
  belong in the scope plist edited by ad hoc suffixes. Keep the draft in a
  compose buffer or one object it owns; the menu shows it in descriptions and
  edits it through ordinary commands. If the draft must be the menu's value,
  define a prefix class and implement `transient-init-value` and
  `transient-prefix-value`, as `magit-log-prefix` does.
- **Stale targets.** Capture the target when the menu opens; the suffix
  checks it still exists before acting and signals a `user-error` that says
  what changed. Write that check once per package, not once per menu.

## Layout

- Group by task, with short noun headings: "Run", "Inspect", "Navigate". A
  row of columns side by side, at most three, fits 80 columns.
- Put the target in the menu's first heading ("Run run-81c2 · Completed"), so
  the user knows what the keys act on.
- Order: arguments first, then actions; within actions, the most common
  first. The primary action of a building menu is `RET`.
- Labels: a verb for an action, a noun for a submenu. End with "…" when the
  command prompts, "›" when it opens another menu.
- Show current values in descriptions ("Model: opus"), short and dynamic.
  Long explanations belong in the suffix docstring, which the menu's help
  shows.
- Hide (`:if`) what never applies to this target. Dim (`:inapt-if`) what
  applies but cannot run now, only when the reason is obvious from the menu;
  otherwise let the command run and explain itself with a `user-error`.
- Advanced items use levels (`:level 5` and up), not ad hoc "expert" flags.
  Users raise levels with `C-x l`.

## Keys

- Lowercase mnemonic letters for common actions, uppercase for variants and
  destructive actions. Arguments use `-` plus a letter (`-a`), options `=`
  values, as Magit does.
- **Same key, same command** as the buffer's own keymap. A list where `k`
  cancels a run has `k` "Cancel" in its menu too.
- One key, one meaning per menu. Do not reuse a key under `:if` and `:if-not`
  to make one prefix serve two modes; define two prefixes that share groups
  with `transient-define-group`.
- Do not bind `q` or add a "Close" row. Transient quits with `C-g` (one level)
  and `C-q` (all levels), and reserves `q` for the menu's own domain (Magit's
  blame menu uses it to leave blame mode). If quitting also discards a draft,
  say so in the heading, not with a second quit key.
- Every binding is visible. A key alias needed for a terminal quirk is fixed
  in one shared place, with a comment saying why.
- Do not bind `C-c LETTER` anywhere; it is reserved for users. Entry keys
  for menus belong in the mode map (`C-c C-…` or a letter in a read-only
  mode) and, for global entry points, in the user's own config.

## Behavior

- `:transient t` only for suffixes meant to be repeated or to adjust and see:
  toggles, stepping, refresh. Actions that finish the task exit the menu.
- Long work starts asynchronously and the suffix exits. A menu never waits on
  a process.
- Use `:refresh-suffixes t` when suffix state changes while the menu is open.
- Submenus return to their parent with `C-g`. A submenu that edits part of a
  parent's value applies or discards that part on exit, never silently both.

## Extensibility

- Declare static suffixes in the prefix, so users can add or move entries
  with `transient-append-suffix` and `transient-insert-suffix`. Use
  `:setup-children` only for suffixes generated from data.
- Reused suffixes are `transient-define-suffix` commands with docstrings.
- Autoload entry prefixes: `;;;###autoload (autoload 'PREFIX "FILE" nil t)`.
- Package-wide behavior for a package's menus (layout, display) goes on a
  prefix class the package defines, tested with `cl-typep`, or on
  `:display-action`. Never advise Transient's own functions and never keep a
  hand-maintained list of the package's prefixes.
- User preferences that Transient already offers as options
  (`transient-force-single-column`, `transient-display-buffer-action`,
  `transient-enable-menu-navigation`) are left to the user's config.

## Testing

- Test suffix commands as commands: call them with explicit arguments, or
  with `transient-args` faked by a set prefix value. Most tests need no menu.
- Test layout predicates (`:if`, `:inapt-if`, descriptions) as functions.
- Drive real key sequences only in the separate live-UI smoke tests.

## Skeleton

```elisp
;;;###autoload (autoload 'pkg-run-menu "pkg-run" nil t)
(transient-define-prefix pkg-run-menu (run)
  "Act on job run RUN."
  [:description (lambda () (pkg-run-heading (transient-scope)))
   ["Run"
    ("r" "Run again"   pkg-run-repeat)
    ("k" "Cancel"      pkg-run-cancel :inapt-if-not pkg-run-active-p)]
   ["Inspect"
    ("RET" "Report"    pkg-run-report)
    ("l"   "Log"       pkg-run-log)]
   ["Settings"
    (pkg-run:--model)]]
  (interactive (list (pkg-run-at-point)))
  (transient-setup 'pkg-run-menu nil nil :scope run))

(defun pkg-run-repeat (run &optional args)
  "Start job run RUN again with menu ARGS."
  (interactive (list (pkg-run-target 'pkg-run-menu)
                     (transient-args 'pkg-run-menu)))
  (pkg-run-start (pkg-run-spec run args)))
```

`pkg-run-target` returns `(transient-scope 'pkg-run-menu)` when invoked from
the menu and the run at point otherwise, and signals a `user-error` if that
run no longer exists.

## Review checklist

1. Is a menu the right tool, per the table above?
2. Does every suffix work from `M-x` without the menu?
3. Are values infixes, variables or scope, with no ad hoc draft state?
4. Does it fit 80 columns, with the target in the heading?
5. Do keys match the buffer's keymap, with no `q`/Close row and no key reused
   under `:if`/`:if-not`?
6. Can a user add a suffix with `transient-append-suffix`?
7. Does opening and quitting the menu change nothing?
