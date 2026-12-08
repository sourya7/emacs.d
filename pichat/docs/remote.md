# Remote runtimes

Pi can run on another machine over SSH, or in a container. Terms follow
[GLOSSARY.md](../GLOSSARY.md).

## SSH targets

PiChat reaches SSH targets through TRAMP. Define a target, and say which local
directories use it:

```elisp
(setq pichat-targets
      '((devbox
         :kind ssh
         :tramp-prefix "/ssh:devbox:"
         :pi-executable "/usr/local/bin/pi"
         :remote-path (tramp-own-remote-path)
         :runtime-home "/home/me"
         :path-mappings
         (("/home/me/src" . "/home/me/src")
          ("/ssh:devbox:/home/me" . "/home/me")))))

(setq pichat-project-target-alist
      '(("/home/me/src" . devbox)))
```

- A project opened through TRAMP uses its host automatically. A locally
  mounted project uses the longest matching `pichat-project-target-alist`
  entry. The launcher's `t` picks a target explicitly.
- `:path-mappings` are `(EMACS-PATH . RUNTIME-PATH)` pairs, longest prefix
  first. In the example, the mounted `/home/me/src` opens locally and the rest
  of the remote home through TRAMP.
- The remote Pi uses its own settings, credentials, extensions, skills and
  saved sessions. Added extensions are passed to it unchanged.
- An SSH target never falls back to local Pi, and PiChat does not reconnect
  automatically.
- Each runtime keeps the target settings it started with.

Not available over SSH:

- Emacs-defined tools, because the bridge runs only locally;
- the Emacs Lisp code runner;
- PiChat's interactive setup terminal: run `pi` on the host for `/login`,
  `/model` and `/settings`.

Code blocks in other languages run on the SSH host (see
[Code blocks and links](./artifacts.md)).

Useful checks: `M-x pichat-path-validate-mappings` from a chat,
`pichat-diagnostics-open-settings` for the remote settings file and
`pichat-diagnostics-probe-pi` for the executable's version.

### Requirements on the host

PiChat keeps its helper extension and job skill in a private cache at
`<runtime-home>/.pichat-assets`, or at `:startup-cache-root` (an absolute
remote path whose parent exists). The host needs a POSIX shell, GNU coreutils
and a filesystem with hard links. Cached versions are never pruned; do not
delete them while a runtime may use them.

### Restarting on SSH

Reconfiguring an SSH runtime needs a Linux host with a readable `/proc`.
PiChat restarts only after it has confirmed that the old Pi process exited,
so two processes never write the same session. If it cannot confirm that,
for example after a timeout or lost connection, the runtime stays stopped
with its transcript read-only; retry, restore or leave it stopped from the
launcher. Such a runtime cannot be forgotten or closed until the exit is
confirmed. `pichat-reconfigure-shutdown-timeout` (default 5 seconds) bounds
the wait.

PiChat only knows about its own runtimes; it cannot stop an unrelated Pi
process from writing the same saved session.

## Docker

PiChat talks to Pi over standard input and output, so run Pi with `-i` and
no TTY. A bind mount gives PiChat direct access to saved sessions:

```elisp
(setq pichat-rpc-command
      '("docker" "run" "--rm" "-i"
        "-v" "/home/me/project:/workspace"
        "-v" "/home/me/pi-agent:/home/pi/.pi"
        "-w" "/workspace"
        "my-pi-image"
        "pi" "--mode" "rpc"))

(setq pichat-sessions-default-root "/home/me/pi-agent/agent/sessions/")

(setq pichat-path-mappings
      '(("/home/me/project" . "/workspace")
        ("/home/me/pi-agent" . "/home/pi/.pi")))

;; Terminal command for /login, /model and /settings.
(setq pichat-diagnostics-interactive-command
      '("docker" "run" "--rm" "-it"
        "-v" "/home/me/project:/workspace"
        "-v" "/home/me/pi-agent:/home/pi/.pi"
        "-w" "/workspace" "my-pi-image" "pi"))
```

A complete `pichat-rpc-command` cannot take extra arguments, so ephemeral
launches, run-local models, added extensions and presets that change tools or
prompts are refused (see [Launching runtimes](./launching.md)). Values in
`pichat-pi-extra-env` reach the `docker` process, not the container; forward
them with `-e`.
