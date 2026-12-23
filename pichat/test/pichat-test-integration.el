;;; pichat-test-integration.el --- Pichat Test Integration -*- lexical-binding: t; -*-

;;; Commentary:

;; Focused PiChat ERT tests loaded by pichat-test.el.

;;; Code:

(require 'pichat-test-support)

(when pichat-test-include-integration
  (ert-deftest pichat-integration-manual-omits-bash-without-prompt-override ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :script '(:turns [(:expectTool (:name "read")
                                    :expectToolAbsent "bash"
                                    :text "manual runner ready")]))
      (let ((pichat-rpc-command nil)
            (pichat-pi-default-args
             '("--mode" "rpc" "--offline" "--no-approve"
               "--no-context-files" "--no-skills" "--no-prompt-templates"
               "--no-themes" "--no-extensions"))
            (pichat-pi-extra-args
             (list "-e" pichat-test-fake-provider-extension
                   "--model" "pichat-fake/pichat-fake"))
            manual)
        (unwind-protect
            (progn
              (setq manual (pichat-start-session
                            project-dir nil
                            '(:persistence ephemeral :preset manual)))
              (should-not (member "--append-system-prompt"
                                  (pichat-rpc-build-command manual)))
              (pichat-test-rpc-call manual "get_state")
              (pichat-test-rpc-call manual "set_auto_retry"
                                    (list :enabled :json-false))
              (pichat-test-rpc-call manual "set_auto_compaction"
                                    (list :enabled :json-false))
              (pichat-test-prompt-and-wait manual "verify manual preset tools"))
          (when manual
            (ignore-errors (pichat-rpc-stop manual))
            (when-let* ((proc (pichat-session-process manual)))
              (when (process-live-p proc) (delete-process proc))
              (when-let* ((buf (process-buffer proc)))
                (when (buffer-live-p buf) (kill-buffer buf)))))))))

  (ert-deftest pichat-integration-started-runtime-becomes-idle-without-a-state-request ()
    (pichat-test-with-integration-session
        (session :no-session t :script '(:turns []))
      (let ((pichat-rpc-command nil)
            (pichat-pi-default-args
             '("--mode" "rpc" "--offline" "--no-approve"
               "--no-context-files" "--no-skills" "--no-prompt-templates"
               "--no-themes" "--no-extensions"))
            (pichat-pi-extra-args
             (list "-e" pichat-test-fake-provider-extension
                   "--model" "pichat-fake/pichat-fake"))
            runtime)
        (unwind-protect
            (progn
              ;; Code that starts a background runtime asks Pi for nothing.
              (setq runtime (pichat-start-session
                             project-dir nil
                             '(:persistence ephemeral :background t)))
              (pichat-test-wait-until
               (lambda () (eq 'idle (pichat-session-state runtime)))
               10 "runtime idle")
              (should (pichat-session-id runtime)))
          (when runtime
            (ignore-errors (pichat-rpc-stop runtime))
            (when-let* ((proc (pichat-session-process runtime)))
              (when (process-live-p proc) (delete-process proc))
              (when-let* ((buf (process-buffer proc)))
                (when (buffer-live-p buf) (kill-buffer buf)))))))))

  (ert-deftest pichat-integration-presets-select-different-builtins-and-prompts ()
    (pichat-test-require-pi)
    (pichat-test-with-clean-state
      (pichat-test-with-temp-dir project-dir
        (pichat-test-with-temp-dir agent-dir
          (let* ((script (expand-file-name "script.json" project-dir))
                 (status (expand-file-name "status.json" project-dir))
                 (process-environment
                  (append (list "PI_OFFLINE=1" "PI_SKIP_VERSION_CHECK=1"
                                "PI_TELEMETRY=0"
                                (concat "PI_CODING_AGENT_DIR=" agent-dir)
                                (concat "PICHAT_FAKE_PROVIDER_SCRIPT=" script)
                                (concat "PICHAT_FAKE_PROVIDER_STATUS=" status))
                          process-environment))
                 (pichat-rpc-command nil)
                 (pichat-pi-executable pichat-test-pi-executable)
                 (pichat-pi-default-args
                  '("--mode" "rpc" "--offline" "--no-approve"
                    "--no-context-files" "--no-skills" "--no-prompt-templates"
                    "--no-themes" "--no-extensions"))
                 (pichat-pi-extra-args
                  (list "-e" pichat-test-fake-provider-extension
                        "--model" "pichat-fake/pichat-fake"))
                 (pichat-presets (copy-tree pichat-presets)))
            (pichat-make-preset 'test-replace :tools nil
              :system-prompt "REPLACED_BASE_PROMPT")
            (pichat-make-preset 'integration-discuss :tools nil
              :append-system-prompt "supplied context")
            (dolist (case '((review "read" "bash" "Review for correctness")
                            (coding "bash" "none" "run relevant checks")
                            (integration-discuss "none" "read" "supplied context")
                            (test-replace "none" "read" "REPLACED_BASE_PROMPT")))
              (pcase-let ((`(,name ,present ,absent ,instruction) case))
                (let (session)
                  (with-temp-file script
                    (insert (json-serialize
                             (list :turns
                                   (vector (append
                                            (list :expectContextIncludes instruction
                                                  :expectToolAbsent absent
                                                  :text "preset ready")
                                            (unless (equal present "none")
                                              (list :expectTool (list :name present))))))
                             :false-object :json-false :null-object nil)))
                  (unwind-protect
                      (progn
                        (setq session (pichat-start-session project-dir nil
                                                           (list :persistence 'ephemeral
                                                                 :preset name)))
                        (pichat-test-rpc-call session "get_state")
                        (pichat-test-rpc-call session "set_auto_retry"
                                              (list :enabled :json-false))
                        (pichat-test-rpc-call session "set_auto_compaction"
                                              (list :enabled :json-false))
                        (pichat-test-prompt-and-wait session "check selected preset")
                        (pichat-test-assert-provider-script-consumed status))
                    (when session (pichat-rpc-stop session)))))))))))

  (ert-deftest pichat-integration-explicit-tools-select-direct-mcp-only ()
    (pichat-test-require-pi)
    (pichat-test-with-clean-state
      (pichat-test-with-temp-dir project-dir
        (pichat-test-with-temp-dir agent-dir
          (pichat-test-with-temp-dir session-dir
            (let* ((python (or (executable-find "python3")
                               (ert-fail "MCP fixture needs python3")))
                   (fixture (expand-file-name
                             "fixtures/mcp-server.py"
                             (file-name-directory (locate-library
                                                   "pichat-test-integration"))))
                   (script (expand-file-name "script.json" project-dir))
                   (status (expand-file-name "status.json" project-dir))
                   (process-environment
                    (append (list "PI_OFFLINE=1" "PI_SKIP_VERSION_CHECK=1"
                                  "PI_TELEMETRY=0"
                                  (concat "PI_CODING_AGENT_DIR=" agent-dir)
                                  (concat "PI_CODING_AGENT_SESSION_DIR=" session-dir)
                                  (concat "PICHAT_FAKE_PROVIDER_SCRIPT=" script)
                                  (concat "PICHAT_FAKE_PROVIDER_STATUS=" status))
                            process-environment))
                   (pichat-rpc-command nil)
                   (pichat-pi-executable pichat-test-pi-executable)
                   (pichat-pi-default-args
                    '("--mode" "rpc" "--offline" "--no-approve"
                      "--no-context-files" "--no-skills" "--no-prompt-templates"
                      "--no-themes" "--no-extensions"))
                   (pichat-pi-extra-args
                    (list "-e" pichat-test-fake-provider-extension "-e" "builtin:mcp"
                          "--model" "pichat-fake/pichat-fake")))
              (with-temp-file (expand-file-name "mcp.json" agent-dir)
                (insert (json-serialize
                         (list :mcpServers
                               (list :probe (list :command python
                                                  :args (vector fixture)
                                                  :exposure "direct")))
                         :null-object nil :false-object :json-false)))
              (dolist (case '((:baseline nil "mcp__probe__search" "read")
                              (:direct (:builtins ("read")
                                        :mcp (("probe" . "search")))
                               "mcp__probe__other" "mcp__probe__search")
                              (:mcp-only (:builtins nil
                                          :mcp (("probe" . "search")))
                               "read" "mcp__probe__search")
                              (:empty (:builtins nil :mcp nil)
                               "mcp__probe__search" "none")))
                (pcase-let ((`(,label ,selection ,absent ,present) case))
                  (let (session)
                    (with-temp-file script
                      (insert (json-serialize
                               (list :turns
                                     (vector
                                      (append (list :expectToolAbsent absent
                                                    :text (format "case %s" label))
                                              (unless (equal present "none")
                                                (list :expectTool (list :name present))))))
                               :null-object nil :false-object :json-false)))
                    (unwind-protect
                        (progn
                          (setq session (pichat-start-session
                                         project-dir nil
                                         (list :persistence 'ephemeral
                                               :preset 'manual :tools selection)))
                          (pichat-test-rpc-call session "get_state")
                          (pichat-test-rpc-call session "set_auto_retry"
                                                (list :enabled :json-false))
                          (pichat-test-rpc-call session "set_auto_compaction"
                                                (list :enabled :json-false))
                          (pichat-test-prompt-and-wait session (format "case %s" label))
                          (should-not (plist-get (pichat-test-provider-status status) :error))
                          (pichat-test-assert-provider-script-consumed status))
                      (when session (pichat-rpc-stop session))))))))))))

  (ert-deftest pichat-integration-named-preset-mcp-baseline-and-model ()
    "A saved-style preset launches its exact MCP baseline and model.
Its baseline is checked at the destination before Pi starts; an override that
clears MCP stays empty; an ineligible baseline or missing model starts nothing."
    (pichat-test-require-pi)
    (pichat-test-with-clean-state
      (pichat-test-with-temp-dir project-dir
        (pichat-test-with-temp-dir agent-dir
          (pichat-test-with-temp-dir session-dir
            (let* ((python (or (executable-find "python3")
                               (ert-fail "MCP fixture needs python3")))
                   (fixture (expand-file-name
                             "fixtures/mcp-server.py"
                             (file-name-directory (locate-library
                                                   "pichat-test-integration"))))
                   (script (expand-file-name "script.json" project-dir))
                   (status (expand-file-name "status.json" project-dir))
                   (process-environment
                    (append (list "PI_OFFLINE=1" "PI_SKIP_VERSION_CHECK=1"
                                  "PI_TELEMETRY=0"
                                  (concat "PI_CODING_AGENT_DIR=" agent-dir)
                                  (concat "PI_CODING_AGENT_SESSION_DIR=" session-dir)
                                  (concat "PICHAT_FAKE_PROVIDER_SCRIPT=" script)
                                  (concat "PICHAT_FAKE_PROVIDER_STATUS=" status))
                            process-environment))
                   (pichat-presets (copy-tree pichat-presets))
                   (pichat-saved-presets
                    '((web :tools ("read") :mcp (("probe" . "search"))
                           :model "pichat-fake/pichat-fake")
                      (hidden :tools ("read") :mcp (("probe" . "other")))
                      (missing :tools ("read") :model "absent-provider/model")))
                   (pichat-rpc-command nil)
                   (pichat-default-model nil)
                   (pichat-bridge-extension-file nil)
                   (pichat-pi-executable pichat-test-pi-executable)
                   (pichat-pi-default-args
                    '("--mode" "rpc" "--offline" "--no-approve"
                      "--no-context-files" "--no-skills" "--no-prompt-templates"
                      "--no-themes" "--no-extensions"))
                   (pichat-pi-extra-args
                    (list "-e" pichat-test-fake-provider-extension "-e" "builtin:mcp"))
                   (scope (list (concat "project:" project-dir) project-dir "preset@test"))
                   (messages nil))
              (with-temp-file (expand-file-name "mcp.json" agent-dir)
                (insert (json-serialize
                         (list :mcpServers
                               (list :probe (list :command python
                                                  :args (vector fixture)
                                                  :exposure "direct"
                                                  :toolExposure (list :other "hidden"))))
                         :null-object nil :false-object :json-false)))
              (cl-letf* ((original-message (symbol-function 'message))
                         ((symbol-function 'message)
                          (lambda (format &rest args)
                            (when format (push (apply #'format-message format args) messages))
                            (apply original-message format args))))
                (cl-flet ((launch (preset tools)
                            (pichat--open-launch-profile
                             (list :scope scope :reuse 'new :persistence 'ephemeral
                                   :preset preset :tools tools
                                   :display-function #'ignore)
                             project-dir))
                          (settled (text)
                            (pichat-test-wait-until
                             (lambda () (cl-some (lambda (m) (string-match-p text m)) messages))
                             30 text)))
                  ;; Ineligible baselines and missing models start no runtime.
                  (should-not (launch 'hidden nil))
                  (settled "PiChat launch cancelled: MCP tool probe/other")
                  (should-not (pichat-session-list))
                  (launch 'missing nil)
                  (settled "launch failed during startup readiness")
                  (should-not (pichat-session-list))
                  (dolist (case '((nil "mcp__probe__other" "mcp__probe__search")
                                  ((:builtins ("read") :mcp nil)
                                   "mcp__probe__search" "read")))
                    (pcase-let ((`(,tools ,absent ,present) case))
                      (let ((before (pichat-session-list)) session)
                        (with-temp-file script
                          (insert (json-serialize
                                   (list :turns
                                         (vector (list :expectToolAbsent absent
                                                       :expectTool (list :name present)
                                                       :text "preset reply")))
                                   :null-object nil :false-object :json-false)))
                        (unwind-protect
                            (progn
                              ;; Only an unchecked baseline defers the launch.
                              (should (eq (null tools) (null (launch 'web tools))))
                              (pichat-test-wait-until
                               (lambda ()
                                 (setq session pichat-current-session)
                                 (and session (not (memq session before))))
                               30 "verified preset model runtime")
                              (should (equal "pichat-fake/pichat-fake"
                                             (pichat-session-startup-model session)))
                              (should (equal "pichat-fake/pichat-fake"
                                             (cadr (member "--model" (pichat-session-rpc-command session)))))
                              (pichat-test-rpc-call session "set_auto_retry"
                                                    (list :enabled :json-false))
                              (pichat-test-rpc-call session "set_auto_compaction"
                                                    (list :enabled :json-false))
                              (pichat-test-prompt-and-wait session "preset case")
                              (should-not (plist-get (pichat-test-provider-status status) :error))
                              (pichat-test-assert-provider-script-consumed status))
                          (when session (pichat-rpc-stop session))))))))))))))

  (ert-deftest pichat-integration-mcp-discovery-uses-isolated-target ()
    (pichat-test-require-pi)
    (pichat-test-with-temp-dir project-dir
      (pichat-test-with-temp-dir agent-dir
        (let* ((python (or (executable-find "python3")
                           (ert-fail "MCP fixture needs python3")))
               (fixture (expand-file-name
                         "fixtures/mcp-server.py"
                         (file-name-directory (locate-library
                                               "pichat-test-integration"))))
               (process-environment
                (append (list "PI_OFFLINE=1" "PI_SKIP_VERSION_CHECK=1"
                              "PI_TELEMETRY=0"
                              (concat "PI_CODING_AGENT_DIR=" agent-dir))
                        process-environment))
               (transport (pichat-transport-resolve project-dir))
               (done nil) (result nil) cancel)
          (with-temp-file (expand-file-name "mcp.json" agent-dir)
            (insert (json-serialize
                     (list :mcpServers
                           (list :probe (list :command python
                                              :args (vector fixture)
                                              :exposure "direct"
                                              :toolExposure (list :other "hidden")))))))
          (unwind-protect
              (progn
                (setq cancel
                      (pichat-mcp-discovery-start
                       transport project-dir pichat-test-pi-executable
                       (lambda (servers errors)
                         (setq result (cons servers errors) done t))))
                (pichat-test-wait-until (lambda () done) 30
                                        "isolated Pi MCP discovery")
                (let* ((server (car (car result)))
                       (tools (plist-get server :tools)))
                  (should (equal "probe" (plist-get server :name)))
                  (should (plist-get (car tools) :eligible))
                  (should-not (plist-get (cadr tools) :eligible))
                  (should-not (plist-get (nth 2 tools) :eligible))
                  (should-not (plist-get (nth 3 tools) :eligible))
                  (should-not (cdr result))))
            (when cancel (funcall cancel)))))))

  (ert-deftest pichat-integration-codemode-nested-tool-completes-live ()
    (pichat-test-with-integration-session
        (session :no-session t :tools "codemode,read"
                 :extensions (list "builtin:codemode")
                 :settings '(:codemode (:mode "only"))
                 :script '(:turns [(:toolCall
                                    (:id "codemode-1" :name "codemode"
                                     :arguments
                                     (:code "const result = await tools.read({path: 'sample.txt'}); text(result);")))
                                   (:expectContextIncludes "nested contents"
                                    :delayMs 800 :text "nested call complete")]))
      (let ((pichat-chat-stop-session-on-kill nil)
            buffer)
        (unwind-protect
            (progn
              (with-temp-file (expand-file-name "sample.txt" project-dir)
                (insert "nested contents"))
              (setq buffer (pichat-chat-open session))
              (let ((settled (pichat-test-count-raw-events session "agent_settled")))
                (with-current-buffer buffer
                  (goto-char (point-max))
                  (insert "run codemode")
                  (pichat-chat-send-input))
                (pichat-test-wait-until
                 (lambda ()
                   (with-current-buffer buffer
                     (let ((nested (gethash "codemode-1/1"
                                            (pichat-live-draft-tools
                                             pichat-chat--live-draft))))
                       (and nested
                            (eq 'done (pichat-transcript-content-status nested))
                            (equal "codemode-1"
                                   (pichat-transcript-content-parent-tool-call-id nested))))))
                 12 "completed nested tool in the live draft")
                (pichat-test-wait-for-raw-event session "agent_settled" 15 settled))
              (let* ((events (pichat-test-recent-rpc-events session))
                     (nested-start
                      (cl-find-if
                       (lambda (event)
                         (and (equal "tool_execution_start" (plist-get event :type))
                              (equal "codemode-1" (plist-get event :parentToolCallId))))
                       events))
                     (nested-end
                      (cl-find-if
                       (lambda (event)
                         (and (equal "tool_execution_end" (plist-get event :type))
                              (equal (plist-get nested-start :toolCallId)
                                     (plist-get event :toolCallId))))
                       events)))
                (should nested-start)
                (should (equal "read" (plist-get nested-start :toolName)))
                (should nested-end)
                (should (equal "codemode-1" (plist-get nested-end :parentToolCallId)))
                (should (numberp (plist-get nested-end :durationMs)))
                (should-not (plist-get nested-end :isError)))
              (with-current-buffer buffer
                (should (string-match-p "nested call complete"
                                        (pichat-test-buffer-text buffer)))))
          (when (buffer-live-p buffer) (kill-buffer buffer))))))

  (ert-deftest pichat-integration-mutation-timing-requires-pre-execution-hook ()
    (let* ((specs
            '((:id "immediate-1" :mode "immediate"
               :before "before-immediate-1" :content "after-immediate-1")
              (:id "immediate-2" :mode "immediate"
               :before "before-immediate-2" :content "after-immediate-2")
              (:id "immediate-3" :mode "immediate"
               :before "before-immediate-3" :content "after-immediate-3")
              (:id "delayed" :mode "delayed"
               :before "before-delayed" :content "after-delayed"
               :startReleasePath "delayed-start.release")
              (:id "failed" :mode "fail"
               :before "before-failed" :content "unused")
              (:id "external" :mode "external-window"
               :before "before-external" :content "tool-external"
               :startReleasePath "external-start.release"
               :endReleasePath "external-end.release")))
           (turns
            (vconcat
             (mapcan
              (lambda (spec)
                (let ((arguments
                       (list :path "timing.txt"
                             :mode (plist-get spec :mode)
                             :content (plist-get spec :content)
                             :startReleasePath (plist-get spec :startReleasePath)
                             :endReleasePath (plist-get spec :endReleasePath))))
                  (list
                   (list :toolCall
                         (list :id (plist-get spec :id)
                               :name "pichat_timing_mutate"
                               :arguments arguments))
                   (list :text (format "completed:%s" (plist-get spec :id))))))
              specs))))
      (pichat-test-with-integration-session
          (session :no-session t
                   :extensions (list pichat-test-mutation-timing-extension)
                   :script (list :turns turns))
        (let ((path (expand-file-name "timing.txt" project-dir))
              (paths (make-hash-table :test #'equal))
              (at-start (make-hash-table :test #'equal))
              (at-end (make-hash-table :test #'equal))
              (end-events (make-hash-table :test #'equal)))
          (cl-labels
              ((read-target ()
                 (with-temp-buffer
                   (insert-file-contents path)
                   (buffer-string)))
               (run (spec &optional external-p)
                 (with-temp-file path (insert (plist-get spec :before)))
                 (let ((settled
                        (pichat-test-count-raw-events session "agent_settled")))
                   (pichat-test-rpc-call
                    session "prompt"
                    (list :message (format "run:%s" (plist-get spec :id))))
                   (when external-p
                     (pichat-test-wait-until
                      (lambda ()
                        (and (file-exists-p path)
                             (equal "tool-external" (read-target))))
                      4 "timing tool to open its post-mutation window")
                     (with-temp-file path (insert "external-change"))
                     ;; The tool cannot finish until the external write is done.
                     (with-temp-file (expand-file-name
                                      (plist-get spec :endReleasePath) project-dir)
                       (insert "release")))
                   (pichat-test-wait-for-raw-event
                    session "agent_settled" 8 settled))))
            (pichat-on
             'rpc-event
             (lambda (_session _event payload)
               (let* ((raw (plist-get payload :raw))
                      (type (plist-get raw :type))
                      (id (plist-get raw :toolCallId)))
                 (when (and (stringp id)
                            (equal "pichat_timing_mutate"
                                   (plist-get raw :toolName)))
                   (pcase type
                     ("tool_execution_start"
                      (let* ((args (plist-get raw :args))
                             (release (plist-get args :startReleasePath)))
                        (puthash id (plist-get args :path) paths)
                        ;; Immediate execution races with RPC delivery.  Do not
                        ;; read concurrently and assume an atomic old/new value.
                        ;; Gated tools cannot write until this observer releases
                        ;; them; the failing tool never writes at all.
                        (when (or release (equal "fail" (plist-get args :mode)))
                          (puthash id (read-target) at-start))
                        (when release
                          (with-temp-file (expand-file-name release project-dir)
                            (insert "release")))))
                     ("tool_execution_end"
                      (puthash id (read-target) at-end)
                      (puthash id raw end-events))))))
             session)
            (dolist (spec specs)
              (run spec (equal "external" (plist-get spec :id))))

            ;; Only Pi's in-process tool_call hook guarantees pre-state for
            ;; immediate execution.  RPC observers have no pre-execution barrier
            ;; and a concurrent file read need not be an atomic old/new snapshot.
            (dolist (spec (seq-take specs 3))
              (let* ((id (plist-get spec :id))
                     (event (gethash id end-events))
                     (details (plist-get (plist-get event :result) :details)))
                (should (equal (plist-get spec :before)
                               (plist-get details :preflightText)))
                (should (equal (plist-get spec :content)
                               (gethash id at-end)))))

            ;; A tool-specific handshake, not RPC delivery or a fixed sleep,
            ;; guarantees this observer reads before the delayed tool writes.
            (should (equal "before-delayed" (gethash "delayed" at-start)))
            (should (equal "after-delayed" (gethash "delayed" at-end)))
            (should
             (equal "before-delayed"
                    (plist-get
                     (plist-get (plist-get (gethash "delayed" end-events)
                                           :result)
                                :details)
                     :preflightText)))

            ;; Failed execution must not be presented as a mutation.
            (should (equal "before-failed" (gethash "failed" at-start)))
            (should (equal "before-failed" (gethash "failed" at-end)))
            (should (plist-get (gethash "failed" end-events) :isError))

            ;; Hold completion until the external write has finished: end state
            ;; cannot be attributed solely to the tool, even with a start/end pair.
            (should (equal "before-external" (gethash "external" at-start)))
            (should (equal "external-change" (gethash "external" at-end)))
            (should-not (plist-get (gethash "external" end-events) :isError))
            (should (= 6 (hash-table-count paths)))
            (dolist (spec specs)
              (should (equal "timing.txt" (gethash (plist-get spec :id) paths)))))))))

  (ert-deftest pichat-integration-get-state-uses-real-pi-and-fake-model ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :script '(:turns []))
      (let* ((response (pichat-test-rpc-call session "get_state"))
             (data (plist-get response :data))
             (model (plist-get data :model)))
        (should (equal "pichat-fake" (plist-get model :provider)))
        (should (equal "pichat-fake" (plist-get model :id)))
        (should (eq (pichat-session-state session) 'idle)))))

  (ert-deftest pichat-integration-context-usage-refreshes-at-each-tool-turn ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :extensions (list pichat-test-bridge-extension)
                 ;; The body (re)defines the tool; startup needs it registered.
                 :preset 'manual :selection '(:builtins nil :emacs ("pichat-test-usage-echo"))
                 :before-start (pichat-define-tool pichat-test-usage-echo () "placeholder")
                 :script '(:turns
                           [(:toolCall
                             (:id "usage-tool-1"
                              :name "pichat-test-usage-echo"
                              :arguments (:value "observed"))
                             :usage (:input 100 :output 10))
                            (:expectContextIncludes "usage-result: observed"
                             :text "usage complete"
                             :delayMs 400
                             :usage (:input 300 :output 20))]))
      (let ((pichat-chat-stop-session-on-kill nil)
            stats-responses
            buffer handler)
        (pichat-define-tool pichat-test-usage-echo
            (:label "Usage Echo"
             :description "Return a deterministic context-usage marker"
             :parameters
             (:type "object"
              :properties (:value (:type "string"))
              :required ["value"]))
          (format "usage-result: %s" (plist-get params :value)))
        (setq handler
              (lambda (event-session _event plist)
                (let ((response (plist-get plist :response)))
                  (when (and (eq event-session session)
                             (equal "get_session_stats"
                                    (plist-get response :command))
                             (plist-get response :success))
                    (setq stats-responses
                          (append
                           stats-responses
                           (list
                            (list
                             :usage
                             (plist-get (plist-get response :data)
                                        :contextUsage)
                             :state (pichat-session-state session)))))))))
        (unwind-protect
            (progn
              (pichat-on 'response-received handler session)
              (setq buffer (pichat-chat-open session))
              (pichat-test-chat-send-and-wait
               session buffer "measure each tool turn" 8)
              (pichat-test-wait-until
               (lambda ()
                 (and (= 2 (length stats-responses))
                      (with-current-buffer buffer
                        (not pichat-chat--stats-in-flight))))
               4 "two bounded context-usage refreshes")
              (let* ((first (car stats-responses))
                     (second (cadr stats-responses))
                     (first-tokens
                      (plist-get (plist-get first :usage) :tokens))
                     (second-tokens
                      (plist-get (plist-get second :usage) :tokens)))
                (should (eq 'running (plist-get first :state)))
                (should (numberp first-tokens))
                (should (numberp second-tokens))
                (should (> second-tokens first-tokens))
                (should (equal (plist-get second :usage)
                               (pichat-session-context-usage session)))))
          (when handler (pichat-off 'response-received handler session))
          (when (buffer-live-p buffer) (kill-buffer buffer))))))

  (ert-deftest pichat-integration-compaction-clears-then-restores-context-usage ()
    (pichat-test-with-integration-session
        (session
         :settings '(:compaction
                     (:enabled t :reserveTokens 1000 :keepRecentTokens 100))
         :script '(:turns
                   [(:text "history one" :usage (:input 500 :output 20))
                    (:text "history two" :usage (:input 700 :output 20))
                    (:text "compacted summary" :usage (:input 200 :output 30))
                    (:text "after compaction" :usage (:input 150 :output 15))]))
      (let ((pichat-chat-stop-session-on-kill nil)
            buffer)
        (unwind-protect
            (progn
              (setq buffer (pichat-chat-open session))
              (pichat-test-chat-send-and-wait
               session buffer (concat "first history " (make-string 2000 ?a)) 8)
              (pichat-test-wait-until
               (lambda ()
                 (with-current-buffer buffer
                   (not pichat-chat--stats-in-flight)))
               3 "first turn stats")
              (pichat-test-chat-send-and-wait
               session buffer (concat "second history " (make-string 2000 ?b)) 8)
              (pichat-test-wait-until
               (lambda ()
                 (with-current-buffer buffer
                   (not pichat-chat--stats-in-flight)))
               3 "second turn stats")
              (should
               (numberp
                (plist-get (pichat-session-context-usage session) :tokens)))
              (pichat-test-rpc-call session "compact" nil 8)
              (pichat-test-wait-until
               (lambda ()
                 (let ((usage (pichat-session-context-usage session)))
                   (and usage
                        (null (plist-get usage :tokens))
                        (null (plist-get usage :percent))
                        (with-current-buffer buffer
                          (not pichat-chat--stats-in-flight)))))
               4 "unknown context usage after compaction")
              (with-current-buffer buffer
                (should (string-match-p
                         (regexp-quote "Context unknown ?/128k")
                         (pichat-chat--header-text session (selected-window)))))
              (pichat-test-chat-send-and-wait
               session buffer "measure after compaction" 8)
              (pichat-test-wait-until
               (lambda ()
                 (numberp
                  (plist-get (pichat-session-context-usage session) :tokens)))
               4 "numeric post-compaction context usage"))
          (when (buffer-live-p buffer) (kill-buffer buffer))))))

  (ert-deftest pichat-integration-failed-compaction-keeps-context-usage ()
    (pichat-test-with-integration-session
        (session
         :settings '(:compaction
                     (:enabled t :reserveTokens 1000 :keepRecentTokens 100))
         :script '(:turns
                   [(:text "failure history one"
                     :usage (:input 500 :output 20))
                    (:text "failure history two"
                     :usage (:input 700 :output 20))
                    (:error "compaction summary failed")]))
      (let ((pichat-chat-stop-session-on-kill nil)
            (stats-count 0)
            response-handler buffer)
        (setq response-handler
              (lambda (_session _event plist)
                (when (equal "get_session_stats"
                             (plist-get (plist-get plist :response) :command))
                  (cl-incf stats-count))))
        (unwind-protect
            (progn
              (pichat-on 'response-received response-handler session)
              (setq buffer (pichat-chat-open session))
              (pichat-test-chat-send-and-wait
               session buffer (concat "failure history "
                                      (make-string 2000 ?x)) 8)
              (pichat-test-chat-send-and-wait
               session buffer (concat "more failure history "
                                      (make-string 2000 ?y)) 8)
              (pichat-test-wait-until
               (lambda ()
                 (with-current-buffer buffer
                   (not pichat-chat--stats-in-flight)))
               3 "pre-failure context usage")
              (let ((usage-before
                     (copy-tree (pichat-session-context-usage session)))
                    (stats-before stats-count)
                    failed-result)
                (pichat-rpc-send
                 session "compact" nil
                 (lambda (response _session)
                   (setq failed-result (list :success response)))
                 (lambda (response _session)
                   (setq failed-result (list :failure response))))
                (pichat-test-wait-until
                 (lambda () failed-result) 8 "failed compaction response")
                (should (plist-get failed-result :failure))
                (let ((event
                       (pichat-test-wait-for-raw-event
                        session "compaction_end" 4)))
                  (should (string-match-p
                           "compaction summary failed"
                           (or (plist-get event :errorMessage) ""))))
                (should (equal usage-before
                               (pichat-session-context-usage session)))
                (should (= stats-before stats-count))))
          (when response-handler
            (pichat-off 'response-received response-handler session))
          (when (buffer-live-p buffer) (kill-buffer buffer))))))

  (ert-deftest pichat-integration-stats-recovers-after-provider-failure ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :script '(:turns
                           [(:error "intentional usage failure"
                             :usage (:input 20 :output 1))
                            (:text "recovered usage"
                             :usage (:input 80 :output 10))]))
      (let ((pichat-chat-stop-session-on-kill nil)
            buffer)
        (unwind-protect
            (progn
              (setq buffer (pichat-chat-open session))
              (pichat-test-chat-send-and-wait session buffer "fail once" 8)
              (pichat-test-wait-until
               (lambda ()
                 (with-current-buffer buffer
                   (not pichat-chat--stats-in-flight)))
               3 "failed-run stats coordinator release")
              (pichat-test-chat-send-and-wait session buffer "recover" 8)
              (pichat-test-wait-until
               (lambda ()
                 (and (numberp
                       (plist-get (pichat-session-context-usage session)
                                  :tokens))
                      (with-current-buffer buffer
                        (not pichat-chat--stats-in-flight))))
               3 "post-failure context usage refresh"))
          (when (buffer-live-p buffer) (kill-buffer buffer))))))

  (ert-deftest pichat-integration-archive-capability-provenance-and-relations ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :extensions (list pichat-test-archive-extension)
                 :script '(:turns []))
      (let* ((commands-response (pichat-test-rpc-call session "get_commands"))
             (commands (plist-get (plist-get commands-response :data) :commands))
             (marker (cl-find-if
                      (lambda (command)
                        (equal "pi-archive-status-v1" (plist-get command :name)))
                      commands))
             capability failure recent info relations)
        (should marker)
        (should (equal "extension" (plist-get marker :source)))
        (should (equal (file-truename pichat-test-archive-extension)
                       (file-truename
                        (or (plist-get (plist-get marker :sourceInfo) :path)
                            (plist-get marker :path)))))
        (pichat-archive-discover
         session (current-buffer)
         (lambda (value) (setq capability value))
         (lambda (value) (setq failure value)))
        (pichat-test-wait-until (lambda () (or capability failure)) 5
                                "real-Pi archive capability discovery")
        (should capability)
        (should-not failure)
        (should (equal (file-truename pichat-test-archive-extension)
                       (file-truename (plist-get capability :source))))
        (should (equal (pichat-archive-standard-database)
                       (pichat-archive--normalize-path
                        (plist-get (plist-get capability :status) :database))))
        (pichat-archive-request
         capability 'recent '(:cwd "/fixture/project" :limit 10)
         (lambda (value) (setq recent value))
         (lambda (value) (setq failure value)))
        (pichat-test-wait-until (lambda () (or recent failure)) 5
                                "real-Pi archive recent sessions")
        (should (= 1 (length recent)))
        (let ((child (car recent)))
          (should (equal "Continue archive child work"
                         (plist-get child :branch-first-user-prompt)))
          (should (equal "Continue archive child work"
                         (plist-get child :display-title)))
          (should (equal "archive-parent"
                         (plist-get child :parent-session-id)))
          (should (eq 'resolved (plist-get child :parent-resolution)))
          (should (= 0 (plist-get child :child-count))))
        (setq failure nil)
        (pichat-archive-request
         capability 'session-info '(:id "archive-child")
         (lambda (value) (setq info value))
         (lambda (value) (setq failure value)))
        (pichat-test-wait-until (lambda () (or info failure)) 5
                                "real-Pi archive session-info")
        (should (eq 'observed (plist-get info :fork-point-status)))
        (should (equal "selected-entry" (plist-get info :selected-entry-id)))
        (should (equal (plist-get (car recent) :display-title)
                       (plist-get info :display-title)))
        (should (equal (plist-get (car recent) :parent-session-id)
                       (plist-get info :parent-session-id)))
        (should (= (plist-get (car recent) :child-count)
                   (plist-get info :child-count)))
        (setq failure nil)
        (pichat-archive-request
         capability 'relations
         '(:id "archive-child" :direction "both" :limit 20)
         (lambda (value) (setq relations value))
         (lambda (value) (setq failure value)))
        (pichat-test-wait-until (lambda () (or relations failure)) 5
                                "real-Pi archive relations")
        (should (= 1 (length relations)))
        (should (eq 'resolved
                    (plist-get (car relations) :parent-resolution)))
        (let ((parent (plist-get (car relations) :related-session)))
          (should (equal "archive-parent" (plist-get parent :session-id)))
          (should (equal "Archive parent" (plist-get parent :display-title)))
          (should (eq 'none (plist-get parent :parent-resolution)))
          (should (= 1 (plist-get parent :child-count))))
        (let (opened)
          (cl-letf (((symbol-function 'pichat-sessions-open-file-independently)
                     (lambda (file &rest keys)
                       (setq opened (list file (plist-get keys :cwd)
                                          (plist-get keys :display-function)))))
                    ((symbol-function 'pichat-sessions-switch-file)
                     (lambda (&rest _args)
                       (ert-fail "Archive load replaced the active runtime"))))
            (pichat-consult-load-session
             (pichat-consult--relation-candidate
              (car relations) capability (car recent) nil)))
          (should (equal (list "/fixture/sessions/archive-parent.jsonl"
                               "/fixture/project"
                               pichat-sessions-display-chat-function)
                         opened))))))

  (ert-deftest pichat-integration-custom-archive-fixture-does-not-advertise-marker ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :extensions (list pichat-test-archive-custom-extension)
                 :script '(:turns []))
      (let* ((response (pichat-test-rpc-call session "get_commands"))
             (commands (plist-get (plist-get response :data) :commands)))
        (should (cl-find-if
                 (lambda (command)
                   (equal "pi-archive-custom-status" (plist-get command :name)))
                 commands))
        (should-not
         (cl-find-if
          (lambda (command)
            (equal "pi-archive-status-v1" (plist-get command :name)))
          commands)))))

  (ert-deftest pichat-integration-steer-follow-up-and-queue-modes-round-trip-through-pi ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :script '(:turns
                           [(:expectContextIncludes "initial prompt"
                             :text "initial" :delayMs 150)
                            (:expectContextIncludes "steer message" :text "steered")
                            (:expectContextIncludes "follow-up message" :text "followed")]))
      (pichat-test-rpc-call session "set_steering_mode" (list :mode "all"))
      (pichat-test-rpc-call session "set_follow_up_mode" (list :mode "one-at-a-time"))
      (let ((settled (pichat-test-count-raw-events session "agent_settled")))
        (should (equal "started"
                       (plist-get (plist-get
                                   (pichat-test-rpc-call
                                    session "prompt" (list :message "initial prompt"))
                                   :data) :disposition)))
        (pichat-test-wait-for-raw-event session "agent_start")
        (dolist (command '(("steer" . "steer message")
                           ("follow_up" . "follow-up message")))
          (should (equal "queued"
                         (plist-get (plist-get
                                     (pichat-test-rpc-call
                                      session (car command)
                                      (list :message (cdr command)))
                                     :data) :disposition))))
        (pichat-test-wait-for-raw-event session "agent_settled" 8 settled))
      (let* ((state (plist-get (pichat-test-rpc-call session "get_state") :data))
             (messages (plist-get (plist-get
                                   (pichat-test-rpc-call session "get_messages") :data)
                                  :messages))
             (users (mapcar #'pichat-render-message-text
                            (cl-remove-if-not
                             (lambda (message) (equal "user" (plist-get message :role)))
                             messages))))
        (should (equal "all" (plist-get state :steeringMode)))
        (should (equal "one-at-a-time" (plist-get state :followUpMode)))
        (should (equal '("initial prompt" "steer message" "follow-up message") users)))))

  (ert-deftest pichat-integration-prompt-disposition-reports-queued-during-run ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :script '(:turns [(:text "first" :delayMs 700)
                                   (:expectContextIncludes "queued prompt"
                                    :text "second")]))
      (let ((settled (pichat-test-count-raw-events session "agent_settled")))
        (should (equal "started"
                       (plist-get (plist-get
                                   (pichat-test-rpc-call
                                    session "prompt" (list :message "first prompt"))
                                   :data) :disposition)))
        (pichat-test-wait-for-raw-event session "agent_start")
        (should (equal "queued"
                       (plist-get (plist-get
                                   (pichat-test-rpc-call
                                    session "prompt"
                                    (list :message "queued prompt"
                                          :streamingBehavior "followUp"))
                                   :data) :disposition)))
        (pichat-test-wait-for-raw-event session "agent_settled" 8 settled))))

  ;; Prompts sent with streamingBehavior "followUp" by PiChat itself rather
  ;; than the chat input (job-chain finish notifications).  Each case records
  ;; Pi's disposition and where the prompt lands in the conversation.

  (defun pichat-test--follow-up-prompt (session message)
    "Send MESSAGE to SESSION as a followUp prompt; return (OK . DATA-OR-RESPONSE)."
    (let (result)
      (pichat-rpc-prompt session message nil "followUp"
                         (lambda (response _session)
                           (setq result (cons t (plist-get response :data))))
                         (lambda (response _session)
                           (setq result (cons nil response))))
      (pichat-test-wait-until (lambda () result) 5 "followUp prompt response")))

  (defun pichat-test--user-texts (session)
    "Return the text of SESSION's user messages, each truncated to 40 chars."
    (mapcar (lambda (message)
              (truncate-string-to-width (pichat-render-message-text message) 40))
            (cl-remove-if-not
             (lambda (message) (equal "user" (plist-get message :role)))
             (plist-get (plist-get (pichat-test-rpc-call session "get_messages")
                                   :data)
                        :messages))))

  (ert-deftest pichat-integration-follow-up-prompt-queues-during-auto-retry ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :settings '(:retry (:enabled t :maxRetries 3 :baseDelayMs 1000))
                 :script '(:turns [(:error "WebSocket error")
                                   (:text "recovered")
                                   (:expectContextIncludes "notice during retry"
                                    :text "notice reply")]))
      (pichat-test-rpc-call session "set_auto_retry" '(:enabled t))
      (let ((settled (pichat-test-count-raw-events session "agent_settled")))
        (pichat-test-rpc-call session "prompt" (list :message "retry me"))
        (pichat-test-wait-for-raw-event session "auto_retry_start" 8)
        (should (equal '(t :disposition "queued")
                       (pichat-test--follow-up-prompt session "notice during retry")))
        (pichat-test-wait-for-raw-event session "agent_settled" 10 settled)
        (should (= (1+ settled) (pichat-test-count-raw-events session "agent_settled"))))
      (should (equal '("retry me" "notice during retry")
                     (pichat-test--user-texts session)))))

  (ert-deftest pichat-integration-follow-up-prompt-runs-after-exhausted-retry ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :settings '(:retry (:enabled t :maxRetries 1 :baseDelayMs 1000))
                 :script '(:turns [(:error "WebSocket error")
                                   (:error "WebSocket error")
                                   (:expectContextIncludes "notice after failure"
                                    :text "notice reply")]))
      (pichat-test-rpc-call session "set_auto_retry" '(:enabled t))
      (let ((settled (pichat-test-count-raw-events session "agent_settled")))
        (pichat-test-rpc-call session "prompt" (list :message "retry me"))
        (pichat-test-wait-for-raw-event session "auto_retry_start" 8)
        (should (equal '(t :disposition "queued")
                       (pichat-test--follow-up-prompt session "notice after failure")))
        (pichat-test-wait-for-raw-event session "agent_settled" 10 settled))
      (should (equal '("retry me" "notice after failure")
                     (pichat-test--user-texts session)))))

  (ert-deftest pichat-integration-follow-up-prompt-queues-during-threshold-compaction ()
    (pichat-test-with-integration-session
        (session :settings '(:compaction
                             (:enabled t :reserveTokens 1000 :keepRecentTokens 100))
                 :script '(:turns [(:text "h1" :usage (:input 500 :output 20))
                                   (:text "h2" :usage (:input 127500 :output 20))
                                   (:text "summary" :delayMs 1000)
                                   (:expectContextIncludes "notice during compaction"
                                    :text "notice reply")]))
      (pichat-test-prompt-and-wait session (concat "one " (make-string 2000 ?a)))
      (pichat-test-rpc-call session "set_auto_compaction" '(:enabled t))
      (let ((settled (pichat-test-count-raw-events session "agent_settled")))
        (pichat-test-rpc-call session "prompt"
                              (list :message (concat "two " (make-string 2000 ?b))))
        (pichat-test-wait-for-raw-event session "compaction_start" 8)
        (should (plist-get (plist-get (pichat-test-rpc-call session "get_state") :data)
                           :isCompacting))
        (should (equal '(t :disposition "queued")
                       (pichat-test--follow-up-prompt session "notice during compaction")))
        (pichat-test-wait-for-raw-event session "agent_settled" 10 settled)
        (should (= (1+ settled) (pichat-test-count-raw-events session "agent_settled"))))
      (should (equal "notice during compaction"
                     (car (last (pichat-test--user-texts session)))))))

  (ert-deftest pichat-integration-follow-up-prompt-queues-during-overflow-compaction ()
    (pichat-test-with-integration-session
        (session :settings '(:compaction
                             (:enabled t :reserveTokens 1000 :keepRecentTokens 100))
                 :script '(:turns [(:text "h1") (:text "h2")
                                   (:error "maximum context length exceeded")
                                   (:text "summary" :delayMs 1000)
                                   (:text "after overflow")
                                   (:expectContextIncludes "notice during overflow"
                                    :text "notice reply")]))
      (pichat-test-prompt-and-wait session (concat "one " (make-string 5000 ?a)))
      (pichat-test-prompt-and-wait session (concat "two " (make-string 5000 ?b)))
      (pichat-test-rpc-call session "set_auto_compaction" '(:enabled t))
      (let ((settled (pichat-test-count-raw-events session "agent_settled")))
        (pichat-test-rpc-call session "prompt" (list :message "overflow me"))
        (pichat-test-wait-for-raw-event session "compaction_start" 8)
        (should (equal '(t :disposition "queued")
                       (pichat-test--follow-up-prompt session "notice during overflow")))
        (pichat-test-wait-for-raw-event session "agent_settled" 10 settled))
      (should (equal '("overflow me" "notice during overflow")
                     (last (pichat-test--user-texts session) 2)))))

  (ert-deftest pichat-integration-follow-up-prompt-is-rejected-during-manual-compaction ()
    (pichat-test-with-integration-session
        (session :settings '(:compaction
                             (:enabled t :reserveTokens 1000 :keepRecentTokens 100))
                 :script '(:turns [(:text "h1" :usage (:input 500 :output 20))
                                   (:text "h2" :usage (:input 700 :output 20))
                                   (:text "summary" :delayMs 1000)
                                   (:expectContextIncludes "notice after compaction"
                                    :text "notice reply")]))
      (pichat-test-prompt-and-wait session (concat "one " (make-string 2000 ?a)))
      (pichat-test-prompt-and-wait session (concat "two " (make-string 2000 ?b)))
      (let ((ends (pichat-test-count-raw-events session "compaction_end"))
            compacted)
        (pichat-rpc-send session "compact" nil
                         (lambda (&rest _) (setq compacted 'ok))
                         (lambda (&rest _) (setq compacted 'failed)))
        (pichat-test-wait-for-raw-event session "compaction_start" 5)
        ;; Manual compaction runs outside an agent run: Pi is not streaming,
        ;; so a followUp prompt is refused rather than queued.
        (let ((state (plist-get (pichat-test-rpc-call session "get_state") :data))
              (result (pichat-test--follow-up-prompt session "notice during compaction")))
          (should (plist-get state :isCompacting))
          (should-not (plist-get state :isStreaming))
          (should-not (car result))
          (should (string-match-p "compaction is in progress"
                                  (plist-get (cdr result) :error))))
        (pichat-test-wait-for-raw-event session "compaction_end" 8 ends)
        (pichat-test-wait-until (lambda () compacted) 8 "compact response")
        (should (eq 'ok compacted)))
      (let ((settled (pichat-test-count-raw-events session "agent_settled")))
        (should (equal '(t :disposition "started")
                       (pichat-test--follow-up-prompt session "notice after compaction")))
        (pichat-test-wait-for-raw-event session "agent_settled" 8 settled))
      (should-not (member "notice during compaction" (pichat-test--user-texts session)))))

  (ert-deftest pichat-integration-chat-renders-follow-up-prompts-it-did-not-submit ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :script '(:turns [(:text "busy reply" :delayMs 700)
                                   (:expectContextIncludes "notice while busy"
                                    :text "reply to busy notice")
                                   (:expectContextIncludes "notice while idle"
                                    :text "reply to idle notice")]))
      (let ((pichat-chat-render-markdown nil)
            (pichat-chat-stop-session-on-kill nil)
            buffer)
        (unwind-protect
            (let ((settled (pichat-test-count-raw-events session "agent_settled")))
              (setq buffer (pichat-chat-open session))
              (with-current-buffer buffer
                (goto-char (point-max))
                (insert "user work")
                (pichat-chat-send-input))
              (pichat-test-wait-for-raw-event session "agent_start" 3)
              (should (equal '(t :disposition "queued")
                             (pichat-test--follow-up-prompt session "notice while busy")))
              (pichat-test-wait-until
               (lambda ()
                 (with-current-buffer buffer
                   (equal '(0 . 1) pichat-chat--queue-counts)))
               3 "chat to count the queued follow-up")
              (pichat-test-wait-for-raw-event session "agent_settled" 8 settled)
              (with-current-buffer buffer
                (pichat-chat--set-input-text "unsent draft"))
              (setq settled (pichat-test-count-raw-events session "agent_settled"))
              (should (equal '(t :disposition "started")
                             (pichat-test--follow-up-prompt session "notice while idle")))
              (pichat-test-wait-for-raw-event session "agent_settled" 8 settled)
              (pichat-test-wait-for-buffer-contains buffer "reply to idle notice")
              (let ((text (pichat-test-buffer-text buffer)))
                (should (string-match-p
                         (concat "user work\\(.\\|\n\\)*busy reply"
                                 "\\(.\\|\n\\)*notice while busy"
                                 "\\(.\\|\n\\)*reply to busy notice"
                                 "\\(.\\|\n\\)*notice while idle"
                                 "\\(.\\|\n\\)*reply to idle notice")
                         text)))
              (with-current-buffer buffer
                (should (equal '(0 . 0) pichat-chat--queue-counts))
                (should (equal "unsent draft" (pichat-chat--input-text)))))
          (when (buffer-live-p buffer) (kill-buffer buffer))))))

  (ert-deftest pichat-integration-chat-follow-up-delivers-across-settlement ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :script '(:turns [(:text "initial reply" :delayMs 700)
                                   (:expectContextIncludes "busy follow-up"
                                    :text "busy follow-up reply")
                                   (:expectContextIncludes "idle follow-up"
                                    :text "idle follow-up reply")]))
      (let ((pichat-chat-stop-session-on-kill nil)
            buffer)
        (unwind-protect
            (let ((settled (pichat-test-count-raw-events session "agent_settled")))
              (setq buffer (pichat-chat-open session))
              (pichat-rpc-prompt session "initial work")
              (pichat-test-wait-for-raw-event session "agent_start" 3)
              (with-current-buffer buffer
                (pichat-chat--set-input-text "unsent draft")
                ;; A cached idle state must not cause an overlapping run.
                (setf (pichat-session-streaming-p session) nil)
                (pichat-chat-follow-up "busy follow-up"))
              (pichat-test-wait-until
               (lambda ()
                 (with-current-buffer buffer
                   (equal '(0 . 1) pichat-chat--queue-counts)))
               3 "busy follow-up to enter Pi's queue")
              (pichat-test-wait-for-raw-event session "agent_settled" 8 settled)
              (setq settled (pichat-test-count-raw-events session "agent_settled"))
              (with-current-buffer buffer
                ;; Reproduce submitting after settlement with stale busy state,
                ;; as when Pi finishes while the follow-up minibuffer is open.
                (setf (pichat-session-streaming-p session) t)
                (pichat-chat-follow-up "idle follow-up"))
              (pichat-test-wait-for-raw-event session "agent_settled" 8 settled)
              (pichat-test-wait-for-buffer-contains buffer "idle follow-up reply")
              (should (equal '("initial work" "busy follow-up" "idle follow-up")
                             (pichat-test--user-texts session)))
              (let ((state (plist-get (pichat-test-rpc-call session "get_state") :data)))
                (should-not (plist-get state :isStreaming))
                (should (= 0 (plist-get state :pendingMessageCount))))
              (with-current-buffer buffer
                (should (equal '(0 . 0) pichat-chat--queue-counts))
                (should (equal "unsent draft" (pichat-chat--input-text)))))
          (when (buffer-live-p buffer) (kill-buffer buffer))))))

  (ert-deftest pichat-integration-simple-prompt-streams-through-real-pi ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :script '(:turns [(:text ["hel" "lo"])]))
      (pichat-test-prompt-and-wait session "say hello")
      (let* ((response (pichat-test-rpc-call session "get_messages"))
             (messages (plist-get (plist-get response :data) :messages))
             (assistant (cl-find-if (lambda (message)
                                      (equal "assistant" (plist-get message :role)))
                                    messages))
             (content (plist-get assistant :content))
             (text-block (cl-find-if (lambda (block)
                                       (equal "text" (plist-get block :type)))
                                     content)))
        (should assistant)
        (should (equal "hello" (plist-get text-block :text))))))

  (ert-deftest pichat-integration-chat-renders-rpc-deltas-before-message-end ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :script '(:turns [(:text ["hel" "lo"] :delayMs 150)]))
      (let ((pichat-chat-render-markdown nil)
            (pichat-chat-stop-session-on-kill nil)
            buffer)
        (unwind-protect
            (progn
              (setq buffer (pichat-chat-open session))
              (with-current-buffer buffer
                (goto-char (point-max))
                (insert "stream before end")
                (pichat-chat-send-input))
              (pichat-test-wait-until
               (lambda ()
                 (with-current-buffer buffer
                   (let* ((node
                           (cl-find 'assistant
                                    (pichat-live-draft-nodes
                                     pichat-chat--live-draft)
                                    :key #'pichat-transcript-node-role))
                          (content (and node
                                        (pichat-transcript-node-content node)))
                          (prose (cl-find 'prose content
                                          :key #'pichat-transcript-content-kind)))
                     (and prose
                          (equal "hel"
                                 (pichat-transcript-content-text prose))))))
               8 "first real-Pi text delta before completion")
              (should-not
               (cl-some
                (lambda (event)
                  (and (equal "message_end" (plist-get event :type))
                       (equal "assistant"
                              (plist-get (plist-get event :message) :role))))
                (pichat-test-recent-rpc-events session)))
              (with-current-buffer buffer
                (pichat-chat--flush-live-projection))
              (should (string-match-p "hel" (pichat-test-buffer-text buffer)))
              (pichat-test-wait-for-raw-event session "agent_settled" 8)
              (let ((updates
                     (cl-remove-if-not
                      (lambda (event)
                        (equal "message_update" (plist-get event :type)))
                      (pichat-test-recent-rpc-events session))))
                (should (equal '("text_start" "text_delta" "text_delta"
                                 "text_end")
                               (mapcar
                                (lambda (event)
                                  (plist-get
                                   (plist-get event :assistantMessageEvent)
                                   :type))
                                updates)))
                ;; Pi 0.84's JSON boundary strips both cumulative snapshots.
                (when (string-match-p "0\\.84"
                                      (pichat-test-pi-version))
                  (should-not (cl-some
                               (lambda (event) (plist-member event :message))
                               updates))
                  (should-not
                   (cl-some
                    (lambda (event)
                      (plist-member (plist-get event :assistantMessageEvent)
                                    :partial))
                    updates)))))
          (when (buffer-live-p buffer)
            (kill-buffer buffer))))))

  (ert-deftest pichat-integration-chat-send-input-renders-user-and-assistant ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :script '(:turns [(:text ["hel" "lo"])]))
      (let ((pichat-chat-render-markdown nil)
            (pichat-chat-stop-session-on-kill nil)
            buffer)
        (unwind-protect
            (progn
              (setq buffer (pichat-chat-open session))
              (pichat-test-chat-send-and-wait session buffer "say hello")
              (with-current-buffer buffer
                (let ((text (buffer-substring-no-properties (point-min) (point-max))))
                  (should (string-match-p (regexp-quote "say hello") text))
                  (should (string-match-p (regexp-quote "hello") text))
                  (should (pichat-chat--prompt-live-p))
                  (should (string-empty-p (pichat-chat--input-text))))))
          (when (buffer-live-p buffer)
            (kill-buffer buffer))))))

  (ert-deftest pichat-integration-chat-image-attachment-reaches-real-pi-context ()
    ;; Pi 0.87 validates and normalizes images before provider dispatch, so use
    ;; actual PNG bytes rather than the historical text-only placeholder.
    (let* ((encoded
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")
           (raw (base64-decode-string encoded)))
      (pichat-test-with-integration-session
          (session :no-session t
                   :script (list :turns
                                 (vector
                                  (list :expectContextIncludes
                                        (vector "\"mimeType\":\"image/png\""
                                                encoded)
                                        :text "image received"))))
        (let ((pichat-chat-render-markdown nil)
              (pichat-chat-stop-session-on-kill nil)
              (path (expand-file-name "phase-seven.png" default-directory))
              buffer)
          (with-temp-file path
            (set-buffer-multibyte nil)
            (insert raw))
          (unwind-protect
              (progn
                (setq buffer (pichat-chat-open session))
                (with-current-buffer buffer
                  (pichat-chat-attach-image-file path)
                  (should (= 1 (length pichat-chat--pending-attachments))))
                (pichat-test-chat-send-and-wait
                 session buffer "describe attachment")
                (with-current-buffer buffer
                  (should-not pichat-chat--pending-attachments)
                  (should (zerop (hash-table-count
                                  pichat-chat--in-flight-attachments)))
                  (should-not (assq 'attachments pichat-chat--status-lines))
                  (should (string-match-p
                           "image received" (pichat-test-buffer-text buffer)))))
            (when (buffer-live-p buffer) (kill-buffer buffer)))))))

  (ert-deftest pichat-integration-chat-repeated-prompts-append-transcript ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :script '(:turns [(:text "first answer") (:text "second answer")]))
      (let ((pichat-chat-render-markdown nil)
            (pichat-chat-stop-session-on-kill nil)
            buffer)
        (unwind-protect
            (progn
              (setq buffer (pichat-chat-open session))
              (pichat-test-chat-send-and-wait session buffer "first prompt")
              (pichat-test-chat-send-and-wait session buffer "second prompt")
              (with-current-buffer buffer
                (let ((text (buffer-substring-no-properties (point-min) (point-max))))
                  (should (string-match-p (regexp-quote "first prompt") text))
                  (should (string-match-p (regexp-quote "first answer") text))
                  (should (string-match-p (regexp-quote "second prompt") text))
                  (should (string-match-p (regexp-quote "second answer") text))
                  (should (= 1 (pichat-test-count-substring "first prompt" text)))
                  (should (= 1 (pichat-test-count-substring "second prompt" text)))
                  (should (< (string-match-p (regexp-quote "first answer") text)
                             (string-match-p (regexp-quote "second prompt") text))))))
          (when (buffer-live-p buffer)
            (kill-buffer buffer))))))

  (ert-deftest pichat-integration-bridge-rejects-invalid-tool-definitions ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :extensions (list pichat-test-bridge-extension)
                 :script '(:turns [(:expectToolAbsent "invalid tool" :text "safe")]))
      (let ((pichat-chat-stop-session-on-kill nil)
            buffer)
        (unwind-protect
            (progn
              (setq buffer (pichat-chat-open session))
              (cl-letf (((symbol-function 'pichat-tool-bridge-definitions-json)
                         (lambda (&rest _)
                           "{\"protocolVersion\":1,\"tools\":[{\"name\":\"invalid tool\"}]}")))
                (pichat-test-prompt-and-wait session "validate tools"))
              (with-current-buffer buffer
                (should (equal "sync-error:invalid-tool-definition"
                               (gethash "pichat-bridge"
                                        pichat-chat--extension-statuses)))))
          (when (buffer-live-p buffer) (kill-buffer buffer))))))

  (ert-deftest pichat-integration-bridge-rejects-malformed-instructions ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :extensions (list pichat-test-bridge-extension)
                 :script '(:turns [(:expectToolAbsent "pichat-test-guided" :text "safe")
                                   (:expectToolAbsent "pichat-test-guided" :text "still safe")]))
      (let ((pichat-chat-stop-session-on-kill nil)
            buffer)
        (unwind-protect
            (progn
              (setq buffer (pichat-chat-open session))
              (dolist (instructions '("42" "\"  \""))
                (cl-letf (((symbol-function 'pichat-tool-bridge-definitions-json)
                           (lambda (&rest _)
                             (format "{\"protocolVersion\":1,\"tools\":[{\"name\":\"pichat-test-guided\",\"instructions\":%s}]}"
                                     instructions))))
                  (pichat-test-prompt-and-wait session "validate instructions"))
                (with-current-buffer buffer
                  (should (equal "sync-error:invalid-tool-definition"
                                 (gethash "pichat-bridge"
                                          pichat-chat--extension-statuses))))))
          (when (buffer-live-p buffer) (kill-buffer buffer))))))

  (ert-deftest pichat-integration-bridge-refreshes-tool-prompt-guidelines ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :extensions (list pichat-test-bridge-extension)
                 ;; The body (re)defines the tool; startup needs it registered.
                 :preset 'manual :selection '(:builtins nil :emacs ("pichat-test-guided"))
                 :before-start (pichat-define-tool pichat-test-guided () "placeholder")
                 :script '(:turns
                           [(:expectTool (:name "pichat-test-guided")
                             :expectContextIncludes "Prefer unsaved Emacs buffers"
                             :text "first guideline")
                            (:expectTool (:name "pichat-test-guided")
                             :expectContextIncludes "Prefer saved Emacs buffers"
                             :text "changed guideline")]))
      (let ((pichat-chat-stop-session-on-kill nil)
            buffer)
        (unwind-protect
            (progn
              (pichat-define-tool pichat-test-guided
                  (:description "Read a buffer" :instructions "Prefer unsaved Emacs buffers")
                "ok")
              (setq buffer (pichat-chat-open session))
              (pichat-test-prompt-and-wait session "first guidance")
              (pichat-define-tool pichat-test-guided
                  (:description "Read a buffer" :instructions "Prefer saved Emacs buffers")
                "ok")
              (pichat-test-prompt-and-wait session "updated guidance")
              (with-current-buffer buffer
                (should (equal "synchronized:1"
                               (gethash "pichat-bridge"
                                        pichat-chat--extension-statuses)))))
          (when (buffer-live-p buffer) (kill-buffer buffer))))))

  (ert-deftest pichat-integration-bridge-refreshes-changed-tool-schema ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :extensions (list pichat-test-bridge-extension)
                 ;; The body (re)defines the tool; startup needs it registered.
                 :preset 'manual :selection '(:builtins nil :emacs ("pichat-test-changing"))
                 :before-start (pichat-define-tool pichat-test-changing () "placeholder")
                 :script '(:turns
                           [(:expectTool
                             (:name "pichat-test-changing"
                              :parameters (:type "object"
                                           :properties (:value (:type "string"))))
                             :text "old")
                            (:expectTool
                             (:name "pichat-test-changing"
                              :parameters (:type "object"
                                           :properties (:value (:type "integer"))))
                             :text "new")]))
      (let ((pichat-chat-stop-session-on-kill nil)
            buffer)
        (unwind-protect
            (progn
              (pichat-define-tool pichat-test-changing
                  (:description "Changing schema"
                   :parameters (:type "object"
                                :properties (:value (:type "string"))))
                "old")
              (setq buffer (pichat-chat-open session))
              (pichat-test-prompt-and-wait session "old schema")
              (pichat-define-tool pichat-test-changing
                  (:description "Changing schema"
                   :parameters (:type "object"
                                :properties (:value (:type "integer"))))
                "new")
              (pichat-test-prompt-and-wait session "new schema")
              (with-current-buffer buffer
                (should (equal "synchronized:1"
                               (gethash "pichat-bridge"
                                        pichat-chat--extension-statuses)))))
          (when (buffer-live-p buffer) (kill-buffer buffer))))))

  (ert-deftest pichat-integration-bridge-reports-versioned-synchronization-health ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :extensions (list pichat-test-bridge-extension)
                 :script '(:turns []))
      (let ((pichat-chat-stop-session-on-kill nil)
            buffer)
        (unwind-protect
            (progn
              (setq buffer (pichat-chat-open session))
              (pichat-test-rpc-call session "prompt"
                                    (list :message "/pichat-sync-tools"))
              (pichat-test-wait-until
               (lambda ()
                 (with-current-buffer buffer
                   (equal "synchronized:0"
                          (gethash "pichat-bridge"
                                   pichat-chat--extension-statuses))))
               3 "versioned bridge synchronization health"))
          (when (buffer-live-p buffer) (kill-buffer buffer))))))

  (ert-deftest pichat-integration-bridge-declares-selected-tools-on-first-turn ()
    ;; No handshake: the bridge's first request is for definitions, and the
    ;; selected tool is declared to the very first turn.
    (pichat-test-with-integration-session
        (session :preset 'manual
                 :selection '(:builtins nil :emacs ("pichat_test_first"))
                 :before-start (pichat-define-tool pichat_test_first () "first")
                 :script '(:turns [(:expectTool (:name "pichat_test_first")
                                    :text "declared")]))
      (pichat-test-prompt-and-wait session "first turn")
      (pichat-test-assert-provider-script-consumed status-file)
      (let ((requests (reverse
                       (cl-remove-if-not
                        (lambda (event)
                          (equal "extension_ui_request" (plist-get event :type)))
                        (pichat-session-event-log session)))))
        (should-not (cl-find "__pichat_handshake__" requests
                             :key (lambda (event) (plist-get event :title))
                             :test #'equal))
        (let ((first (cl-find-if (lambda (event) (plist-get event :title)) requests)))
          (should (equal pichat-bridge-transport-tools-title (plist-get first :title)))
          (should (equal "editor" (plist-get first :method)))))))

  (ert-deftest pichat-integration-bridge-rejects-incompatible-protocol-version ()
    ;; A definitions reply in another protocol version fails closed: the bridge
    ;; registers none of its tools and shows a status naming the version.
    (let ((original (symbol-function 'pichat-bridge-transport-startup-reply)))
      (cl-letf (((symbol-function 'pichat-bridge-transport-startup-reply)
                 (lambda (raw &optional session)
                   (let ((reply (funcall original raw session)))
                     (and reply
                          (replace-regexp-in-string
                           "\"protocolVersion\":1" "\"protocolVersion\":999" reply t t))))))
        (pichat-test-with-integration-session
            (session :preset 'manual
                     :selection '(:builtins nil :emacs ("pichat_test_mismatch"))
                     :before-start (pichat-define-tool pichat_test_mismatch () "never")
                     :script '(:turns [(:expectToolAbsent "pichat_test_mismatch"
                                        :text "not declared")]))
          (pichat-test-wait-until
           (lambda ()
             (cl-find-if (lambda (event)
                           (equal "incompatible-protocol:999" (plist-get event :statusText)))
                         (pichat-session-event-log session)))
           3 "bridge protocol rejection")
          (pichat-test-prompt-and-wait session "mismatched turn")
          (pichat-test-assert-provider-script-consumed status-file)))))

  (ert-deftest pichat-integration-bridge-preserves-emacs-tool-schema ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :extensions (list pichat-test-bridge-extension)
                 ;; The body (re)defines the tool; startup needs it registered.
                 :preset 'manual :selection '(:builtins nil :emacs ("pichat-test-schema"))
                 :before-start (pichat-define-tool pichat-test-schema () "placeholder")
                 :script '(:turns [(:expectTool
                                    (:name "pichat-test-schema"
                                     :parameters
                                     (:type "object"
                                      :properties (:value (:type "string" :minLength 2))
                                      :required ["value"]
                                      :additionalProperties :json-false))
                                    :text "schema observed")]))
      (let ((pichat-chat-stop-session-on-kill nil)
            buffer)
        (pichat-define-tool pichat-test-schema
            (:label "Schema Test"
             :description "Validate exact bridge schema preservation"
             :parameters (:type "object"
                          :properties (:value (:type "string" :minLength 2))
                          :required ["value"]
                          :additionalProperties :json-false))
          "unused")
        (unwind-protect
            (progn
              (setq buffer (pichat-chat-open session))
              (pichat-test-prompt-and-wait session "inspect tool schema")
              (let* ((response (pichat-test-rpc-call session "get_messages"))
                     (messages (plist-get (plist-get response :data) :messages)))
                (should (string-match-p "schema observed" (format "%S" messages)))))
          (when (buffer-live-p buffer) (kill-buffer buffer))))))

  (ert-deftest pichat-integration-bridge-deactivates-stale-tools-on-resync ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :extensions (list pichat-test-bridge-extension)
                 ;; The body (re)defines the tool; startup needs it registered.
                 :preset 'manual :selection '(:builtins nil :emacs ("pichat-test-stale"))
                 :before-start (pichat-define-tool pichat-test-stale () "placeholder")
                 :script '(:turns [(:expectTool (:name "pichat-test-stale")
                                    :text "tool active")
                                   (:expectToolAbsent "pichat-test-stale"
                                    :text "tool inactive")]))
      (let ((pichat-chat-stop-session-on-kill nil)
            buffer)
        (pichat-define-tool pichat-test-stale
            (:label "Stale Test" :description "Tool removed between prompts")
          "unused")
        (unwind-protect
            (progn
              (setq buffer (pichat-chat-open session))
              (pichat-test-prompt-and-wait session "first sync")
              (remhash "pichat-test-stale" pichat-tools-registry)
              (pichat-test-prompt-and-wait session "second sync")
              (let* ((response (pichat-test-rpc-call session "get_messages"))
                     (messages (plist-get (plist-get response :data) :messages))
                     (rendered (format "%S" messages)))
                (should (string-match-p "tool active" rendered))
                (should (string-match-p "tool inactive" rendered))))
          (when (buffer-live-p buffer) (kill-buffer buffer))))))

  (ert-deftest pichat-integration-bridge-tool-errors-become-pi-tool-errors ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :extensions (list pichat-test-bridge-extension)
                 ;; The body (re)defines the tool; startup needs it registered.
                 :preset 'manual :selection '(:builtins nil :emacs ("pichat-test-error"))
                 :before-start (pichat-define-tool pichat-test-error () "placeholder")
                 :script '(:turns [(:toolCall (:id "error-1"
                                               :name "pichat-test-error"
                                               :arguments ()))
                                   (:expectToolResultError "pichat-test-error"
                                    :expectContextIncludes "intentional Emacs failure"
                                    :text "failure observed")]))
      (let ((pichat-chat-stop-session-on-kill nil)
            buffer)
        (pichat-define-tool pichat-test-error
            (:label "Error Test" :description "Always fail in Emacs")
          (error "intentional Emacs failure"))
        (unwind-protect
            (progn
              (setq buffer (pichat-chat-open session))
              (pichat-test-prompt-and-wait session "call failing tool")
              (let* ((response (pichat-test-rpc-call session "get_messages"))
                     (messages (plist-get (plist-get response :data) :messages))
                     (tool-result (cl-find-if
                                   (lambda (message)
                                     (and (equal "toolResult" (plist-get message :role))
                                          (equal "pichat-test-error" (plist-get message :toolName))))
                                   messages)))
                (should tool-result)
                (should (plist-get tool-result :isError))
                (should (string-match-p "intentional Emacs failure"
                                        (format "%S" (plist-get tool-result :content))))))
          (when (buffer-live-p buffer) (kill-buffer buffer))))))

  (ert-deftest pichat-integration-bridge-emacs-tool-result-reaches-next-provider-turn ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :extensions (list pichat-test-bridge-extension)
                 :preset 'manual :selection '(:builtins nil :emacs ("pichat-test-echo"))
                 :before-start
                 (pichat-define-tool pichat-test-echo
                     (:label "Test Echo"
                      :description "Echo a value from Emacs for PiChat integration tests"
                      :parameters (:type "object" :properties (:value (:type "string")) :required ["value"]))
                   (format "echoed: %s" (plist-get params :value)))
                 :script '(:turns [(:toolCall (:id "tool-1"
                                               :name "pichat-test-echo"
                                               :arguments (:value "bridge")))
                                   (:expectContextIncludes "echoed: bridge"
                                    :text "tool result observed")]))
      (let ((pichat-chat-render-markdown nil)
            (pichat-chat-stop-session-on-kill nil)
            buffer)
        (unwind-protect
            (progn
              (setq buffer (pichat-chat-open session))
              (pichat-test-chat-send-and-wait session buffer "call emacs tool")
              (let* ((response (pichat-test-rpc-call session "get_messages"))
                     (messages (plist-get (plist-get response :data) :messages))
                     (tool-result (cl-find-if
                                   (lambda (message)
                                     (and (equal "toolResult" (plist-get message :role))
                                          (equal "pichat-test-echo" (plist-get message :toolName))))
                                   messages)))
                (should tool-result)
                (should (string-match-p
                         (regexp-quote "echoed: bridge")
                         (format "%S" (plist-get tool-result :content)))))
              (with-current-buffer buffer
                (let ((text (buffer-substring-no-properties (point-min) (point-max))))
                  (should (string-match-p (regexp-quote "call emacs tool") text))
                  (should (string-match-p (regexp-quote "pichat-test-echo") text))
                  (should (string-match-p (regexp-quote "tool result observed") text)))))
          (when (buffer-live-p buffer)
            (kill-buffer buffer))))))

  (ert-deftest pichat-integration-bridge-exposes-only-each-runtimes-selected-emacs-tools ()
    ;; Two live runtimes select different members of one group; a pass-through
    ;; runtime selects none.  Calls to unselected tools never reach Emacs.
    (let ((executions nil))
      (pichat-test-with-integration-session
          (session :no-session t
                   :extensions (list pichat-test-bridge-extension)
                   :preset 'manual :selection '(:builtins nil :emacs ("pichat_test_alpha"))
                   :before-start
                   (progn
                     (pichat-define-tool pichat_test_alpha (:group "Isolation" :description "Alpha")
                       (push "alpha" executions) "alpha ran")
                     (pichat-define-tool pichat_test_beta (:group "Isolation" :description "Beta")
                       (push "beta" executions) "beta ran"))
                   :script '(:turns [(:expectTool (:name "pichat_test_alpha")
                                      :expectToolAbsent "pichat_test_beta"
                                      :toolCall (:id "crafted-beta" :name "pichat_test_beta"
                                                 :arguments ()))
                                     (:expectToolResultError "pichat_test_beta"
                                      :text "beta rejected")]))
        (let ((pichat-chat-stop-session-on-kill nil)
              (other-status (expand-file-name "other-status.json" project-dir))
              (plain-status (expand-file-name "plain-status.json" project-dir))
              other plain)
          (unwind-protect
              (progn
                (let ((process-environment
                       (append
                        (list (concat "PICHAT_FAKE_PROVIDER_STATUS=" other-status)
                              (concat "PICHAT_FAKE_PROVIDER_SCRIPT_JSON="
                                      (json-serialize
                                       '(:turns [(:expectTool (:name "pichat_test_beta")
                                                  :expectToolAbsent "pichat_test_alpha"
                                                  :text "beta only")]))))
                        process-environment)))
                  (setq other (pichat-start-session
                               project-dir nil
                               '(:preset manual :tools (:builtins nil :emacs ("pichat_test_beta"))))))
                (let ((process-environment
                       (append
                        (list (concat "PICHAT_FAKE_PROVIDER_STATUS=" plain-status)
                              (concat "PICHAT_FAKE_PROVIDER_SCRIPT_JSON="
                                      (json-serialize
                                       '(:turns [(:expectToolAbsent "pichat_test_alpha"
                                                  :text "pass-through none")]))))
                        process-environment)))
                  (setq plain (pichat-start-session project-dir nil '(:preset standard))))
                (dolist (runtime (list other plain))
                  (pichat-test-rpc-call runtime "get_state")
                  (pichat-test-rpc-call runtime "set_auto_retry" (list :enabled :json-false))
                  (pichat-test-rpc-call runtime "set_auto_compaction" (list :enabled :json-false)))
                (pichat-chat-open session)
                (pichat-chat-open other)
                (pichat-chat-open plain)
                (pichat-test-prompt-and-wait session "alpha runtime")
                (pichat-test-prompt-and-wait other "beta runtime")
                (pichat-test-prompt-and-wait plain "pass-through runtime")
                ;; Registering another group member later broadens nothing.
                (pichat-define-tool pichat_test_gamma (:group "Isolation") "gamma")
                (should (equal '("pichat_test_alpha")
                               (mapcar (lambda (tool) (plist-get tool :name))
                                       (plist-get (json-parse-string
                                                   (pichat-tool-bridge-definitions-json session)
                                                   :object-type 'plist :array-type 'list)
                                                  :tools))))
                (should-not executions)
                (pichat-test-assert-provider-script-consumed other-status)
                (pichat-test-assert-provider-script-consumed plain-status))
            (dolist (runtime (list other plain))
              (when runtime
                (ignore-errors (pichat-rpc-stop runtime))
                (when-let* ((buffer (pichat-session-buffer runtime)))
                  (when (buffer-live-p buffer) (kill-buffer buffer)))))
            (when-let* ((buffer (pichat-session-buffer session)))
              (when (buffer-live-p buffer) (kill-buffer buffer))))))))

  (ert-deftest pichat-integration-bridge-denied-mutating-tool-does-not-execute ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :extensions (list pichat-test-bridge-extension)
                 ;; The body (re)defines the tool; startup needs it registered.
                 :preset 'manual :selection '(:builtins nil :emacs ("pichat-test-mutate"))
                 :before-start (pichat-define-tool pichat-test-mutate () "placeholder")
                 :script '(:turns [(:toolCall (:id "mutate-1"
                                               :name "pichat-test-mutate"
                                               :arguments (:value "blocked")))
                                   (:expectContextIncludes "Denied by user"
                                    :text "denial observed")]))
      (let ((pichat-chat-render-markdown nil)
            (pichat-chat-stop-session-on-kill nil)
            (pichat-approval-policy-file (expand-file-name "approvals.el" project-dir))
            (executions 0)
            buffer)
        (setq pichat-approval-rules '(("pichat-test-mutate" . deny)))
        (pichat-approval-save)
        (pichat-define-tool pichat-test-mutate
            (:label "Test Mutate"
             :description "A mutating tool that must not run when denied"
             :mutating t
             :parameters (:type "object" :properties (:value (:type "string")) :required ["value"]))
          (cl-incf executions)
          (format "mutated: %s" (plist-get params :value)))
        (unwind-protect
            (progn
              (setq buffer (pichat-chat-open session))
              (pichat-test-chat-send-and-wait session buffer "try mutation")
              (should (= 0 executions))
              (let* ((response (pichat-test-rpc-call session "get_messages"))
                     (messages (plist-get (plist-get response :data) :messages))
                     (tool-result (cl-find-if
                                   (lambda (message)
                                     (and (equal "toolResult" (plist-get message :role))
                                          (equal "pichat-test-mutate" (plist-get message :toolName))))
                                   messages)))
                (should tool-result)
                (should (string-match-p
                         (regexp-quote "Denied by user")
                         (format "%S" (plist-get tool-result :content)))))
              (pichat-test-wait-for-buffer-contains buffer "denial observed"))
          (when (buffer-live-p buffer)
            (kill-buffer buffer))))))

  (ert-deftest pichat-integration-bridge-abort-withdraws-pending-tool-approval ()
    ;; A mutating tool waits for approval in an unselected chat.  Aborting must
    ;; settle the turn without an answer, clear the pending input and never
    ;; run the tool, also when the user allows it after the abort.
    (dolist (late-allow '(nil t))
      (ert-info ((format "late allow: %s" late-allow))
        (pichat-test-with-integration-session
            (session :no-session t
                     :extensions (list pichat-test-bridge-extension)
                     :preset 'manual :selection '(:builtins nil :emacs ("pichat-test-abortable"))
                     :before-start (pichat-define-tool pichat-test-abortable () "placeholder")
                     :script '(:turns [(:toolCall (:id "abortable-1"
                                                   :name "pichat-test-abortable"
                                                   :arguments (:value "x")))]))
          (let ((pichat-chat-stop-session-on-kill nil)
                (pichat-approval-policy-file (expand-file-name "approvals.el" project-dir))
                (pichat-approval-rules nil)
                (other (generate-new-buffer " *pichat-abort-other*"))
                (executions 0)
                (prompts 0)
                buffer)
            (pichat-define-tool pichat-test-abortable
                (:mutating t
                 :parameters (:type "object" :properties (:value (:type "string"))))
              (cl-incf executions)
              "ran")
            (unwind-protect
                (progn
                  (setq buffer (pichat-chat-open session))
                  (switch-to-buffer other)
                  (pichat-test-rpc-call session "prompt" (list :message "use the tool"))
                  (pichat-test-wait-until
                   (lambda () (= 1 (pichat-chat-pending-user-input-count session)))
                   5 "queued tool approval")
                  (if (not late-allow)
                      (pichat-test-rpc-call session "abort")
                    ;; Abort while the prompt is open, then choose Allow.
                    (cl-letf (((symbol-function 'completing-read)
                               (lambda (&rest _)
                                 (cl-incf prompts)
                                 (pichat-test-rpc-call session "abort")
                                 (pichat-test-wait-for-raw-event session "agent_settled" 5)
                                 "Allow once")))
                      (switch-to-buffer buffer)
                      (with-current-buffer buffer
                        (pichat-chat--maybe-start-next-ui-request session))
                      (pichat-test-wait-until (lambda () (= 1 prompts)) 5 "approval prompt")))
                  (let ((settled (pichat-test-wait-for-raw-event session "agent_settled" 5)))
                    (should (eq t (plist-get settled :aborted))))
                  (pichat-test-wait-until
                   (lambda () (= 0 (pichat-chat-pending-user-input-count session)))
                   5 "withdrawn approval")
                  (switch-to-buffer buffer)
                  (cl-letf (((symbol-function 'completing-read)
                             (lambda (&rest _) (ert-fail "Withdrawn call must not prompt"))))
                    (with-current-buffer buffer
                      (pichat-chat--maybe-start-next-ui-request session))
                    (accept-process-output nil 0.1))
                  (should (= 0 executions))
                  (should-not pichat-approval-rules)
                  (should (eq (pichat-session-state session) 'idle)))
              (when (buffer-live-p buffer) (kill-buffer buffer))
              (when (buffer-live-p other) (kill-buffer other))))))))

  (ert-deftest pichat-integration-abort-active-prompt-settles-session ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :script '(:turns [(:delayMs 1000 :text ["slow" " response"])]))
      (pichat-test-rpc-call session "prompt" (list :message "slow prompt"))
      (pichat-test-wait-for-raw-event session "agent_start")
      (pichat-test-rpc-call session "abort")
      (let ((settled (pichat-test-wait-for-raw-event session "agent_settled")))
        (should (eq t (plist-get settled :aborted))))
      (should (eq (pichat-session-state session) 'idle))))

  (ert-deftest pichat-integration-chat-abort-restores-and-clears-queued-messages ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :script '(:turns [(:delayMs 1000 :text "slow response")]))
      (let ((pichat-chat-stop-session-on-kill nil)
            (settled (pichat-test-count-raw-events session "agent_settled"))
            buffer)
        (unwind-protect
            (progn
              (setq buffer (pichat-chat-open session))
              (pichat-test-rpc-call session "prompt" (list :message "slow prompt"))
              (pichat-test-wait-for-raw-event session "agent_start")
              (pichat-test-rpc-call session "steer" (list :message "steer again"))
              (pichat-test-rpc-call session "follow_up" (list :message "follow later"))
              (with-current-buffer buffer
                (pichat-chat--set-input-text "current draft")
                (pichat-chat-abort))
              (pichat-test-wait-for-raw-event session "agent_settled" 8 settled)
              (with-current-buffer buffer
                (should (equal "steer again\n\nfollow later\n\ncurrent draft"
                               (pichat-chat--input-text)))
                (should (equal '(0 . 0) pichat-chat--queue-counts)))
              (let ((state (plist-get (pichat-test-rpc-call session "get_state")
                                      :data)))
                (should (= 0 (plist-get state :pendingMessageCount)))))
          (when (buffer-live-p buffer) (kill-buffer buffer))))))

  (ert-deftest pichat-integration-successful-retry-remains-running-until-settled ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :script '(:turns [(:error "WebSocket error")
                                   (:text "recovered")]))
      (let (retry-end-state settled-state)
        (pichat-on 'retry-end
                   (lambda (event-session _event _plist)
                     (setq retry-end-state
                           (pichat-session-state event-session)))
                   session)
        (pichat-on 'agent-settled
                   (lambda (event-session _event _plist)
                     (setq settled-state
                           (pichat-session-state event-session)))
                   session)
        (pichat-test-rpc-call session "set_auto_retry" (list :enabled t))
        (pichat-test-prompt-and-wait session "retry once" 10)
        (should (eq retry-end-state 'running))
        (should (eq settled-state 'idle))
        (should (eq (pichat-session-state session) 'idle)))))

  (ert-deftest pichat-integration-provider-error-is-recorded-in-session-messages ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :script '(:turns [(:error "fake provider failed")]))
      (pichat-test-prompt-and-wait session "fail provider")
      (let* ((response (pichat-test-rpc-call session "get_messages"))
             (messages (plist-get (plist-get response :data) :messages))
             (assistant (cl-find-if (lambda (message)
                                      (equal "assistant" (plist-get message :role)))
                                    messages)))
        (should assistant)
        (should (equal "error" (plist-get assistant :stopReason)))
        (should (equal "fake provider failed" (plist-get assistant :errorMessage))))))

  (ert-deftest pichat-integration-session-persistence-uses-isolated-session-dir ()
    (pichat-test-with-integration-session
        (session :script '(:turns [(:text "persisted")]))
      (pichat-test-prompt-and-wait session "persist this")
      (pichat-test-rpc-call session "get_state")
      (let ((session-file (pichat-session-session-file session)))
        (should (stringp session-file))
        (should (file-exists-p session-file))
        (should (file-in-directory-p session-file session-dir)))))

  (ert-deftest pichat-integration-extension-input-request-responds-and-renders-notify ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :extensions (list pichat-test-rpc-extension)
                 :script '(:turns []))
      (let ((pichat-chat-render-markdown nil)
            (pichat-chat-stop-session-on-kill nil)
            buffer)
        (unwind-protect
            (progn
              (setq buffer (pichat-chat-open session))
              (cl-letf (((symbol-function 'read-string)
                         (lambda (&rest _args) "typed value")))
                (pichat-test-rpc-call session "prompt" (list :message "/pichat-test-input"))
                (pichat-test-wait-for-buffer-contains buffer "[extension info]\ninput:typed value")))
          (when (buffer-live-p buffer)
            (kill-buffer buffer))))))

  (ert-deftest pichat-integration-extension-input-waits-for-owning-chat-selection ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :extensions (list pichat-test-rpc-extension)
                 :script '(:turns []))
      (let ((pichat-chat-render-markdown nil)
            (pichat-chat-stop-session-on-kill nil)
            (other (generate-new-buffer " *pichat-integration-unrelated*"))
            buffer response
            (reader-calls 0))
        (unwind-protect
            (progn
              (setq buffer (pichat-chat-open session))
              (switch-to-buffer other)
              (cl-letf (((symbol-function 'read-string)
                         (lambda (&rest _args)
                           (cl-incf reader-calls)
                           "deferred value")))
                (pichat-rpc-send
                 session "prompt" (list :message "/pichat-test-input")
                 (lambda (value _session) (setq response value)))
                (pichat-test-wait-until
                 (lambda ()
                   (= 1 (pichat-chat-pending-user-input-count session)))
                 3 "background extension input request")
                (should (= 0 reader-calls))
                (should (string-suffix-p
                         "!"
                         (substring-no-properties
                          (pichat-session-manager--status-label session))))
                (switch-to-buffer buffer)
                (with-current-buffer buffer
                  (pichat-chat--maybe-start-next-ui-request session))
                (pichat-test-wait-for-buffer-contains
                 buffer "[extension info]\ninput:deferred value")
                (pichat-test-wait-until
                 (lambda () response) 3 "deferred command response")
                (should (= 1 reader-calls))
                (should (zerop
                         (pichat-chat-pending-user-input-count session)))
                (should-not
                 (string-suffix-p
                  "!"
                  (substring-no-properties
                   (pichat-session-manager--status-label session))))))
          (when (buffer-live-p buffer) (kill-buffer buffer))
          (when (buffer-live-p other) (kill-buffer other))))))

  (ert-deftest pichat-integration-long-approval-survives-abort-and-a-failed-reply ()
    ;; Pi does not settle an aborted run while an extension still waits.
    (pichat-test-with-integration-session
        (session :no-session t
                 :extensions (list pichat-test-waiting-guard-extension)
                 :script '(:turns [(:toolCall (:id "guarded-1" :name "pichat_guarded"
                                                :arguments (:unused nil)))]))
      (let ((pichat-chat-stop-session-on-kill nil) buffer view)
        (unwind-protect
            (save-window-excursion
              (setq buffer (pichat-chat-open session))
              (pichat-test-rpc-call session "prompt" (list :message "use the tool"))
              (pichat-test-wait-until
               (lambda () (string-match-p "Fixture approval: harmless"
                                          (pichat-test-buffer-text buffer)))
               5 "waiting-request panel")
              (with-current-buffer buffer (pichat-chat-abort))
              (accept-process-output nil 0.3)
              (should (zerop (pichat-test-count-raw-events session "agent_settled")))
              (should (= 1 (pichat-chat-pending-user-input-count session)))
              (pichat-chat-review-request session)
              (setq view (window-buffer (selected-window)))
              (with-current-buffer view
                (should (string-match-p "echo fixture line 60" (buffer-string)))
                (cl-letf (((symbol-function 'read-multiple-choice)
                           (lambda (_prompt choices &rest _) (nth 2 choices))))
                  (cl-letf (((symbol-function 'process-send-string)
                             (lambda (&rest _) (error "Fixture send failure"))))
                    (pichat-chat-request-answer))
                  (should (= 1 (pichat-chat-pending-user-input-count session)))
                  (pichat-chat-request-answer)))
              (pichat-test-wait-for-raw-event session "agent_settled" 5)
              (pichat-test-wait-for-buffer-contains buffer "guard:Deny")
              (should (zerop (pichat-chat-pending-user-input-count session)))
              (should (eq 'idle (pichat-session-state session))))
          (when (buffer-live-p view) (kill-buffer view))
          (when (buffer-live-p buffer) (kill-buffer buffer))))))

  (ert-deftest pichat-integration-request-before-a-chat-exists-can-be-answered ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :extensions (list pichat-test-rpc-extension)
                 :script '(:turns []))
      (let ((pichat-chat-stop-session-on-kill nil) buffer)
        (unwind-protect
            (save-window-excursion
              (should-not (pichat-session-buffer session))
              (pichat-rpc-send session "prompt" (list :message "/pichat-test-select")
                               #'ignore)
              (pichat-test-wait-until
               (lambda () (= 1 (pichat-chat-pending-user-input-count session)))
               5 "request without a chat")
              (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "beta")))
                (setq buffer (pichat-chat-open session))
                (pichat-test-wait-for-buffer-contains buffer "select:beta")))
          (when (buffer-live-p buffer) (kill-buffer buffer))))))

  (ert-deftest pichat-integration-extension-dialog-cancels-through-real-pi-on-buffer-death ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :extensions (list pichat-test-rpc-extension)
                 :script '(:turns []))
      (let ((pichat-chat-stop-session-on-kill nil)
            buffer response)
        (save-window-excursion
          (with-temp-buffer
            (let ((other (current-buffer)))
              (unwind-protect
                  (progn
                    (setq buffer (pichat-chat-open session))
                    ;; Keep the request queued: a selected chat can open a
                    ;; real minibuffer during the event wait, before teardown.
                    (switch-to-buffer other)
                    (pichat-rpc-send
                     session "prompt" (list :message "/pichat-test-input")
                     (lambda (value _session) (setq response value)))
                    (pichat-test-wait-until
                     (lambda () (= 1 (pichat-chat-pending-user-input-count session)))
                     3 "queued real Pi extension input request")
                    (kill-buffer buffer)
                    (pichat-test-wait-until (lambda () response) 3 "cancelled command response")
                    (should (plist-get response :success))
                    (pichat-test-wait-until
                     (lambda ()
                       (cl-find-if
                        (lambda (event)
                          (and (equal "extension_ui_request" (plist-get event :type))
                               (equal "notify" (plist-get event :method))
                               (equal "input:<cancelled>" (plist-get event :message))))
                        (pichat-session-event-log session)))
                     3 "extension observed buffer-death cancellation"))
                (when (buffer-live-p buffer) (kill-buffer buffer)))))))))

  (ert-deftest pichat-integration-extension-confirm-request-responds-and-renders-notify ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :extensions (list pichat-test-rpc-extension)
                 :script '(:turns []))
      (let ((pichat-chat-render-markdown nil)
            (pichat-chat-stop-session-on-kill nil)
            buffer)
        (unwind-protect
            (progn
              (setq buffer (pichat-chat-open session))
              (cl-letf (((symbol-function 'yes-or-no-p)
                         (lambda (&rest _args) t)))
                (pichat-test-rpc-call session "prompt" (list :message "/pichat-test-confirm"))
                (pichat-test-wait-for-buffer-contains buffer "[extension info]\nconfirm:yes")))
          (when (buffer-live-p buffer)
            (kill-buffer buffer))))))

  (ert-deftest pichat-integration-extension-editor-request-responds-and-renders-notify ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :extensions (list pichat-test-rpc-extension)
                 :script '(:turns []))
      (let ((pichat-chat-render-markdown nil)
            (pichat-chat-stop-session-on-kill nil)
            buffer)
        (unwind-protect
            (progn
              (setq buffer (pichat-chat-open session))
              (cl-letf (((symbol-function 'read-from-minibuffer)
                         (lambda (&rest _args) "edited text")))
                (pichat-test-rpc-call session "prompt" (list :message "/pichat-test-editor"))
                (pichat-test-wait-for-buffer-contains buffer "[extension info]\neditor:edited text")))
          (when (buffer-live-p buffer)
            (kill-buffer buffer))))))

  (ert-deftest pichat-integration-extension-select-request-responds-and-renders-notify ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :extensions (list pichat-test-rpc-extension)
                 :script '(:turns []))
      (let ((pichat-chat-render-markdown nil)
            (pichat-chat-stop-session-on-kill nil)
            buffer)
        (unwind-protect
            (progn
              (setq buffer (pichat-chat-open session))
              (cl-letf (((symbol-function 'completing-read)
                         (lambda (&rest _args) "beta")))
                (pichat-test-rpc-call session "prompt" (list :message "/pichat-test-select"))
                (pichat-test-wait-for-buffer-contains buffer "[extension info]\nselect:beta")))
          (when (buffer-live-p buffer)
            (kill-buffer buffer))))))

  (ert-deftest pichat-integration-extension-fire-and-forget-ui-updates-chat-state ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :extensions (list pichat-test-rpc-extension)
                 :script '(:turns []))
      (let ((pichat-chat-render-markdown nil)
            (pichat-chat-stop-session-on-kill nil)
            buffer)
        (unwind-protect
            (progn
              (setq buffer (pichat-chat-open session))
              (pichat-test-rpc-call session "prompt"
                                    (list :message "/pichat-test-fire-ui"))
              (pichat-test-wait-for-buffer-contains buffer "[extension info]\nfire-ui:done")
              (with-current-buffer buffer
                (should (equal "PiChat extension title" pichat-chat--extension-title))
                (should (gethash "pichat-test" pichat-chat--extension-widgets))
                (should (string-match-p "widget line one"
                                        (pichat-test-buffer-text buffer)))
                (should (equal "extension draft" (pichat-chat--input-text)))))
          (when (buffer-live-p buffer) (kill-buffer buffer))))))

  (ert-deftest pichat-integration-extension-name-updates-without-state-polling ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :extensions (list pichat-test-rpc-extension)
                 :script '(:turns []))
      (let (observed)
        (pichat-on 'session-state-changed
                   (lambda (s _event _plist)
                     (push (pichat-session-name s) observed)) session)
        ;; No get_state after startup: only the unsolicited RPC event can
        ;; update the cached name and notify display observers.
        (dolist (name '("Automatic title" "Replacement title" nil))
          (pichat-test-rpc-call
           session "prompt" (list :message (concat "/pichat-test-name " name)))
          (should (equal name (pichat-session-name session))))
        (should (equal '(nil "Replacement title" "Automatic title") observed)))))

  (ert-deftest pichat-integration-extension-status-request-updates-chat-state ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :extensions (list pichat-test-rpc-extension)
                 :script '(:turns []))
      (let ((pichat-chat-render-markdown nil)
            (pichat-chat-stop-session-on-kill nil)
            buffer)
        (unwind-protect
            (progn
              (setq buffer (pichat-chat-open session))
              (pichat-test-rpc-call session "prompt" (list :message "/pichat-test-status"))
              (pichat-test-wait-for-buffer-contains buffer "[status:pichat-test] working")
              (with-current-buffer buffer
                (should (equal "working"
                               (gethash "pichat-test" pichat-chat--extension-statuses)))))
          (when (buffer-live-p buffer) (kill-buffer buffer))))))

  (ert-deftest pichat-integration-input-handler-dispositions-and-chat-recovery ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :extensions (list pichat-test-rpc-extension)
                 :script '(:turns []))
      (let ((pichat-chat-stop-session-on-kill nil)
            buffer)
        (unwind-protect
            (progn
              (dolist (command '("prompt" "steer" "follow_up"))
                (should (equal "handled"
                               (plist-get
                                (plist-get
                                 (pichat-test-rpc-call
                                  session command
                                  (list :message "pichat-test-consumed-input"))
                                 :data) :disposition))))
              (setq buffer (pichat-chat-open session))
              (with-current-buffer buffer
                (goto-char (point-max))
                (insert "pichat-test-consumed-input")
                (pichat-chat-send-input)
                (should-not (pichat-chat--prompt-live-p)))
              (pichat-test-wait-until
               (lambda ()
                 (with-current-buffer buffer
                   (pichat-chat--prompt-live-p)))
               nil "prompt restored after input handler consumed it")
              (with-current-buffer buffer
                (should (string-empty-p (pichat-chat--input-text))))
              (should-not
               (cl-find-if
                (lambda (event)
                  (equal "agent_settled" (plist-get event :type)))
                (pichat-session-event-log session))))
          (when (buffer-live-p buffer) (kill-buffer buffer))))))

  (ert-deftest pichat-integration-notify-only-extension-command-restores-chat-prompt ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :extensions (list pichat-test-rpc-extension)
                 :script '(:turns []))
      (let ((pichat-chat-render-markdown nil)
            (pichat-chat-stop-session-on-kill nil)
            buffer)
        (unwind-protect
            (progn
              (setq buffer (pichat-chat-open session))
              (pichat-test-wait-until
               (lambda ()
                 (with-current-buffer buffer
                   (eq pichat-chat-completion--status 'ready)))
               nil "extension command discovery")
              (with-current-buffer buffer
                (goto-char (point-max))
                (insert "/pichat-test-status")
                (pichat-chat-send-input)
                (should-not (pichat-chat--prompt-live-p)))
              (pichat-test-wait-for-buffer-contains
               buffer "[extension info]\nstatus:set")
              (pichat-test-wait-until
               (lambda ()
                 (with-current-buffer buffer
                   (pichat-chat--prompt-live-p)))
               nil "prompt restored after notify-only extension command")
              (with-current-buffer buffer
                (should (string-empty-p (pichat-chat--input-text)))
                (should-not
                 (cl-find-if
                  (lambda (event)
                    (equal "agent_settled" (plist-get event :type)))
                  (pichat-session-event-log session)))))
          (when (buffer-live-p buffer) (kill-buffer buffer))))))

  (ert-deftest pichat-integration-command-discovery-lists-extension-command ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :extensions (list pichat-test-rpc-extension)
                 :script '(:turns []))
      (let* ((response (pichat-test-rpc-call session "get_commands"))
             (commands (plist-get (plist-get response :data) :commands)))
        (should (cl-find-if (lambda (cmd)
                              (equal "pichat-test-input" (plist-get cmd :name)))
                            commands)))))

  (ert-deftest pichat-integration-slash-completion-refreshes-from-pi ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :extensions (list pichat-test-rpc-extension)
                 :script '(:turns []))
      (let ((pichat-chat-stop-session-on-kill nil)
            buffer)
        (unwind-protect
            (progn
              (setq buffer (pichat-chat-open session))
              (pichat-test-wait-until
               (lambda ()
                 (with-current-buffer buffer
                   (memq pichat-chat-completion--status '(ready failed))))
               nil "slash-command refresh")
              (with-current-buffer buffer
                (should (eq 'ready pichat-chat-completion--status))
                (should (cl-find-if
                         (lambda (command)
                           (equal "pichat-test-input"
                                  (plist-get command :name)))
                         pichat-chat-completion--commands))
                (goto-char (point-max))
                (insert "/pichat-test-i")
                (let ((capf (pichat-chat--slash-command-capf)))
                  (should capf)
                  (should (member "pichat-test-input"
                                  (all-completions
                                   "pichat-test-i" (nth 2 capf)))))))
          (when (buffer-live-p buffer) (kill-buffer buffer))))))

  (ert-deftest pichat-integration-thinking-controls-use-supported-levels ()
    (pichat-test-with-integration-session
        (session :no-session t :script '(:turns []))
      (let ((pichat-chat-stop-session-on-kill nil)
            buffer)
        (unwind-protect
            (progn
              (setq buffer (pichat-chat-open session))
              (with-current-buffer buffer
                (let ((status (pichat-chat--mode-line-status)))
                  (should (string-match-p "pichat-fake" status))
                  (should-not (string-match-p "pichat-fake\\." status))))
              (pichat-test-rpc-call
               session "set_model"
               (list :provider "pichat-fake"
                     :modelId "pichat-fake-reasoning"))
              (pichat-test-rpc-call session "get_state")
              (let* ((levels
                      (pichat-chat--model-thinking-levels
                       (pichat-session-model session)))
                     (before (pichat-session-thinking-level session))
                     (next (nth (mod (1+ (cl-position before levels :test #'equal))
                                     (length levels))
                                levels)))
                (should (equal '("off" "low" "high" "max") levels))
                (with-current-buffer buffer
                  (let* ((status (pichat-chat--mode-line-status))
                         (suffix (concat "."
                                         (pichat-chat--compact-thinking-level
                                          before)))
                         (pos (string-match (regexp-quote suffix) status))
                         (command
                          (and pos
                               (lookup-key
                                (get-text-property pos 'local-map status)
                                [mode-line mouse-1]))))
                    (should command)
                    (funcall command nil)))
                (pichat-test-wait-until
                 (lambda ()
                   (equal next (pichat-session-thinking-level session)))
                 nil "mode-line thinking cycle state refresh")
                (with-current-buffer buffer
                  (should
                   (string-match-p
                    (regexp-quote
                     (concat "pichat-fake-reasoning."
                             (pichat-chat--compact-thinking-level next)))
                    (pichat-chat--mode-line-status))))))
              (with-current-buffer buffer
                (pichat-chat-set-thinking-level "max"))
              (pichat-test-wait-until
               (lambda ()
                 (equal "max" (pichat-session-thinking-level session)))
               nil "direct thinking selection state refresh")
              (with-current-buffer buffer
                (should (string-match-p "pichat-fake-reasoning\\.MAX"
                                        (pichat-chat--mode-line-status))))
          (when (buffer-live-p buffer) (kill-buffer buffer))))))

  (defun pichat-test-integration--rpc-state (session)
    "Return the current Pi state plist for SESSION."
    (plist-get (pichat-test-rpc-call session "get_state") :data))

  (defun pichat-test-integration--read-settings (agent-dir)
    "Return the parsed settings.json plist in isolated AGENT-DIR."
    (with-temp-buffer
      (insert-file-contents (expand-file-name "settings.json" agent-dir))
      (json-parse-buffer :object-type 'plist
                         :array-type 'list
                         :null-object nil
                         :false-object nil)))

  (defun pichat-test-integration--session-recorded-thinking-level (file)
    "Return the effective thinking level recorded in saved session FILE."
    (let (level)
      (with-temp-buffer
        (insert-file-contents file)
        (goto-char (point-min))
        (while (not (eobp))
          (let ((line (buffer-substring-no-properties
                       (line-beginning-position) (line-end-position))))
            (unless (string-blank-p line)
              (let ((entry (json-parse-string
                            line :object-type 'plist :array-type 'list
                            :null-object nil :false-object nil)))
                (when (equal "thinking_level_change" (plist-get entry :type))
                  (setq level (plist-get entry :thinkingLevel))))))
          (forward-line 1)))
      level))

  (ert-deftest pichat-integration-startup-thinking-overrides-saved-and-rebound-levels ()
    (let (settings-before settings-after first-file)
      (pichat-test-with-integration-session
          (session :preset 'standard
                   :settings '(:defaultThinkingLevel "minimal")
                   :script '(:turns [(:text "first low answer")
                                     (:text "second low answer")
                                     (:text "fork answer")])
                   :before-start
                   (progn
                     (setq settings-before
                           (pichat-test-integration--read-settings agent-dir))
                     (setq pichat-pi-extra-args
                           '("--thinking" "low" "--thinking" "high"
                             "--model" "pichat-fake/pichat-fake-reasoning"))))
        (let ((state (lambda ()
                       (pichat-test-integration--rpc-state session))))
          (let ((startup (funcall state)))
            (should (equal "high" (plist-get startup :thinkingLevel)))
            (should (equal "pichat-fake-reasoning"
                           (plist-get (plist-get startup :model) :id))))
          (pichat-test-rpc-call session "set_thinking_level" (list :level "low"))
          (should (equal "low" (plist-get (funcall state) :thinkingLevel)))
          (pichat-test-prompt-and-wait session "record first low level")
          (setq first-file (plist-get (funcall state) :sessionFile))
          (should (stringp first-file))
          (pichat-test-rpc-call session "new_session")
          (should (equal "high" (plist-get (funcall state) :thinkingLevel)))
          (pichat-test-rpc-call session "set_thinking_level" (list :level "low"))
          (pichat-test-prompt-and-wait session "record second low level")
          (let ((second-file (plist-get (funcall state) :sessionFile)))
            (should (stringp second-file))
            (should-not (equal first-file second-file))
            (should (equal "low"
                           (pichat-test-integration--session-recorded-thinking-level
                            first-file)))
            (pichat-test-rpc-call session "switch_session"
                                  (list :sessionPath first-file))
            (let ((switched (funcall state)))
              (should (equal first-file (plist-get switched :sessionFile)))
              (should (equal "high" (plist-get switched :thinkingLevel)))
              (should (equal "pichat-fake-reasoning"
                             (plist-get (plist-get switched :model) :id)))))
          (pichat-test-rpc-call session "set_thinking_level" (list :level "low"))
          (should (equal "low" (plist-get (funcall state) :thinkingLevel)))
          (pichat-test-rpc-call session "new_session")
          (should (equal "high" (plist-get (funcall state) :thinkingLevel)))
          (pichat-test-rpc-call session "set_thinking_level" (list :level "low"))
          (pichat-test-prompt-and-wait session "fork from a real prompt")
          (should (equal "low" (plist-get (funcall state) :thinkingLevel)))
          (let* ((entries (plist-get
                           (plist-get (pichat-test-rpc-call session "get_entries")
                                      :data)
                           :entries))
                 (user-entry
                  (cl-find-if
                   (lambda (entry)
                     (and (equal "message" (plist-get entry :type))
                          (equal "user"
                                 (plist-get (plist-get entry :message) :role))))
                   entries)))
            (should user-entry)
            (pichat-test-rpc-call session "set_thinking_level"
                                  (list :level "low"))
            (pichat-test-rpc-call session "fork"
                                  (list :entryId (plist-get user-entry :id)))
            (let ((forked (funcall state)))
              (should (equal "high" (plist-get forked :thinkingLevel)))
              (should (equal "pichat-fake-reasoning"
                             (plist-get (plist-get forked :model) :id)))))
          (setq settings-after
                (pichat-test-integration--read-settings agent-dir))
          (should (equal "minimal"
                         (plist-get settings-before :defaultThinkingLevel)))
          (should (equal (plist-get settings-before :defaultThinkingLevel)
                         (plist-get settings-after :defaultThinkingLevel)))))))

  (ert-deftest pichat-integration-startup-thinking-clamps-on-non-reasoning-model ()
    (pichat-test-with-integration-session
        (session :preset 'standard
                 :script '(:turns [])
                 :before-start
                 (setq pichat-pi-extra-args '("--thinking" "high")))
      (let* ((state (pichat-test-integration--rpc-state session))
             (model (plist-get state :model)))
        (should (equal "pichat-fake" (plist-get model :id)))
        (should-not (plist-get model :reasoning))
        (should (equal "off" (plist-get state :thinkingLevel))))))

  (ert-deftest pichat-integration-launcher-forwards-thinking-and-reports-clamp ()
    (pichat-test-with-integration-session
        (session :preset 'standard :script '(:turns []))
      (let ((original-message (symbol-function 'message))
            (pichat-chat-stop-session-on-kill nil)
            (context (pichat--make-launch-context #'ignore))
            messages launched)
        (unwind-protect
            (cl-letf* (((symbol-function 'message)
                        (lambda (format &rest args)
                          (when format
                            (push (apply #'format format args) messages))
                          (apply original-message format args)))
                       ((symbol-function 'transient-args)
                        (lambda (_command) '("--thinking=high")))
                       ((symbol-function 'pichat--launch-menu-context)
                        (lambda (&rest _) context)))
              (setq launched
                    (call-interactively #'pichat-launch-execute))
              (pichat-test-wait-until
               (lambda ()
                 (and (pichat-session-p launched)
                      (eq launched pichat-current-session)
                      (equal "off" (pichat-session-thinking-level launched))))
               15 "launcher thinking runtime state")
              (should (equal "high" (pichat-session-startup-thinking launched)))
              (should (equal "high"
                             (cadr (member "--thinking"
                                           (pichat-session-rpc-command launched)))))
              (should (equal (list "Requested high thinking. Pi reports off")
                             (cl-remove-if-not
                              (lambda (text) (string-prefix-p "Requested " text))
                              messages))))
          (when (pichat-session-p launched)
            (ignore-errors (pichat-stop-session launched))
            (ignore-errors (pichat-forget-session launched)))))))

  (ert-deftest pichat-integration-manager-naming-readback-and-empty-name-rejection ()
    (pichat-test-with-integration-session
        (session :script '(:turns []))
      (pichat-register-session session)
      (let ((alias (pichat-session-manager-runtime-label session)))
        (with-temp-buffer
          (pichat-session-manager-mode)
          (revert-buffer nil t)
          (goto-char (point-min))
          (cl-letf (((symbol-function 'read-string) (lambda (&rest _) "Manager name")))
            (call-interactively #'pichat-session-manager-name))
          (pichat-test-wait-until
           (lambda () (equal "Manager name" (pichat-session-name session)))
           nil "manager naming authoritative readback")
          (should (equal "Manager name" (pichat-session-manager-runtime-label session)))
          ;; Supported Pi rejects blank names; no invented clear-name operation.
          (dolist (name '("" "  "))
            (let (failure)
              (pichat-rpc-send
               session "set_session_name" (list :name name)
               (lambda (&rest _) (ert-fail "Pi accepted a blank session name"))
               (lambda (response _s) (setq failure response)))
              (pichat-test-wait-until (lambda () failure) nil "empty-name rejection")
              (should (string-match-p "cannot be empty" (plist-get failure :error)))))
          (let ((readbacks 0))
            (cl-letf (((symbol-function 'read-string) (lambda (&rest _) ""))
                      ((symbol-function 'pichat-backend-get-state)
                       (lambda (&rest _) (cl-incf readbacks))))
              (call-interactively #'pichat-session-manager-name)
              (pichat-test-wait-until
               (lambda () (= 0 (hash-table-count (pichat-session-pending-responses session))))
               nil "manager rejected naming response")
              (should (= 0 readbacks))))
          (pichat-test-rpc-call session "get_state")
          (should (equal "Manager name" (pichat-session-name session)))
          (should (equal alias
                         (pichat-session-manager--alias (pichat-session-runtime-id session))))))))

  (ert-deftest pichat-integration-model-selection-session-name-and-stats-round-trip ()
    (pichat-test-with-integration-session
        (session :script '(:turns []))
      (pichat-test-rpc-call session "set_model"
                            (list :provider "pichat-fake" :modelId "pichat-fake"))
      (pichat-test-rpc-call session "set_session_name" (list :name "Retirement Test"))
      (let* ((state-response (pichat-test-rpc-call session "get_state"))
             (state (plist-get state-response :data))
             (stats-response (pichat-test-rpc-call session "get_session_stats")))
        (should (equal "pichat-fake" (plist-get (plist-get state :model) :id)))
        (should (equal "Retirement Test" (plist-get state :sessionName)))
        (should (plist-get stats-response :success))
        (should (equal "Retirement Test" (pichat-session-name session))))))

  (ert-deftest pichat-integration-model-list-and-thinking-level-use-fake-model ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :script '(:turns []))
      (let* ((models-response (pichat-test-rpc-call session "get_available_models"))
             (models (plist-get (plist-get models-response :data) :models)))
        (should (cl-find-if (lambda (model)
                              (and (equal "pichat-fake" (plist-get model :provider))
                                   (equal "pichat-fake" (plist-get model :id))))
                            models))
        ;; Pi 0.84 serves and validates models from the same cache snapshot.
        (dolist (model models)
          (should
           (plist-get
            (pichat-test-rpc-call
             session "set_model"
             (list :provider (plist-get model :provider)
                   :modelId (plist-get model :id)))
            :success)))
        (pichat-test-rpc-call
         session "set_model"
         (list :provider "pichat-fake" :modelId "pichat-fake")))
      (pichat-test-rpc-call session "set_thinking_level" (list :level "high"))
      (let* ((state-response (pichat-test-rpc-call session "get_state"))
             (state (plist-get state-response :data)))
        ;; The fake model declares no reasoning support, so Pi clamps thinking off.
        (should (equal "off" (plist-get state :thinkingLevel))))))

  (ert-deftest pichat-integration-reference-text-reaches-fake-provider-context ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :script '(:turns [(:expectContextIncludes ["References:"
                                                            "sample.el"
                                                            "What does this code do?"]
                                   :text "reference observed")]))
      (let ((pichat-chat-render-markdown nil)
            (pichat-chat-stop-session-on-kill nil)
            buffer source-buffer source-file)
        (unwind-protect
            (progn
              (setq buffer (pichat-chat-open session))
              (setq source-file (expand-file-name "sample.el" project-dir))
              (with-temp-file source-file
                (insert "(defun sample ()\n  42)\n"))
              (setq source-buffer (find-file-noselect source-file))
              (with-current-buffer source-buffer
                (goto-char (point-min))
                (set-mark (point-max))
                (setq mark-active t)
                (let ((pichat-current-session session))
                  (pichat-add-reference nil)))
              (with-current-buffer buffer
                (goto-char (point-max))
                (insert "What does this code do?"))
              (pichat-test-chat-send-current-and-wait session buffer)
              (pichat-test-wait-for-buffer-contains buffer "reference observed"))
          (when (buffer-live-p source-buffer)
            (kill-buffer source-buffer))
          (when (buffer-live-p buffer)
            (kill-buffer buffer))))))

  (ert-deftest pichat-integration-tree-display-fork-clone-and-saved-switch ()
    (pichat-test-with-integration-session
        (session :script '(:turns [(:text "branch answer")
                                   (:expectContextIncludes "fork work"
                                    :text "fork answer")]))
      (pichat-test-prompt-and-wait session "branch prompt")
      (let* ((state (plist-get (pichat-test-rpc-call session "get_state") :data))
             (original-file (plist-get state :sessionFile))
             (entries (plist-get (plist-get
                                  (pichat-test-rpc-call session "get_entries") :data)
                                 :entries))
             (user-entry (cl-find-if
                          (lambda (entry)
                            (and (equal "message" (plist-get entry :type))
                                 (equal "user"
                                        (plist-get (plist-get entry :message) :role))))
                          entries))
             (tree-response (pichat-test-rpc-call session "get_tree"))
             (tree-buffer (generate-new-buffer " *pichat-tree-test*"))
             clone-file fork-file chat-buffer)
        (unwind-protect
            (progn
              (pichat-sessions--refresh-from-response tree-response session tree-buffer)
              (with-current-buffer tree-buffer
                (should (> (length pichat-sessions--visible-rows) 0))
                (should (text-property-not-all
                         (point-min) (point-max)
                         'pichat-session-entry-id nil)))
              (pichat-test-rpc-call session "clone")
              (setq clone-file
                    (plist-get (plist-get (pichat-test-rpc-call session "get_state") :data)
                               :sessionFile))
              (should (file-exists-p clone-file))
              (should-not (equal original-file clone-file))
              (pichat-test-rpc-call session "switch_session"
                                    (list :sessionPath original-file))
              (pichat-test-rpc-call session "fork"
                                    (list :entryId (plist-get user-entry :id)))
              (setq fork-file
                    (plist-get (plist-get (pichat-test-rpc-call session "get_state") :data)
                               :sessionFile))
              (pichat-test-prompt-and-wait session "fork work")
              (should (file-exists-p fork-file))
              (should-not (member fork-file (list original-file clone-file)))
              (pichat-test-rpc-call session "switch_session"
                                    (list :sessionPath original-file))
              (pichat-test-rpc-call session "get_state")
              (let ((pichat-chat-stop-session-on-kill nil))
                (setq chat-buffer (pichat-chat-open session))
                (with-current-buffer chat-buffer (pichat-chat-repaint))
                (pichat-test-wait-for-buffer-contains chat-buffer "branch answer")))
          (when (buffer-live-p tree-buffer) (kill-buffer tree-buffer))
          (when (buffer-live-p chat-buffer) (kill-buffer chat-buffer))))))

  (ert-deftest pichat-integration-manual-run-local-model-is-managed-file-free-and-not-global ()
    (pichat-test-require-pi)
    (pichat-test-with-clean-state
      (pichat-test-with-temp-dir project-dir
        (pichat-test-with-temp-dir agent-dir
          (pichat-test-with-temp-dir session-dir
            (let* ((manual-model "pichat-fake/vendor/unlisted-model")
                   (script-file
                    (expand-file-name "fake-provider-script.json" project-dir))
                   (status-file
                    (expand-file-name "fake-provider-status.json" project-dir))
                   (settings-file (expand-file-name "settings.json" agent-dir))
                   (process-environment
                    (append
                     (list "PI_OFFLINE=1" "PI_SKIP_VERSION_CHECK=1"
                           "PI_TELEMETRY=0"
                           (concat "PI_CODING_AGENT_DIR=" agent-dir)
                           (concat "PI_CODING_AGENT_SESSION_DIR=" session-dir)
                           (concat "PICHAT_FAKE_PROVIDER_SCRIPT=" script-file)
                           (concat "PICHAT_FAKE_PROVIDER_STATUS=" status-file))
                     process-environment))
                   (pichat-rpc-command nil)
                   (pichat-default-preset 'standard)
                   (pichat-pi-executable pichat-test-pi-executable)
                   (pichat-pi-default-args
                    '("--mode" "rpc" "--offline" "--no-approve"
                      "--no-builtin-tools" "--no-context-files" "--no-skills"
                      "--no-prompt-templates" "--no-themes" "--no-extensions"))
                   (pichat-default-model nil)
                   (pichat-pi-session-dir session-dir)
                   (pichat-bridge-extension-file nil)
                   (pichat-pi-extra-args
                    (list "-e" pichat-test-fake-provider-extension))
                   (scope (list (concat "project:" project-dir)
                                project-dir "ephemeral@test"))
                   session)
              (with-temp-file script-file
                (insert
                 (json-serialize '(:turns [(:text "ephemeral reply")])
                                 :false-object :json-false :null-object nil)))
              (with-temp-file settings-file
                (insert
                 (json-serialize
                  '(:defaultProvider "sentinel-provider"
                    :defaultModel "sentinel-model")
                  :false-object :json-false :null-object nil)))
              (unwind-protect
                  (let ((default-directory project-dir))
                    (cl-letf (((symbol-function 'completing-read)
                               (lambda (_prompt choices _predicate require-match
                                        &rest _args)
                                 (should-not require-match)
                                 (should-not (assoc manual-model choices))
                                 manual-model))
                              ((symbol-function 'pichat-rpc-set-model)
                               (lambda (&rest _args)
                                 (ert-fail "manual launch used RPC set_model"))))
                      (should-not
                       (pichat--open-launch-profile
                        (list :scope scope :reuse 'new
                              :persistence 'ephemeral :model 'prompt
                              :display-function #'ignore)
                        project-dir))
                      (pichat-test-wait-until
                       (lambda ()
                         (cl-find-if
                          (lambda (candidate)
                            (equal manual-model
                                   (pichat-session-startup-model candidate)))
                          (pichat-session-list)))
                       10 "run-local selected-model runtime")
                      (setq session
                            (cl-find-if
                             (lambda (candidate)
                               (equal manual-model
                                      (pichat-session-startup-model candidate)))
                             (pichat-session-list)))
                    (let* ((state-response
                            (pichat-test-rpc-call session "get_state"))
                           (model (plist-get (plist-get state-response :data)
                                             :model)))
                      (should (equal "pichat-fake" (plist-get model :provider)))
                      (should (equal "vendor/unlisted-model"
                                     (plist-get model :id))))
                    (pichat-test-rpc-call
                     session "set_auto_retry" (list :enabled :json-false))
                    (pichat-test-rpc-call
                     session "set_auto_compaction" (list :enabled :json-false))
                    (should (= 1 (cl-count "--no-session"
                                           (pichat-session-rpc-command session)
                                           :test #'equal)))
                    (should (= 1 (cl-count "--model"
                                           (pichat-session-rpc-command session)
                                           :test #'equal)))
                    (should (equal (list "--model" manual-model)
                                   (last (pichat-session-rpc-command session) 2)))
                    (should (equal manual-model
                                   (pichat-session-startup-model session)))
                    (should (eq 'ephemeral
                                (pichat-session-persistence session)))
                    (should (eq session
                                (pichat-session-by-runtime-id
                                 (pichat-session-runtime-id session))))
                    (pichat-test-prompt-and-wait session "ephemeral prompt")
                    (pichat-test-rpc-call session "get_state")
                    (should-not (pichat-session-session-file session))
                    (should-not
                     (directory-files session-dir nil
                                      directory-files-no-dot-files-regexp))
                    (pichat-test-assert-provider-script-consumed status-file)
                    (let ((settings
                           (with-temp-buffer
                             (insert-file-contents settings-file)
                             (json-parse-buffer
                              :object-type 'plist :array-type 'list
                              :null-object nil :false-object nil))))
                      (should (equal "sentinel-provider"
                                     (plist-get settings :defaultProvider)))
                      (should (equal "sentinel-model"
                                     (plist-get settings :defaultModel))))
                    (pichat-rpc-stop session)
                    (pichat-forget-session session)
                    (should-not
                     (pichat-session-by-runtime-id
                      (pichat-session-runtime-id session)))))
                (when session
                  (ignore-errors (pichat-rpc-stop session))
                  (ignore-errors (pichat-forget-session session))))))))))

  (ert-deftest pichat-integration-new-session-and-switch-repaints-from-persisted-session ()
    (pichat-test-with-integration-session
        (session :script '(:turns [(:text "before switch")]))
      (let ((pichat-chat-render-markdown nil)
            (pichat-chat-stop-session-on-kill nil)
            buffer old-file)
        (unwind-protect
            (progn
              (setq buffer (pichat-chat-open session))
              (pichat-test-chat-send-and-wait session buffer "old prompt")
              (setq old-file (pichat-session-session-file session))
              (pichat-test-rpc-call session "new_session")
              (pichat-test-rpc-call session "get_state")
              (should-not (equal old-file (pichat-session-session-file session)))
              (pichat-test-rpc-call session "switch_session" (list :sessionPath old-file))
              (pichat-test-rpc-call session "get_state")
              (with-current-buffer buffer
                (pichat-chat-repaint))
              (pichat-test-wait-for-buffer-contains buffer "old prompt")
              (pichat-test-wait-for-buffer-contains buffer "before switch"))
          (when (buffer-live-p buffer)
            (kill-buffer buffer)))))))

(when pichat-test-include-integration
  (ert-deftest pichat-integration-reconfigure-bridge-reconnects ()
    (pichat-test-with-integration-session
        (session :extensions (list pichat-test-bridge-extension)
                 :script '(:turns [(:text "bridge restart answer")]))
      (let ((pichat-chat-stop-session-on-kill nil)
            buffer result)
        (unwind-protect
            (progn
              (setq buffer (pichat-chat-open session))
              (pichat-test-chat-send-and-wait session buffer "bridge before restart")
              (pichat-test-assert-provider-script-consumed status-file)
              (pichat-test-wait-until
               (lambda () (pichat-chat-canonical-entry-cache session)) 4
               "bridge conversation synchronized before restart")
              (let* ((old-command (pichat-session-rpc-command session))
                     (pichat-pi-executable (car old-command))
                     (pichat-pi-default-args
                      (cl-remove "--no-builtin-tools"
                                 (butlast (cdr old-command) 2) :test #'equal))
                     (pichat-pi-extra-args nil)
                     (pichat-rpc-command nil)
                     (requested (pichat-reconfigure-select-preset
                                 (pichat-reconfigure-captured-configuration session)
                                 'coding)))
                (pichat-reconfigure-restart
                 (pichat-reconfigure-capture-origin session) requested
                 (lambda (success reason) (setq result (list success reason))))
                (pichat-test-wait-until (lambda () result) 15
                                        "bridge restart result")
                (should (car result))
                (pichat-test-prompt-and-wait session "after bridge restart")))
          (when (buffer-live-p buffer) (kill-buffer buffer))))))

  (ert-deftest pichat-integration-bridge-startup-without-chat-buffer ()
    ;; Startup replies must not depend on opening the chat view.
    (pichat-test-with-integration-session
        (session :preset 'manual
                 :selection '(:builtins nil :emacs ("pichat_test_headless"))
                 :before-start
                 (pichat-define-tool pichat_test_headless () "ready")
                 :script '(:turns [(:expectTool (:name "pichat_test_headless")
                                    :text "ready")]))
      (should-not (buffer-live-p (pichat-session-buffer session)))
      (pichat-test-wait-until
       (lambda ()
         (cl-find-if (lambda (event)
                       (equal "synchronized:1" (plist-get event :statusText)))
                     (pichat-session-event-log session)))
       8 (format "bridge readiness without a chat view: %S" (pichat-session-event-log session)))
      (should-not (cl-find-if (lambda (event)
                               (string-prefix-p "incompatible-protocol"
                                                (or (plist-get event :statusText) "")))
                             (pichat-session-event-log session)))
      (pichat-test-prompt-and-wait session "check tool")))

  (ert-deftest pichat-integration-reconfigure-replaces-emacs-tool-selection ()
    ;; Confirmed reconfiguration is the only way to change a live runtime's
    ;; Emacs-defined exposure; the replacement declares exactly the new set.
    (pichat-test-with-integration-session
        (session :extensions (list pichat-test-bridge-extension)
                 :preset 'manual :selection '(:builtins nil :emacs ("pichat_test_before"))
                 :before-start
                 (progn
                   (pichat-define-tool pichat_test_before (:group "Restart") "before")
                   (pichat-define-tool pichat_test_after (:group "Restart") "after"))
                 :script '(:turns [(:expectTool (:name "pichat_test_before")
                                    :expectToolAbsent "pichat_test_after"
                                    :text "before restart")]))
      (let ((pichat-chat-stop-session-on-kill nil)
            buffer result)
        (unwind-protect
            (progn
              (setq buffer (pichat-chat-open session))
              (pichat-test-chat-send-and-wait session buffer "before restart")
              (pichat-test-assert-provider-script-consumed status-file)
              (pichat-test-wait-until
               (lambda () (pichat-chat-canonical-entry-cache session)) 4
               "conversation synchronized before restart")
              ;; The replacement process reads a fresh provider script.
              (with-temp-file script-file
                (insert (json-serialize
                         '(:turns [(:expectTool (:name "pichat_test_after")
                                    :expectToolAbsent "pichat_test_before"
                                    :text "after restart")]))))
              (let ((requested (pichat-reconfigure-select-tools
                                (pichat-reconfigure-captured-configuration session)
                                '(:builtins nil :emacs ("pichat_test_after")))))
                (should (pichat-reconfigure-effective-change-p
                         (pichat-reconfigure-captured-configuration session) requested))
                (pichat-reconfigure-restart
                 (pichat-reconfigure-capture-origin session) requested
                 (lambda (success reason) (setq result (list success reason)))))
              (pichat-test-wait-until (lambda () result) 15 "Emacs-tool restart result")
              (should (car result))
              (should (equal '("pichat_test_after")
                             (plist-get (pichat-session-tool-selection session) :emacs)))
              (pichat-test-prompt-and-wait session "after restart")
              (let ((call (lambda (name)
                            (json-parse-string
                             (pichat-tool-bridge-execute-json
                              (format "{\"name\":\"%s\",\"params\":{}}" name) session)
                             :object-type 'plist :false-object nil))))
                (should (plist-get (funcall call "pichat_test_before") :isError))
                (should-not (plist-get (funcall call "pichat_test_after") :isError))))
          (when (buffer-live-p buffer) (kill-buffer buffer))))))

  (ert-deftest pichat-integration-selected-saved-launch-respects-owner-and-preset ()
    (pichat-test-with-integration-session
        (session :script '(:turns [(:text "selected saved answer")]))
      (let ((pichat-chat-render-markdown nil)
            (pichat-chat-stop-session-on-kill nil)
            buffer selected opened result)
        (unwind-protect
            (progn
              (setq buffer (pichat-chat-open session))
              (pichat-test-chat-send-and-wait session buffer "selected question")
              (pichat-test-assert-provider-script-consumed status-file)
              (let* ((id (pichat-session-id session))
                     (file (pichat-session-session-file session))
                     (cwd (pichat-session-runtime-cwd session))
                     (old-command (pichat-session-rpc-command session))
                     (pichat-pi-executable (car old-command))
                     (pichat-pi-default-args
                      (cl-remove "--no-builtin-tools"
                                 (butlast (cdr old-command) 2) :test #'equal))
                     (pichat-pi-extra-args nil)
                     (pichat-rpc-command nil)
                     (scope (list "global|local|selected-test"
                                  project-dir "selected-test"))
                     (selection (pichat-sessions-selection
                                 file cwd pichat-transport-local
                                 (list :session-id id :title "Selected test")))
                     (profile (list :scope scope :target 'local :reuse 'new
                                    :persistence 'persistent :preset 'coding
                                    :model 'default
                                    :conversation (list :kind 'saved
                                                        :selection selection)
                                    :display-function #'pichat-chat-open)))
                (pichat-stop-session session)
                (setq opened (pichat--open-launch-profile profile project-dir))
                (pichat-test-wait-until
                 (lambda () (and (pichat-session-p opened)
                                 (pichat-chat-canonical-entry-cache opened)))
                 10 "selected conversation authoritative synchronization")
                (should (eq opened pichat-current-session))
                (should (equal id (pichat-session-id opened)))
                (should (equal file (pichat-session-session-file opened)))
                (should (equal (car scope)
                               (pichat-session-owner-scope-key opened)))
                (should (eq 'coding (plist-get (pichat-session-preset-spec opened)
                                                :name)))
                ;; Canonical cache publication can precede READY/claim release.
                (pichat-test-wait-until
                 (lambda ()
                   (not (gethash (pichat-saved-session-file-key
                                  pichat-transport-local file)
                                 pichat--source-reservations)))
                 5 "selected-launch completion releases the source claim")
                (pichat-test-prompt-and-wait opened "after selection")))
          (when (buffer-live-p buffer) (kill-buffer buffer))
          (when (pichat-session-p opened)
            (when-let* ((new-buffer (pichat-session-buffer opened)))
              (when (buffer-live-p new-buffer) (kill-buffer new-buffer)))
            (ignore-errors (pichat-rpc-stop opened)))))))

  (ert-deftest pichat-integration-reconfigure-failure-retains-chat-and-restores ()
    (pichat-test-with-integration-session
        (session :script '(:turns [(:text "retained old answer")]))
      (let ((pichat-chat-render-markdown nil)
            (pichat-chat-stop-session-on-kill nil)
            buffer failed restored)
        (unwind-protect
            (progn
              (setq buffer (pichat-chat-open session))
              (pichat-test-chat-send-and-wait session buffer "retained question")
              (pichat-test-assert-provider-script-consumed status-file)
              (pichat-test-wait-until
               (lambda () (pichat-chat-canonical-entry-cache session)) 4
               "pre-restart canonical cache")
              (let* ((id (pichat-session-id session))
                     (runtime-id (pichat-session-runtime-id session))
                     (old-command (pichat-session-rpc-command session))
                     (pichat-pi-executable (car old-command))
                     (pichat-pi-default-args
                      (cl-remove "--no-builtin-tools"
                                 (butlast (cdr old-command) 2) :test #'equal))
                     (pichat-pi-extra-args nil)
                     (pichat-rpc-command nil)
                     (previous (pichat-reconfigure-captured-configuration session))
                     (requested (pichat-reconfigure-select-preset
                                 previous 'coding)))
                (cl-letf (((symbol-function 'pichat-reconfigure--start-replacement)
                           (lambda (_operation)
                             (error "Injected post-shutdown startup failure"))))
                  (pichat-reconfigure-restart
                   (pichat-reconfigure-capture-origin session) requested
                   (lambda (success reason) (setq failed (list success reason))))
                  (pichat-test-wait-until (lambda () failed) 10
                                          "injected post-stop failure"))
                (should-not (car failed))
                (should (string-match-p "Injected post-shutdown"
                                        (cadr failed)))
                (should-not (pichat-session-alive-p session))
                (should (eq 'failed
                            (plist-get (pichat-session-restart-operation session)
                                       :phase)))
                (with-current-buffer buffer
                  (should pichat-chat--restart-staging)
                  (should (string-match-p "retained old answer"
                                          (buffer-string))))
                (pichat-reconfigure-recover
                 session 'restore
                 (lambda (success reason) (setq restored (list success reason))))
                (pichat-test-wait-until (lambda () restored) 15
                                        "restore previous runtime")
                (should (car restored))
                (should-not (pichat-session-restart-operation session))
                (should (eq session (pichat-session-by-runtime-id runtime-id)))
                (should (equal id (pichat-session-id session)))
                (should (eq 'standard
                            (plist-get (pichat-session-preset-spec session) :name)))
                (pichat-test-prompt-and-wait session "after recovery")))
          (when (buffer-live-p buffer) (kill-buffer buffer))))))

  (ert-deftest pichat-integration-reconfigure-empty-unwritten-session-changes-source ()
    (pichat-test-with-integration-session
        (session :script '(:turns [(:text "answer after empty restart")]))
      (let* ((pichat-chat-render-markdown nil)
             (pichat-chat-stop-session-on-kill nil)
             (old-command (pichat-session-rpc-command session))
             (pichat-pi-executable (car old-command))
             (pichat-pi-default-args
              (cl-remove "--no-builtin-tools"
                         (butlast (cdr old-command) 2) :test #'equal))
             (pichat-pi-extra-args nil)
             (pichat-rpc-command nil)
             (pichat-default-preset 'manual)
             buffer compose result)
        (unwind-protect
            (progn
              (pichat-rpc-stop session)
              (pichat-forget-session session)
              (setq session (pichat-start-session project-dir))
              (pichat-test-rpc-call session "get_state")
              (setq buffer (pichat-chat-open session t))
              (pichat-test-wait-until
               (lambda () (pichat-chat-canonical-entry-cache session)) 5
               "empty canonical Pi session")
              (let* ((old-id (pichat-session-id session))
                     (old-file (pichat-session-session-file session))
                     (old-process (pichat-session-process session))
                     (runtime-id (pichat-session-runtime-id session))
                     (requested (pichat-reconfigure-select-preset
                                 (pichat-reconfigure-captured-configuration session)
                                 'coding)))
                (should-not (file-exists-p old-file))
                (with-current-buffer buffer
                  (pichat-chat--set-input-text "draft for new Pi session")
                  (setq compose
                        (pichat-chat-navigation-open-compose
                         buffer #'pichat-chat--replace-from-compose
                         "compose survives" 0
                         (pichat-chat--compose-source-token)
                         #'pichat-chat--compose-source-valid-p)))
                (pichat-reconfigure-restart
                 (pichat-reconfigure-capture-origin session) requested
                 (lambda (success reason) (setq result (list success reason))))
                (pichat-test-wait-until (lambda () result) 15 "empty Pi restart")
                (should (car result))
                (should (eq session (pichat-session-by-runtime-id runtime-id)))
                (should (eq buffer (pichat-session-buffer session)))
                (should (not (eq old-process (pichat-session-process session))))
                (should (not (equal old-id (pichat-session-id session))))
                (should (not (equal old-file (pichat-session-session-file session))))
                (should-not (file-exists-p old-file))
                (should (eq 'coding (plist-get (pichat-session-preset-spec session)
                                                :name)))
                (with-current-buffer buffer
                  (should (equal "draft for new Pi session"
                                 (pichat-chat--input-text)))
                  (should (equal (pichat-session-id session)
                                 pichat-chat--source-session-id))
                  (should (pichat-chat--compose-source-valid-p
                           (buffer-local-value
                            'pichat-chat-compose-target-token compose))))
                ;; Opening from another device/frame must use runtime ownership,
                ;; not create a new chat from the replacement Pi session's name.
                (let ((handlers (copy-sequence
                                 (gethash 'rpc-event
                                          (pichat-session-event-handlers session)))))
                  (pichat-session-manager-display-chat-current-tab session)
                  (should (eq buffer (pichat-session-buffer session)))
                  (should (equal handlers
                                 (gethash 'rpc-event
                                          (pichat-session-event-handlers session)))))
                (with-current-buffer buffer
                  (should (equal "draft for new Pi session"
                                 (pichat-chat--input-text))))
                (pichat-test-chat-send-and-wait
                 session buffer "new Pi session gets first turn")
                (pichat-test-wait-until
                 (lambda () (file-exists-p (pichat-session-session-file session)))
                 5 "new saved Pi session file")
                (pichat-test-assert-provider-script-consumed status-file)))
          (when (buffer-live-p compose) (kill-buffer compose))
          (when (buffer-live-p buffer) (kill-buffer buffer))))))

  (ert-deftest pichat-integration-reconfigure-empty-startup-failure-restores ()
    (pichat-test-with-integration-session
        (session :script '(:turns []))
      (let ((pichat-chat-render-markdown nil)
            (pichat-chat-stop-session-on-kill nil)
            buffer failed recovered)
        (unwind-protect
            (progn
              (setq buffer (pichat-chat-open session t))
              (pichat-test-wait-until
               (lambda () (pichat-chat-canonical-entry-cache session)) 5
               "empty canonical source before failure")
              (let* ((old-id (pichat-session-id session))
                     (old-file (pichat-session-session-file session))
                     (runtime-id (pichat-session-runtime-id session))
                     (old-command (pichat-session-rpc-command session))
                     (pichat-pi-executable (car old-command))
                     (pichat-pi-default-args
                      (cl-remove "--no-builtin-tools"
                                 (butlast (cdr old-command) 2) :test #'equal))
                     (pichat-pi-extra-args nil)
                     (pichat-rpc-command nil)
                     (requested (pichat-reconfigure-select-preset
                                 (pichat-reconfigure-captured-configuration session)
                                 'coding)))
                (with-current-buffer buffer
                  (pichat-chat--set-input-text "draft survives failed startup"))
                (cl-letf (((symbol-function 'pichat-reconfigure--start-replacement)
                           (lambda (_operation) (error "Injected empty startup failure"))))
                  (pichat-reconfigure-restart
                   (pichat-reconfigure-capture-origin session) requested
                   (lambda (success reason) (setq failed (list success reason))))
                  (pichat-test-wait-until (lambda () failed) 10
                                          "empty post-stop failure"))
                (should-not (car failed))
                (should (string-match-p "Injected empty startup failure"
                                        (cadr failed)))
                (should-not (pichat-session-alive-p session))
                (with-current-buffer buffer
                  (should pichat-chat--restart-staging)
                  (should (equal "draft survives failed startup"
                                 (pichat-chat--input-text))))
                (pichat-reconfigure-recover
                 session 'restore
                 (lambda (success reason) (setq recovered (list success reason))))
                (pichat-test-wait-until (lambda () recovered) 15
                                        "empty-session recovery")
                (should (car recovered))
                (should (eq session (pichat-session-by-runtime-id runtime-id)))
                (should-not (equal old-id (pichat-session-id session)))
                (should-not (equal old-file (pichat-session-session-file session)))
                (should-not (file-exists-p old-file))
                (with-current-buffer buffer
                  (should-not pichat-chat--restart-staging)
                  (should (equal "draft survives failed startup"
                                 (pichat-chat--input-text))))))
          (when (buffer-live-p buffer) (kill-buffer buffer))))))

  (ert-deftest pichat-integration-reconfigure-internal-restarts-same-conversation ()
    (pichat-test-with-integration-session
        (session :script '(:turns [(:text "restart preserved answer")]))
      (let ((pichat-chat-render-markdown nil)
            (pichat-chat-stop-session-on-kill nil)
            buffer result)
        (unwind-protect
            (progn
              (setq buffer (pichat-chat-open session))
              (pichat-test-chat-send-and-wait session buffer "restart question")
              (pichat-test-assert-provider-script-consumed status-file)
              (pichat-test-rpc-call session "set_steering_mode"
                                    '(:mode "one-at-a-time"))
              (pichat-test-rpc-call session "set_follow_up_mode"
                                    '(:mode "one-at-a-time"))
              (pichat-test-rpc-call session "set_auto_compaction"
                                    '(:enabled t))
              (pichat-test-rpc-call session "get_state")
              (pichat-test-wait-until
               (lambda () (pichat-chat-canonical-entry-cache session)) 4
               "canonical snapshot before internal restart")
              (let* ((id (pichat-session-id session))
                     (file (pichat-session-session-file session))
                     (runtime-id (pichat-session-runtime-id session))
                     (old-process (pichat-session-process session))
                     (old-command (pichat-session-rpc-command session))
                     (pichat-pi-executable (car old-command))
                     (pichat-pi-default-args
                      (cl-remove "--no-builtin-tools"
                                 (butlast (cdr old-command) 2) :test #'equal))
                     (pichat-pi-extra-args nil)
                     (pichat-rpc-command nil)
                     (requested (pichat-reconfigure-select-preset
                                 (pichat-reconfigure-captured-configuration session)
                                 'coding)))
                (let ((before (pichat-session-process session))
                      unchanged)
                  (pichat-reconfigure-restart
                   (pichat-reconfigure-capture-origin session)
                   (pichat-reconfigure-captured-configuration session)
                   (lambda (success reason)
                     (setq unchanged (list success reason))))
                  (pichat-test-wait-until (lambda () unchanged) 5 "no-op restart")
                  (should (car unchanged))
                  (should (eq before (pichat-session-process session))))
                (with-current-buffer buffer
                  (pichat-chat--set-input-text "unsent after restart"))
                (pichat-reconfigure-restart
                 (pichat-reconfigure-capture-origin session)
                 requested (lambda (success reason)
                             (setq result (list success reason))))
                (pichat-test-wait-until (lambda () result) 20 "local restart result")
                (message "PiChat internal restart result: %S" result)
                (should (car result))
                (should-not (eq old-process (pichat-session-process session)))
                (should-not (process-live-p old-process))
                (should (eq session (pichat-session-by-runtime-id runtime-id)))
                (should (equal id (pichat-session-id session)))
                (should (equal file (pichat-session-session-file session)))
                (should (eq 'coding (plist-get (pichat-session-preset-spec session)
                                                :name)))
                (let ((state (plist-get (pichat-test-rpc-call session "get_state")
                                        :data)))
                  (should (equal "one-at-a-time"
                                 (plist-get state :steeringMode)))
                  (should (equal "one-at-a-time"
                                 (plist-get state :followUpMode)))
                  (should (plist-get state :autoCompactionEnabled)))
                (with-current-buffer buffer
                  (should (equal "unsent after restart" (pichat-chat--input-text)))
                  (should (string-match-p "restart preserved answer"
                                          (buffer-string))))
                ;; The isolated fake provider starts a new process with its
                ;; script counter reset.  Verify interaction resumes and
                ;; consume that new process's single scripted turn.
                (pichat-test-prompt-and-wait session "after restart")))
          (when (buffer-live-p buffer) (kill-buffer buffer))))))

  (ert-deftest pichat-integration-reconfigure-after-unsynced-model-change ()
    "Pi persists `set_model' as a session entry without a chat sync.
Reconfiguration must verify the reload against Pi's fresh entries, so that
entry does not make the reloaded conversation look changed."
    (pichat-test-with-integration-session
        (session :script '(:turns [(:text "model change answer")]))
      (let ((pichat-chat-render-markdown nil)
            (pichat-chat-stop-session-on-kill nil)
            buffer result)
        (unwind-protect
            (progn
              (setq buffer (pichat-chat-open session))
              (pichat-test-chat-send-and-wait session buffer "model question")
              (pichat-test-assert-provider-script-consumed status-file)
              (pichat-test-wait-until
               (lambda () (pichat-chat-canonical-entry-cache session)) 4
               "canonical snapshot before model change")
              (let ((before (pichat-entry-cache-append-order
                             (pichat-chat-canonical-entry-cache session))))
                (pichat-test-rpc-call session "set_model"
                                      '(:provider "pichat-fake"
                                        :modelId "pichat-fake-reasoning"))
                (pichat-test-rpc-call session "get_state")
                (let ((entries (plist-get (plist-get (pichat-test-rpc-call
                                                      session "get_entries")
                                                     :data)
                                          :entries)))
                  ;; Precondition: Pi wrote an entry the chat has not synced.
                  (should (> (length entries) (length before)))
                  (should (equal before (pichat-entry-cache-append-order
                                         (pichat-chat-canonical-entry-cache
                                          session))))))
              (let* ((id (pichat-session-id session))
                     (old-command (pichat-session-rpc-command session))
                     (pichat-pi-executable (car old-command))
                     (pichat-pi-default-args
                      (cl-remove "--no-builtin-tools"
                                 (butlast (cdr old-command) 2) :test #'equal))
                     (pichat-pi-extra-args nil)
                     (pichat-rpc-command nil)
                     (requested (pichat-reconfigure-select-preset
                                 (pichat-reconfigure-captured-configuration session)
                                 'coding)))
                (pichat-reconfigure-restart
                 (pichat-reconfigure-capture-origin session)
                 requested (lambda (success reason)
                             (setq result (list success reason))))
                (pichat-test-wait-until (lambda () result) 20 "restart result")
                (should (equal '(t nil) result))
                (should (equal id (pichat-session-id session)))
                (should (equal "pichat-fake-reasoning"
                               (plist-get (plist-get (plist-get (pichat-test-rpc-call
                                                                 session "get_state")
                                                                :data)
                                                     :model)
                                          :id)))
                (with-current-buffer buffer
                  (should-not pichat-chat--restart-staging)
                  (should (string-match-p "model change answer"
                                          (buffer-string))))
                ;; The replacement fake provider resets its script counter.
                (pichat-test-prompt-and-wait session "after model restart")))
          (when (buffer-live-p buffer) (kill-buffer buffer))))))

  (defun pichat-test-reconfigure-model (&optional force-mismatch recovery-choice)
    "Exercise a real model-only restart, optionally recovering via RECOVERY-CHOICE.
FORCE-MISMATCH exercises a Pi reload that does not retain the startup model."
    (pichat-test-with-integration-session
        (session :script '(:turns [(:text "answer retained across model change")])
                 :settings '(:defaultProvider "pichat-fake" :defaultModel "pichat-fake"
                             :defaultThinkingLevel "high"))
      (let ((pichat-chat-render-markdown nil)
            (pichat-chat-stop-session-on-kill nil)
            buffer result writes)
        (unwind-protect
            (progn
              (setq buffer (pichat-chat-open session))
              (pichat-test-chat-send-and-wait session buffer "question before model change")
              (pichat-test-wait-until
               (lambda () (pichat-chat-canonical-entry-cache session)) 4 "canonical snapshot")
              (let* ((old-command (pichat-session-rpc-command session))
                     (old-process (pichat-session-process session))
                     (id (pichat-session-id session))
                     (file (pichat-session-session-file session))
                     (pichat-pi-executable (car old-command))
                     (pichat-pi-default-args
                      (cl-remove "--no-builtin-tools" (butlast (cdr old-command) 2)
                                 :test #'equal))
                     (pichat-pi-extra-args nil)
                     (pichat-rpc-command nil)
                     (base (pichat-reconfigure-captured-configuration session))
                     (target "pichat-fake/pichat-fake-reasoning")
                     (requested (plist-put (copy-sequence base) :model-override target))
                     (real-send (symbol-function 'pichat-rpc-send))
                     (real-start (symbol-function 'pichat-rpc-start))
                     (simulate-reload-mismatch force-mismatch)
                     (inject-failure recovery-choice)
                     (recovering nil)
                     (before (plist-get (pichat-test-rpc-call session "get_state") :data)))
                (should (equal "pichat-fake/pichat-fake" (pichat-reconfigure-effective-model base)))
                (should (pichat-reconfigure-effective-change-p base requested))
                (cl-letf (((symbol-function 'pichat-rpc-start)
                           (lambda (runtime argv &rest args)
                             (let ((expected (if (and recovering (eq recovery-choice 'restore))
                                                 (pichat-reconfigure-effective-model base)
                                               target)))
                               (should (equal (list "--model" expected) (last argv 2))))
                             (if (not simulate-reload-mismatch)
                                 (apply real-start runtime argv args)
                               (setq simulate-reload-mismatch nil)
                               ;; Pi 1.5.1 honors the startup pin at reload.
                               ;; Start with the old model to exercise a real
                               ;; post-reload mismatch and the real set_model.
                               (apply real-start runtime
                                      (append (butlast argv)
                                              (list (pichat-reconfigure-effective-model base)))
                                      args))))
                          ((symbol-function 'pichat-rpc-send)
                           (lambda (session type payload callback &optional failed)
                             (when (member type '("set_model" "set_thinking_level"))
                               (push type writes))
                             (if (and inject-failure (equal type "set_model"))
                                 (progn
                                   (setq inject-failure nil)
                                   ;; Pi writes the model entry but the transaction
                                   ;; does not receive a successful acknowledgement.
                                   (funcall real-send session type payload
                                            (lambda (_response session)
                                              (funcall failed '(:error "injected after model write") session))
                                            failed))
                               (funcall real-send session type payload callback failed)))))
                  (pichat-reconfigure-restart
                   (pichat-reconfigure-capture-origin session) requested
                   (lambda (success reason) (setq result (list success reason))))
                  (pichat-test-wait-until (lambda () result) 20 "model restart")
                  (when recovery-choice
                    (should-not (car result))
                    (should (string-match-p "injected after model write" (cadr result)))
                    (should-not (equal target (pichat-session-startup-model session)))
                    (setq result nil recovering t)
                    (pichat-reconfigure-recover
                     session recovery-choice
                     (lambda (success reason) (setq result (list success reason))))
                    (pichat-test-wait-until (lambda () result) 20 "model recovery")))
                (should (equal '(t nil) result))
                (should-not (process-live-p old-process))
                (should (equal id (pichat-session-id session)))
                (should (equal file (pichat-session-session-file session)))
                (when force-mismatch
                  (should (equal "set_model" (car (last writes))))
                  (unless recovery-choice
                    (should (equal '("set_model" "set_thinking_level") (reverse writes)))))
                (let* ((wanted (if (eq recovery-choice 'restore)
                                   (pichat-reconfigure-effective-model base) target))
                       (state (plist-get (pichat-test-rpc-call session "get_state") :data)))
                  (should (equal wanted (pichat-session-startup-model session)))
                  (should (equal wanted (pichat-reconfigure--model-reference (plist-get state :model))))
                  (should (equal (plist-get before :thinkingLevel) (plist-get state :thinkingLevel))))
                (with-temp-buffer
                  (insert-file-contents (expand-file-name "settings.json" agent-dir))
                  (let ((settings (json-parse-buffer :object-type 'plist)))
                    (should (equal "pichat-fake" (plist-get settings :defaultProvider)))
                    (should (equal "pichat-fake" (plist-get settings :defaultModel)))))
                (with-current-buffer buffer
                  (should-not pichat-chat--restart-staging)
                  (should (string-match-p "answer retained across model change" (buffer-string))))
                (pichat-test-prompt-and-wait session "after model restart")))
          (when (buffer-live-p buffer) (kill-buffer buffer))))))

  (ert-deftest pichat-integration-reconfigure-model-only ()
    (pichat-test-reconfigure-model))

  (ert-deftest pichat-integration-reconfigure-model-before-thinking ()
    (pichat-test-reconfigure-model t))

  (ert-deftest pichat-integration-reconfigure-model-retry-after-write ()
    (pichat-test-reconfigure-model t 'retry))

  (ert-deftest pichat-integration-reconfigure-model-restore-after-write ()
    (pichat-test-reconfigure-model t 'restore)))

(provide 'pichat-test-integration)
;;; pichat-test-integration.el ends here
