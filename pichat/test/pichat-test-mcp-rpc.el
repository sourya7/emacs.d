;;; pichat-test-mcp-rpc.el --- Exact Pi MCP allowlists over RPC -*- lexical-binding: t; -*-

;;; Commentary:

;; Test Pi's installed CLI and PiChat's runtime startup barrier.

;;; Code:

(require 'pichat-test-support)
(require 'pichat-test-job-support)

(defconst pichat-test-mcp-rpc--fixtures
  (expand-file-name "fixtures" (file-name-directory (or load-file-name buffer-file-name))))

(defun pichat-test-mcp-rpc--config (agent-dir auto-enable)
  "Write two local fixture servers to AGENT-DIR with AUTO-ENABLE."
  (let ((python (or (executable-find "python3") (ert-fail "MCP fixture needs python3")))
        (server (expand-file-name "mcp-server.py" pichat-test-mcp-rpc--fixtures)))
    (with-temp-file (expand-file-name "mcp.json" agent-dir)
      (insert (json-serialize
               `(:autoEnableCodemode ,auto-enable
                 :mcpServers
                 (:probe (:command ,python
                          :args [,server "coded" "deferred" "direct" "other" "other_direct"]
                          :exposure "codemode"
                          :toolExposure (:deferred "deferred" :direct "direct" :other_direct "direct"))
                  :peer (:command ,python :args [,server "coded" "direct"]
                         :exposure "codemode" :toolExposure (:direct "direct"))))
               :false-object :json-false)))))

(defun pichat-test-mcp-rpc--run (session status-file)
  "Return SESSION's tool result texts after checking fake provider STATUS-FILE."
  (pichat-test-prompt-and-wait session "Check the fixture tools")
  ;; The shared consumption check alone also accepts an error on the last turn.
  (let ((status (pichat-test-provider-status status-file)))
    (should status)
    (should-not (plist-get status :error)))
  (let* ((response (pichat-test-rpc-call session "get_messages"))
         (messages (plist-get (plist-get response :data) :messages)))
    (cl-loop for msg in messages
             when (equal (plist-get msg :role) "toolResult")
             collect (progn
                       (when (eq (plist-get msg :isError) t)
                         (ert-fail (format "Fixture tool failed: %S" msg)))
                       (mapconcat (lambda (item) (or (plist-get item :text) ""))
                                  (plist-get msg :content) "\n")))))

(defun pichat-test-mcp-rpc--direct (agent-dir gate)
  "Configure a direct MCP server under AGENT-DIR with optional runtime GATE."
  (let ((server (expand-file-name "mcp-server.py" pichat-test-mcp-rpc--fixtures)))
    (with-temp-file (expand-file-name "mcp.json" agent-dir)
      (insert (json-serialize
               `(:mcpServers
                 (:probe (:command ,(or (executable-find "python3") (ert-fail "Missing python3"))
                          :args ,(vconcat (list server) (when gate (list "--gate" gate))
                                          '("other" "one" "two"))
                          :exposure "direct"))))))))

(when pichat-test-include-integration
  (ert-deftest pichat-integration-mcp-bridge-keeps-late-direct-registration ()
    ;; Raw RPC bypasses PiChat's selection barrier. Make the first turn add
    ;; an Emacs tool before Pi's own direct-server wait finishes.
    (pichat-test-with-integration-session
        (session :no-session t :tools "read,probe_emacs,mcp__probe__one"
                 :extensions (list pichat-test-bridge-extension "builtin:mcp")
                 :before-start
                 (let ((gate (expand-file-name "gate" agent-dir)))
                   (with-temp-file gate (insert "discovered"))
                   (pichat-test-mcp-rpc--direct agent-dir gate))
                 :script '(:turns [(:expectDeclaredTools ["read" "probe_emacs" "mcp__probe__one"]
                                    :text "done")]))
      (let ((pichat-chat-stop-session-on-kill nil)
            (buffer (pichat-chat-open session))
            (gate (expand-file-name "gate" agent-dir))
            (definitions (symbol-function 'pichat-tool-bridge-definitions-json)))
        (unwind-protect
            (progn
              (pichat-test-rpc-call session "prompt" '(:message "/pichat-sync-tools"))
              (pichat-test-wait-until
               (lambda ()
                 (and (equal "waiting" (with-temp-buffer (insert-file-contents gate) (buffer-string)))
                      (with-current-buffer buffer
                        (equal "synchronized:0" (gethash "pichat-bridge" pichat-chat--extension-statuses)))))
               5 "bridge startup and pending MCP registration")
              (pichat-define-tool probe_emacs () "unused")
              (pichat-test-select-emacs-tools session "probe_emacs")
              (cl-letf (((symbol-function 'pichat-tool-bridge-definitions-json)
                         (lambda (owner)
                           (prog1 (funcall definitions owner)
                             (with-temp-file gate (insert "ready"))))))
                (pichat-test-prompt-and-wait session "Check the fixture tools"))
              (should-not (plist-get (pichat-test-provider-status status-file) :error)))
          (when (buffer-live-p buffer) (kill-buffer buffer))))))

  (ert-deftest pichat-integration-job-mcp-first-request ()
    (dolist (mode '(delayed immediate missing unavailable none))
      (ert-info ((format "Runtime MCP registration: %s" mode))
        (pichat-test-with-job-executor
            (:script (list :turns
                           (vector (list :expectDeclaredTools
                                         (if (eq mode 'none) ["read" "pichat_job_run_inspect"]
                                           ["read" "pichat_job_run_inspect"
                                            "mcp__probe__one" "mcp__probe__two"])
                                         :text "done"))))
          (pichat-job-tools-register)
          (let* ((pichat-presets (copy-tree pichat-presets))
                 (pichat-bridge-extension-file pichat-test-bridge-extension)
                 (pichat-pi-extra-args (append pichat-pi-extra-args '("-e" "builtin:mcp")))
                 (pichat-tool-discovery-timeout 3)
                 (gate (when (memq mode '(delayed missing)) (expand-file-name "gate" agent-dir))))
            (unless (eq mode 'unavailable)
              (pichat-test-mcp-rpc--direct agent-dir gate))
            (pichat-make-preset 'job-probe :tools '("read")
              :mcp (unless (eq mode 'none) '(("probe" . "one") ("probe" . "two")))
              :emacs-tools '("pichat_job_run_inspect"))
            (let* ((spec (pichat-job-launch-capture
                          "Probe" "Check tools" project-dir
                          '(:preset job-probe :model "pichat-fake/pichat-fake" :target local)))
                   (id (pichat-job-executor-submit executor spec))
                   (execution (gethash id (pichat-job-executor-contexts executor))))
              (when gate
                (pichat-test-wait-until
                 (lambda ()
                   (and (file-exists-p gate)
                        (equal "waiting" (with-temp-buffer (insert-file-contents gate) (buffer-string)))
                        (let ((session (pichat-job-execution-session execution)))
                          (when-let* ((buffer (and session (pichat-session-buffer session))))
                            (with-current-buffer buffer
                              (equal "synchronized:1" (gethash "pichat-bridge"
                                                              pichat-chat--extension-statuses)))))))
                 5 "runtime MCP server and bridge sync")
                (should-not (pichat-job-execution-submitted execution))
                (with-temp-file gate (insert (symbol-name mode))))
              (when (eq mode 'none)
                (should-not (pichat-session-rpc-startup-control
                             (pichat-job-execution-session execution))))
              (pichat-test-job-wait store id "finished")
              (let ((run (pichat-job-record store 'runs id))
                    (status (pichat-test-provider-status status-file)))
                (if (memq mode '(missing unavailable))
                    (progn
                      (should (equal "failed" (plist-get run :result)))
                      (should (string-match-p "mcp__probe__two" (plist-get run :reason)))
                      (should-not (pichat-job-execution-submitted execution))
                      (should (zerop (or (plist-get status :turnIndex) 0))))
                  (should-not (plist-get status :error))
                  (should (equal "completed" (plist-get run :result)))
                  (pichat-test-assert-provider-script-consumed status-file)))))))))

  (ert-deftest pichat-integration-mcp-runtime-derives-route-without-declaring-indirect-tools ()
    (pichat-test-with-presets
      (pichat-make-preset 'indirect :tools '("read") :mcp '(("probe" . "deferred")))
      (pichat-test-with-integration-session
          (session :preset 'indirect :no-session t
                   :extensions '("builtin:mcp" "builtin:codemode" "builtin:tool-search")
                   :before-start (pichat-test-mcp-rpc--config agent-dir :json-false)
                   :script '(:turns
                             [(:expectDeclaredTools ["read" "codemode"]
                               :toolCall
                               (:name "codemode" :arguments
                                (:code "const names = ALL_TOOLS.map(x => x.name).filter(n => n.startsWith('mcp__')); if (names.join(',') !== 'mcp__probe__deferred') throw Error(names.join(',')); text((await tools.mcp__probe__deferred({})).content[0].text);")))
                              (:expectDeclaredTools ["read" "codemode"] :text "done")]))
        (pcase-let ((`(,result) (pichat-test-mcp-rpc--run session status-file)))
          (should (string-match-p (regexp-quote "CALLED deferred") result)))
        (should-not (plist-get (pichat-session-tool-selection session) :extensions))
        (should (member "read,mcp__probe__deferred,codemode" (pichat-session-rpc-command session)))
        (should-not (member "--no-mcp" (pichat-session-rpc-command session))))))

  (ert-deftest pichat-integration-mcp-rpc-codemode-exact-allowlist ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :tools "codemode,mcp__probe__coded,mcp__probe__deferred,mcp__probe__direct"
                 :extensions '("builtin:mcp" "builtin:codemode")
                 :before-start (pichat-test-mcp-rpc--config agent-dir :json-false)
                 :script
                 '(:turns
                   [(:expectDeclaredTools ["codemode" "mcp__probe__direct"]
                     :toolCall
                     (:name "codemode" :arguments
                      (:code "const expected = 'mcp__probe__coded,mcp__probe__deferred,mcp__probe__direct';
const names = (items) => items.map(x => x.name).filter(n => n.startsWith('mcp__')).sort().join(',');
const all = names(ALL_TOOLS);
const ranked = names(await searchTools('fixture', { limit: 20 }));
if (all !== expected || ranked !== expected) throw Error(JSON.stringify({ all, ranked }));
for (const name of ['mcp__probe__other', 'mcp__probe__other_direct', 'mcp__peer__coded', 'mcp__peer__direct']) {
  if (name in tools) throw Error('Unexpected callable tool: ' + name);
}
for (const name of ['mcp__probe__coded', 'mcp__probe__deferred']) {
  text((await tools[name]({})).content[0].text);
}")))
                    (:expectDeclaredTools ["codemode" "mcp__probe__direct"]
                     :toolCall (:name "mcp__probe__direct"))
                    (:expectDeclaredTools ["codemode" "mcp__probe__direct"]
                     :text "done")]))
      (pcase-let ((`(,script-result ,direct-result)
                   (pichat-test-mcp-rpc--run session status-file)))
        (should (string-match-p (regexp-quote "CALLED coded") script-result))
        (should (string-match-p (regexp-quote "CALLED deferred") script-result))
        (should (equal "CALLED direct" direct-result)))))

  (ert-deftest pichat-integration-mcp-rpc-tool-search-exact-allowlist ()
    (pichat-test-with-integration-session
        (session :no-session t
                 :tools "tool_search,mcp__probe__coded,mcp__probe__deferred,mcp__probe__direct"
                 :extensions '("builtin:mcp" "builtin:tool-search" "builtin:codemode")
                 :before-start (pichat-test-mcp-rpc--config agent-dir t)
                 :script
                 '(:turns
                   [(:expectDeclaredTools ["tool_search" "mcp__probe__direct"]
                     :toolCall (:name "tool_search" :arguments (:query "fixture" :limit 20)))
                    (:expectDeclaredTools ["tool_search" "mcp__probe__direct"
                                           "mcp__probe__coded" "mcp__probe__deferred"]
                     :toolCall (:name "mcp__probe__coded"))
                    (:text "done")]))
      (pcase-let ((`(,search-result ,call-result)
                   (pichat-test-mcp-rpc--run session status-file)))
        (should (string-match-p (regexp-quote "mcp__probe__coded") search-result))
        (should (string-match-p (regexp-quote "mcp__probe__deferred") search-result))
        (should-not (string-match-p "mcp__peer__\\|mcp__probe__other" search-result))
        (should (equal "CALLED coded" call-result)))))

  (ert-deftest pichat-integration-mcp-rpc-codemode-auto-activation ()
    ;; No --tools here: distinguish MCP's auto-activation setting and capability
    ;; check from the separate effect of rejecting names outside an allowlist.
    (dolist (case '((t nil t) (:json-false nil nil) (t t nil)))
      (pcase-let* ((`(,auto-enable ,replacement ,active) case)
                   (extensions (append '("builtin:mcp" "builtin:codemode")
                                       (when replacement
                                         (list (expand-file-name "non-reaching-codemode.ts"
                                                                 pichat-test-mcp-rpc--fixtures)))))
                   (declared (vconcat (when active '("codemode"))
                                      '("mcp__peer__direct" "mcp__probe__direct"
                                        "mcp__probe__other_direct"))))
        (ert-info ((format "Auto-activation case: %S" case))
          (pichat-test-with-integration-session
              (session :no-session t :extensions extensions
                       :before-start (pichat-test-mcp-rpc--config agent-dir auto-enable)
                       :script (list :turns (vector (list :expectDeclaredTools declared :text "done"))))
            (should-not (pichat-test-mcp-rpc--run session status-file)))))))

  (ert-deftest pichat-integration-mcp-rpc-missing-or-non-reaching-route ()
    (dolist (case '(;; Naming an unavailable tool doesn't load its extension.
                    ("codemode" nil t nil)
                    ;; Neither available access tool can bypass the allowlist.
                    (nil ("builtin:codemode" "builtin:tool-search") t nil)
                    ;; An explicitly selected replacement runs its own code only.
                    ("codemode" ("builtin:codemode" :replacement) :json-false t)))
      (pcase-let* ((`(,route ,extensions ,auto-enable ,replaced) case)
                   (extensions (mapcar
                                (lambda (source)
                                  (if (eq source :replacement)
                                      (expand-file-name "non-reaching-codemode.ts"
                                                        pichat-test-mcp-rpc--fixtures)
                                    source))
                                extensions))
                   (tools (string-join (delq nil (list route "mcp__probe__coded"
                                                       "mcp__probe__direct")) ","))
                   (declared (if replaced
                                 ["codemode" "mcp__probe__direct"]
                               ["mcp__probe__direct"])))
        (ert-info ((format "Route case: %S" case))
          (pichat-test-with-integration-session
              (session :no-session t :tools tools
                       :extensions (cons "builtin:mcp" extensions)
                       :before-start (pichat-test-mcp-rpc--config agent-dir auto-enable)
                       :script (list :turns
                                     (if replaced
                                         (vector (list :expectDeclaredTools declared
                                                       :toolCall '(:name "codemode"))
                                                 (list :expectDeclaredTools declared :text "done"))
                                       (vector (list :expectDeclaredTools declared :text "done")))))
            (should (equal (when replaced '("NON_REACHING_REPLACEMENT"))
                           (pichat-test-mcp-rpc--run session status-file)))))))))

(provide 'pichat-test-mcp-rpc)
;;; pichat-test-mcp-rpc.el ends here
