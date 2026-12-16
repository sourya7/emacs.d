;;; pichat-tool-runtime.el --- Initial tool and SSH identity readiness -*- lexical-binding: t; -*-

;;; Commentary:
;; The actual process, not a discovery snapshot, establishes tool readiness.
;; Ordinary RPC output/input stays behind this barrier until selected tools
;; are enabled.  No hook continually reapplies the selection after launch.

;;; Code:

(require 'cl-lib)
(require 'pichat-tool-selection)
(require 'pichat-tool-discovery)
(require 'pichat-events)
(require 'pichat-process-lifetime)

(defun pichat-tool-runtime-prepare (session names &optional skill-file)
  "Return the helper path for SESSION and store the selected tool NAMES.
Make the helper and optional SKILL-FILE available at SESSION's target."
  (let ((helper (if skill-file
                    (pichat-tool-discovery-prepare-helper (pichat-session-transport session) skill-file)
                  (pichat-tool-discovery-prepare-helper (pichat-session-transport session)))))
    (setf (pichat-session-rpc-startup-control session)
          (list :helper helper :names (copy-sequence names) :process nil :verified nil
                :queue nil :handler nil :timer nil :requests nil :callback nil))
    (plist-get helper :path)))

(defun pichat-tool-runtime-dispose (session)
  "Retire SESSION's tool control state after process exit or startup failure."
  (when-let* ((control (pichat-session-rpc-startup-control session)))
    (setf (pichat-session-rpc-startup-control session) nil)
    (when-let* ((timer (plist-get control :timer))) (cancel-timer timer))
    (dolist (id (plist-get control :requests)) (pichat-rpc-cancel-request session id))
    (let* ((process (plist-get control :process))
           (cleanup (plist-get (plist-get control :helper) :cleanup)))
      (cond
       ((and process
             (eq 'ssh (pichat-transport-kind (pichat-session-transport session)))
             (not (pichat-process-lifetime-confirmed-p process)))
        ;; A runtime from before the cache was introduced may still own
        ;; private startup files.  Cached assets never have a cleanup.
        (when cleanup (process-put process 'pichat-helper-cleanup cleanup))
        ;; The active restart observer, not the local sentinel, decides
        ;; whether shutdown is uncertain while confirmation is pending.
        (unless (eq (plist-get (pichat-session-restart-operation session) :phase)
                    'stopping)
          (pichat-chat-diagnostics-record
           session :origin 'tool-control
           :message (if cleanup
                        "Remote shutdown is uncertain. Private startup files retained on target"
                      "Remote shutdown is uncertain. Actual Pi exit is unverified"))))
       (cleanup
        (condition-case err (funcall cleanup)
          (error (pichat-chat-diagnostics-record
                  session :origin 'tool-control
                  :message "Private tool-control startup file cleanup failed" :condition err))))))))

(defun pichat-tool-runtime--extension-failure (session)
  "Return Pi's stderr line refusing SESSION's added extensions, or nil.
Pi reports install and load failures on stderr before it answers RPC
requests; read what is already pending before deciding."
  (when-let* ((extensions (pichat-rpc-process-extensions
                           session (pichat-session-process session)))
              (buffer (pichat-session-stderr-buffer session))
              ((buffer-live-p buffer)))
    (when-let* ((stderr (get-buffer-process buffer))
                ((process-live-p stderr)))
      (accept-process-output stderr 0 nil t))
    (pichat-rpc-extension-failure
     (with-current-buffer buffer (buffer-substring-no-properties (point-min) (point-max)))
     extensions)))

(defun pichat-tool-runtime--check-mcp (names tools)
  "Check selected MCP NAMES against the runtime's TOOLS and active routes."
  (dolist (name names)
    (let ((tool (seq-find (lambda (item) (equal name (plist-get item :name))) tools)))
      (unless (equal (plist-get (plist-get tool :source) :path) "builtin:mcp")
        (error "MCP tool %s missing or not supplied by Pi's MCP extension" name))
      (pcase (plist-get tool :exposure)
        ("direct"
         (unless (plist-get tool :active)
           (error "Selected MCP tool %s is inactive" name)))
        ((or "codemode" "deferred")
         (unless (seq-some (lambda (route)
                             (and (member (plist-get route :name) '("codemode" "tool_search"))
                                  (plist-get route :active) (plist-get route :reaches-tools)))
                           tools)
           (error "No active codemode or tool_search route for MCP tool %s" name)))
        (_ (error "Selected MCP tool %s is not available" name))))))

(defun pichat-tool-runtime-begin (session &optional callback)
  "Enable and verify SESSION's selections, then call CALLBACK (SUCCESS REASON).
The startup barrier also runs without CALLBACK.  It fails, stopping the
runtime, when Pi reported that an added extension failed to install or
load (see `pichat-rpc-extension-failure').  Explicit initial saved-source
loading may call this again after its startup handlers; later source switches
and extension activation changes do not trigger it automatically."
  (let* ((control (pichat-session-rpc-startup-control session))
         (process (pichat-session-process session))
         (generation (pichat-session-process-generation session))
         (restart-token (plist-get (pichat-session-restart-operation session) :token))
         (request-id (format "pichat-enable-%s" (gensym)))
         (names (plist-get control :names))
         (mcp (plist-get control :mcp))
         payload handled finished extension-failed)
    (unless control (error "No captured extension tool policy"))
    (setf (plist-get control :verified) nil
          (plist-get control :process) process
          (plist-get control :callback) callback)
    (cl-labels
        ((owned ()
           (and (eq control (pichat-session-rpc-startup-control session))
                (eq process (pichat-session-process session))
                (eql generation (pichat-session-process-generation session))))
         (finish (success reason)
           (when (and (owned) (not finished))
             (setq finished t)
             (when-let* ((timer (plist-get control :timer))) (cancel-timer timer))
             (setf (plist-get control :timer) nil (plist-get control :handler) nil)
             (dolist (id (plist-get control :requests)) (pichat-rpc-cancel-request session id))
             (setf (plist-get control :requests) nil)
             ;; Also when Pi exited: its reason is more precise than ours.
             (when-let* ((failure (pichat-tool-runtime--extension-failure session)))
               (setq success nil
                     extension-failed t
                     reason (pichat-rpc-extension-failure-message failure)))
             (if success
                 (progn
                   (pichat-rpc-startup-verified session)
                   (when callback (funcall callback t nil)))
               (let ((reason (truncate-string-to-width (or reason "Tool verification failed") 600 nil nil "…")))
                 (let ((diagnostic (pichat-chat-diagnostics-record
                                    session :origin 'tool-control :message reason
                                    :category (if extension-failed 'extension-failed 'tool-startup-failed))))
                   (pichat-emit session 'error :message (plist-get diagnostic :summary) :diagnostic diagnostic))
                 ;; Stop before notifying any waiter; no selected-but-unverified
                 ;; runtime can remain usable after a failure.
                 (pichat-rpc-stop session)
                 (when callback (funcall callback nil reason))))))
         (failed (response _session) (finish nil (plist-get response :error)))
         (send (type data continuation)
           (when (and (owned) (not finished))
             (let ((pichat-rpc-internal-request t)
                   (pichat-rpc-operation-token restart-token)
                   (pichat-rpc-request-timeout pichat-tool-discovery-timeout))
               (push (pichat-rpc-send
                      session type data
                      (lambda (response _session)
                        (when (and (owned) (not finished))
                          (condition-case err
                              (funcall continuation (plist-get response :data))
                            (error (finish nil (error-message-string err)))))) #'failed)
                     (plist-get control :requests)))))
         (complete () (when (and payload handled) (finish t nil)))
         (event (record)
           (when (and (owned) (not finished))
             (condition-case err
                 (pcase (plist-get record :type)
                   ("extension_ui_request"
                    (cond
                     ((let ((pichat-rpc-internal-request t) (pichat-rpc-operation-token restart-token))
                        (pichat-bridge-transport-dispatch session record t))
                      t)
                     ((equal (plist-get record :title) pichat-tool-discovery--title)
                      (unless (and (equal (plist-get record :method) "input") (not payload))
                        (error "Unexpected tool-control response"))
                      (let ((raw (plist-get record :placeholder)))
                        (unless (and (stringp raw) (<= (string-bytes raw) pichat-tool-discovery--limit))
                          (error "Invalid or oversized tool-control response"))
                        (let* ((data (json-parse-string raw :array-type 'array :null-object nil))
                               (tools (pichat-tool-discovery--catalogue data request-id))
                               (identity (pichat-process-lifetime-identity
                                          (gethash "processIdentity" data))))
                          (when identity
                            (let ((previous (process-get process 'pichat-lifetime)))
                              (when (and previous (not (equal previous identity)))
                                (error "Actual Pi process identity changed")))
                            (process-put process 'pichat-lifetime identity))
                          (pichat-tool-runtime--check-mcp mcp tools)
                          (pichat-tool-selection-check-extensions (list :extensions names) tools)
                          (dolist (name names)
                            (unless (plist-get (cl-find name tools :key (lambda (tool) (plist-get tool :name))
                                                       :test #'equal) :active)
                              (error "Extension tool %s was not enabled" name)))))
                      (let ((pichat-rpc-internal-request t) (pichat-rpc-operation-token restart-token))
                        (pichat-rpc-extension-ui-value session (plist-get record :id) "ack"))
                      (setq payload t) (complete) t)
                     ((member (plist-get record :method) '("input" "select" "confirm" "editor"))
                      (error "Enabling extension tools requires user interaction. Configure Pi on this target first"))))
                   ("extension_error" (error "Pi extension startup/control error"))
                   ((or "agent_start" "message_start") (error "Unexpected model activity during tool verification")))
               (error (finish nil (error-message-string err)) t)))))
      (setf (plist-get control :handler) #'event
            (plist-get control :timer)
            (run-at-time pichat-tool-discovery-timeout nil
                         (lambda ()
                           (finish nil (if mcp
                                           (format "Timed out verifying MCP tools: %s. Check pi mcp list"
                                                   (string-join mcp ", "))
                                         "Timed out enabling selected extension tools")))))
      (condition-case err
          (send "get_state" nil
                (lambda (_state)
                  (send "get_commands" nil
                        (lambda (data)
                          (let* ((matches (cl-remove-if-not
                                           (lambda (command) (equal (plist-get command :name) pichat-tool-discovery--command))
                                           (plist-get data :commands)))
                                 (command (car matches)))
                            (unless (and (= (length matches) 1)
                                         (equal (plist-get command :source) "extension")
                                         (equal (plist-get (plist-get command :sourceInfo) :path)
                                                (plist-get (plist-get control :helper) :path)))
                              (error "PiChat tool-control helper unavailable or source mismatch")))
                          (send "prompt"
                                (list :message
                                      (concat "/" pichat-tool-discovery--command " "
                                              (json-serialize (list :protocolVersion 1 :requestId request-id
                                                                    :operation "enable" :names (vconcat names)
                                                                    :mcp (vconcat mcp)))))
                                (lambda (data)
                                  (unless (equal (plist-get data :disposition) "handled")
                                    (error "Pi did not handle the internal tool-control command"))
                                  (setq handled t) (complete)))))))
        (error (finish nil (error-message-string err)))))))

(defun pichat-tool-runtime-verify (session callback)
  "Verify SESSION's tool selection before accepting its initial source.
Call CALLBACK with (SUCCESS REASON), or (t nil) if no check is needed."
  (if (pichat-session-rpc-startup-control session)
      (pichat-tool-runtime-begin session callback)
    (funcall callback t nil)))

(provide 'pichat-tool-runtime)
;;; pichat-tool-runtime.el ends here
