;;; pichat-hooks.el --- Runtime lifecycle hooks and failure-isolated dispatch -*- lexical-binding: t; -*-

;;; Commentary:

;; Public hooks for runtime lifecycle events that other packages and user
;; configuration may observe, and the dispatcher PiChat uses to run every
;; public hook.  The backend layer runs the runtime hooks; the registry,
;; chat, diagnostics and Jobs modules define and run their own hooks with
;; the same dispatcher.  No PiChat dependencies.
;;
;; A failing hook function is reported and skipped, so an observer can
;; never leave its owner's state transition half done.

;;; Code:

(defvar pichat-runtime-started-functions nil
  "Abnormal hook run after a runtime's Pi process starts.
Each function receives the runtime.  The process may not accept input
yet.  The hook runs again when reconfiguration restarts the runtime.
Return values are ignored, and a failing function is reported and
skipped.")

(defvar pichat-runtime-stopped-functions nil
  "Abnormal hook run after a runtime's Pi process stops or fails to start.
Each function receives the runtime and the reason: `stopped' when PiChat
stopped it (also before its process started), `error' when it exited or
failed to start on its own.  It runs again for the old process when
reconfiguration restarts the runtime.  Return values are ignored, and a
failing function is reported and skipped.")

(defvar pichat-runtime-source-changed-functions nil
  "Abnormal hook run after a runtime's loaded Pi session changes.
Each function receives the runtime and the previous Pi session ID, nil
when the runtime reports its first Pi session after starting.  The
runtime's `pichat-session-id' and `pichat-session-session-file' already
describe the new Pi session.  Return values are ignored, and a failing
function is reported and skipped.")

(defun pichat-hooks--call (function hook &rest args)
  "Call FUNCTION from HOOK with ARGS; report and skip a failure.
Return nil, so that `run-hook-wrapped' continues with the next function."
  (condition-case err
      (apply function args)
    (error
     (message "PiChat: %S in `%s' failed: %s"
              function hook (error-message-string err))))
  nil)

(defun pichat-hooks-run (hook &rest args)
  "Run every function of HOOK with ARGS, continuing past failures.
HOOK is a symbol; buffer-local and global functions run as with
`run-hook-with-args'.  A function that signals an error is reported in
the echo area and skipped.  Return nil."
  (apply #'run-hook-wrapped hook #'pichat-hooks--call hook args)
  nil)

(provide 'pichat-hooks)
;;; pichat-hooks.el ends here
