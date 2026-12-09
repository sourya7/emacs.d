;;; pichat-test-presets-live-ui.el --- Isolated live Save preset as checks -*- lexical-binding: t; -*-

;;; Commentary:
;; Opt-in separate Emacs only; not loaded by the regular suite.  Drives the real
;; launcher, Tools list and model keys in a non-batch Emacs with a private
;; `custom-file', isolated Pi state, the offline fake provider and the offline
;; MCP fixture.  The indirect MCP scenario also launches a real runtime.
;; These are programmatic checks, not human visual review.
;; See TESTING.md.

;;; Code:

(require 'pichat-test-support)
(require 'pichat)

;; Fixture bindings unwind before the runner's `kill-emacs'.
(setq transient-save-history nil)

(defvar pichat-test-presets-live--answers nil
  "Queue of (PROMPT-REGEXP . INPUT) answered as minibuffers open.")

(defun pichat-test-presets-live--answer ()
  "Feed the queued answer whose regexp matches the current minibuffer prompt."
  (let* ((prompt (minibuffer-prompt))
         (entry (and prompt (cl-find-if (lambda (entry) (string-match-p (car entry) prompt))
                                        pichat-test-presets-live--answers))))
    (if (not entry)
        (message "Unanswered live prompt: %S" prompt)
      (setq pichat-test-presets-live--answers
            (delq entry pichat-test-presets-live--answers))
      (setq unread-command-events
            (append (listify-key-sequence (concat (cdr entry) "\r"))
                    unread-command-events)))))

(defun pichat-test-presets-live--expect (&rest answers)
  "Queue ANSWERS, alternating prompt regexps and inputs."
  (while answers
    (setq pichat-test-presets-live--answers
          (append pichat-test-presets-live--answers
                  (list (cons (pop answers) (pop answers)))))))

(defun pichat-test-presets-live--menu ()
  "Return the visible Transient menu text."
  (with-current-buffer (get-buffer " *transient*") (buffer-string)))

(defun pichat-test-presets-live--wait-menu (prefix regexp what)
  "Wait until Transient PREFIX shows REGEXP, described by WHAT."
  (condition-case err
      (pichat-test-wait-until
       (lambda ()
         (and transient--prefix (eq (oref transient--prefix command) prefix)
              (get-buffer " *transient*")
              (string-match-p regexp (pichat-test-presets-live--menu))))
       30 what)
    (ert-test-failed
     (ert-fail (format "%s; prefix %S, value %S, menu:\n%s" (cadr err)
                       (and transient--prefix (oref transient--prefix command))
                       (and transient--prefix (ignore-errors (transient-get-value)))
                       (if (get-buffer " *transient*")
                           (pichat-test-presets-live--menu)
                         "<none>"))))))

(defun pichat-test-presets-live--wait-tools (regexp what)
  "Wait until the selected window shows a Tools list matching REGEXP.
WHAT describes the state waited for."
  (condition-case err
      (pichat-test-wait-until
       (lambda ()
         (with-current-buffer (window-buffer (selected-window))
           (and (derived-mode-p 'pichat-tool-picker-mode)
                (string-match-p regexp (buffer-string)))))
       30 what)
    (ert-test-failed
     (ert-fail (format "%s; selected buffer %s:\n%s" (cadr err)
                       (window-buffer (selected-window))
                       (with-current-buffer (window-buffer (selected-window))
                         (buffer-string)))))))

(defun pichat-test-presets-live--tools-key (id key)
  "Press KEY on the row ID of the Tools list in the selected window."
  (set-buffer (window-buffer (selected-window)))
  (pichat-test-tool-picker-goto id)
  (execute-kbd-macro (kbd key)))

(defun pichat-test-presets-live--file (file)
  "Return FILE's contents or nil."
  (when (file-exists-p file)
    (with-temp-buffer (insert-file-contents file) (buffer-string))))

(ert-deftest pichat-integration-presets-live-ui-save-preset-as ()
  (should-not noninteractive)
  (pichat-test-require-pi)
  (pichat-test-with-clean-state
    (pichat-test-with-temp-dir project-dir
      (pichat-test-with-temp-dir agent-dir
        (let* ((python (or (executable-find "python3") (ert-fail "MCP fixture needs python3")))
               (fixture (expand-file-name "fixtures/mcp-server.py"
                                          (file-name-directory
                                           (locate-library "pichat-test-support"))))
               (process-environment
                (append (list "PI_OFFLINE=1" "PI_SKIP_VERSION_CHECK=1" "PI_TELEMETRY=0"
                              (concat "PI_CODING_AGENT_DIR=" agent-dir))
                        process-environment))
               (custom-file (expand-file-name "custom.el" agent-dir))
               (user-init-file (expand-file-name "init.el" agent-dir))
               (user-emacs-directory agent-dir)
               (transient-history nil)
               (transient-history-file (expand-file-name "transient-history.el" agent-dir))
               (pichat-presets (copy-tree pichat-presets))
               (pichat-saved-presets nil)
               (pichat-default-preset 'manual)
               (pichat-default-model nil)
               (pichat-rpc-command nil)
               (pichat-bridge-extension-file nil)
               (pichat-pi-executable pichat-test-pi-executable)
               (pichat-pi-default-args
                '("--mode" "rpc" "--offline" "--no-approve" "--no-context-files"
                  "--no-skills" "--no-prompt-templates" "--no-themes" "--no-extensions"))
               (pichat-pi-extra-args (list "-e" pichat-test-fake-provider-extension))
               (default-directory project-dir)
               (use-dialog-box nil)
               (pichat-test-presets-live--answers nil)
               (prefix (lambda () (and transient--prefix (oref transient--prefix command)))))
          (with-temp-file custom-file
            (insert ";;; private fixture custom file\n(custom-set-variables)\n"))
          (with-temp-file (expand-file-name "mcp.json" agent-dir)
            (insert (json-serialize
                     (list :mcpServers
                           (list :probe (list :command python :args (vector fixture)
                                              :exposure "direct")))
                     :null-object nil :false-object :json-false)))
          (add-hook 'minibuffer-setup-hook #'pichat-test-presets-live--answer)
          (unwind-protect
              (progn
                (execute-kbd-macro (kbd "M-x pichat-launch RET"))
                (pichat-test-presets-live--wait-menu
                 'pichat-launch "c Save preset as…" "launcher with Save preset as")
                ;; p: select manual explicitly.
                (pichat-test-presets-live--expect "Preset" "manual")
                (execute-kbd-macro (kbd "p"))
                (pichat-test-presets-live--wait-menu 'pichat-launch "manual" "manual preset")
                ;; x Tools: mark the fixture's direct MCP tool, then apply.
                (execute-kbd-macro (kbd "x"))
                (pichat-test-presets-live--wait-tools "probe +connected, 0/" "MCP discovery in Tools")
                (pichat-test-presets-live--tools-key '(mcp "probe" . "search") "m")
                (pichat-test-presets-live--wait-tools "probe +connected, 1/" "one MCP tool")
                (execute-kbd-macro (kbd "RET"))
                (pichat-test-presets-live--wait-menu 'pichat-launch "Save preset as" "Tools applied")
                (should (equal '(("probe" . "search"))
                               (plist-get (plist-get (pichat--launch-menu-context) :tool-selection) :mcp)))
                ;; Tools Cancel keeps the applied selection and writes nothing.
                (let ((before (pichat-test-presets-live--file custom-file)))
                  (execute-kbd-macro (kbd "x"))
                  (pichat-test-presets-live--wait-tools "probe +connected, 1/" "Tools reopened")
                  (execute-kbd-macro (kbd "U"))
                  (pichat-test-presets-live--wait-tools "probe +connected, 0/" "Tools cleared")
                  (execute-kbd-macro (kbd "q"))
                  (pichat-test-presets-live--wait-menu 'pichat-launch "Save preset as" "Tools cancelled")
                  (should (equal '(("probe" . "search"))
                                 (plist-get (plist-get (pichat--launch-menu-context) :tool-selection) :mcp)))
                  (should (equal before (pichat-test-presets-live--file custom-file))))
                ;; m: list real (offline) models and stage a concrete one.
                (pichat-test-presets-live--expect
                 "Model for this launch" "pichat-fake/pichat-fake")
                (execute-kbd-macro (kbd "m"))
                (pichat-test-presets-live--wait-menu
                 'pichat-launch "Model pichat-fake/pichat-fake" "staged model")
                ;; c: save under a new name.
                (pichat-test-presets-live--expect "Preset name" "web-search")
                (execute-kbd-macro (kbd "c"))
                (pichat-test-presets-live--wait-menu 'pichat-launch "Launch independent (web-search)"
                                                     "web-search selected")
                (should-not (plist-get (pichat--launch-menu-context) :tool-selection))
                (should (string-match-p "Model pichat-fake/pichat-fake"
                                        (pichat-test-presets-live--menu)))
                (should (equal '(("probe" . "search"))
                               (plist-get (pichat-get-preset 'web-search) :mcp)))
                (let ((saved (pichat-test-presets-live--file custom-file)))
                  (should (string-match-p ";;; private fixture custom file" saved))
                  (should (string-match-p "(web-search " saved))
                  ;; Replacement is refused, then confirmed, through real prompts.
                  (pichat-test-presets-live--expect "Preset name" "web-search"
                                                    "Replace preset web-search" "no")
                  (execute-kbd-macro (kbd "c"))
                  (pichat-test-presets-live--wait-menu 'pichat-launch "web-search" "refusal returns")
                  (should (equal saved (pichat-test-presets-live--file custom-file))))
                ;; A second name with Pi's default model policy: clear the
                ;; preset so no model is staged or inherited.
                (execute-kbd-macro (kbd "p"))
                (pichat-test-presets-live--wait-menu 'pichat-launch "Model Pi default" "web-search cleared")
                ;; m stages a listed model; m again resets to the default.
                (pichat-test-presets-live--expect
                 "Model for this launch" "pichat-fake/pichat-fake")
                (execute-kbd-macro (kbd "m"))
                (pichat-test-presets-live--wait-menu
                 'pichat-launch "Model pichat-fake/pichat-fake" "override staged")
                (execute-kbd-macro (kbd "m"))
                (pichat-test-presets-live--wait-menu 'pichat-launch "Model Pi default" "override reset")
                (should-not (plist-get (pichat--launch-menu-context) :model))
                (pichat-test-presets-live--expect "Preset name" "review-fast")
                (execute-kbd-macro (kbd "c"))
                (pichat-test-presets-live--wait-menu 'pichat-launch "review-fast" "review-fast selected")
                (should (eq 'default (plist-get (pichat-get-preset 'review-fast) :model)))
                ;; Both appear in p; selecting web-search restores its model.
                ;; A set Transient option clears on its first key press.
                (execute-kbd-macro (kbd "p"))
                (pichat-test-presets-live--wait-menu 'pichat-launch "default: manual" "preset cleared")
                (pichat-test-presets-live--expect "Preset" "web-search")
                (execute-kbd-macro (kbd "p"))
                (pichat-test-presets-live--wait-menu
                 'pichat-launch "Model pichat-fake/pichat-fake" "preset model restored")
                (should-not pichat-test-presets-live--answers)
                (should (equal '(web-search review-fast) (mapcar #'car pichat-saved-presets)))
                (should-not (pichat-session-list))
                (execute-kbd-macro (kbd "C-g"))
                (should-not (funcall prefix))
                ;; A fresh Emacs reloads both from the private custom file.
                (with-temp-buffer
                  (should (eql 0 (call-process
                                  (expand-file-name invocation-name invocation-directory)
                                  nil t nil "-Q" "--batch" "-L"
                                  (file-name-directory (locate-library "pichat-presets"))
                                  "--eval"
                                  (format "(progn (load %S nil t) (require 'pichat-presets) (prin1 (pichat-presets-names)))"
                                          custom-file))))
                  (should (string-match-p " web-search review-fast)\\'" (buffer-string))))
                (message "PICHAT-PRESETS-LIVE-OK evil=%s" (bound-and-true-p evil-mode)))
            (remove-hook 'minibuffer-setup-hook #'pichat-test-presets-live--answer)
            (when transient--prefix (transient-quit-all))))))))

(ert-deftest pichat-integration-presets-live-ui-saves-added-extensions-and-grouped-tools ()
  (should-not noninteractive)
  (pichat-test-require-pi)
  (pichat-test-with-clean-state
    (pichat-test-with-temp-dir project-dir
      (pichat-test-with-temp-dir agent-dir
        (let* ((fixture (expand-file-name "fixtures/tool-control-extension.ts"
                                          (file-name-directory
                                           (locate-library "pichat-test-support"))))
               (process-environment
                (append (list "PI_OFFLINE=1" "PI_SKIP_VERSION_CHECK=1" "PI_TELEMETRY=0"
                              (concat "PI_CODING_AGENT_DIR=" agent-dir))
                        process-environment))
               (custom-file (expand-file-name "custom.el" agent-dir))
               (user-init-file (expand-file-name "init.el" agent-dir))
               (user-emacs-directory agent-dir)
               (transient-history nil)
               (transient-history-file (expand-file-name "transient-history.el" agent-dir))
               (pichat-presets (copy-tree pichat-presets))
               (pichat-saved-presets nil)
               (pichat-recent-extensions nil)
               (pichat-default-preset 'manual)
               (pichat-default-model nil)
               (pichat-rpc-command nil)
               (pichat-bridge-extension-file nil)
               (pichat-pi-executable pichat-test-pi-executable)
               (pichat-pi-default-args
                '("--mode" "rpc" "--offline" "--no-approve" "--no-context-files"
                  "--no-skills" "--no-prompt-templates" "--no-themes" "--no-extensions"))
               (pichat-pi-extra-args (list "-e" pichat-test-fake-provider-extension))
               (default-directory project-dir)
               (use-dialog-box nil)
               (pichat-test-presets-live--answers nil)
               (manual '("read" "grep" "find" "ls" "edit" "write")))
          (with-temp-file custom-file
            (insert ";;; private fixture custom file\n(custom-set-variables)\n"))
          (add-hook 'minibuffer-setup-hook #'pichat-test-presets-live--answer)
          (unwind-protect
              (progn
                (execute-kbd-macro (kbd "M-x pichat-launch RET"))
                (pichat-test-presets-live--wait-menu
                 'pichat-launch "l Extensions →" "launcher with Extensions")
                (pichat-test-presets-live--expect "Preset" "manual")
                (execute-kbd-macro (kbd "p"))
                (pichat-test-presets-live--wait-menu 'pichat-launch "manual" "manual preset")
                ;; l: add the fixture by absolute path; Done applies it checked.
                (execute-kbd-macro (kbd "l"))
                (should (derived-mode-p 'pichat-launch-extensions-mode))
                (should (string-match-p "Not discovered" header-line-format))
                (pichat-test-presets-live--expect "Add extension" fixture)
                (execute-kbd-macro (kbd "+"))
                (should (string-match-p "^\\* Added .*tool-control-extension\\.ts" (buffer-string)))
                (execute-kbd-macro (kbd "t"))
                (should (string-match-p "^  Added .*tool-control-extension\\.ts" (buffer-string)))
                (execute-kbd-macro (kbd "m"))
                (should (string-match-p "^\\* Added .*tool-control-extension\\.ts" (buffer-string)))
                (execute-kbd-macro (kbd "RET"))
                (pichat-test-presets-live--wait-menu
                 'pichat-launch "Extensions (1 added)" "extension applied")
                (should (equal (list (cons fixture t)) (plist-get (pichat--launch-menu-context) :extensions)))
                (dolist (cancel '("q" "C-c C-k"))
                  (execute-kbd-macro (kbd "l"))
                  (goto-char (point-min))
                  (search-forward "tool-control-extension.ts")
                  (execute-kbd-macro (kbd "u"))
                  (should (string-match-p "^  Added .*tool-control-extension\\.ts" (buffer-string)))
                  (execute-kbd-macro (kbd cancel))
                  (pichat-test-presets-live--wait-menu
                   'pichat-launch "Extensions (1 added)" "extension edit discarded")
                  (should (equal (list (cons fixture t))
                                 (plist-get (pichat--launch-menu-context) :extensions))))
                ;; x Tools: the fixture's group, Include future tools on.
                (execute-kbd-macro (kbd "x"))
                (pichat-test-presets-live--wait-tools
                 "tool-control-extension +0/" "fixture group in Tools")
                (pichat-test-presets-live--tools-key (cons 'future fixture) "t")
                (pichat-test-presets-live--wait-tools
                 "tool-control-extension +all · " "future tools on")
                (execute-kbd-macro (kbd "RET"))
                (pichat-test-presets-live--wait-menu 'pichat-launch "Save preset as" "Tools applied")
                (let ((selection (plist-get (pichat--launch-menu-context) :tool-selection)))
                  (should (equal (list fixture) (plist-get selection :all)))
                  (should (member "probe_child" (plist-get selection :extensions))))
                ;; c: the saved preset loads the fixture and includes its future tools.
                (pichat-test-presets-live--expect "Preset name" "fixture-all")
                (execute-kbd-macro (kbd "c"))
                (pichat-test-presets-live--wait-menu
                 'pichat-launch "Launch independent (fixture-all)" "fixture-all selected")
                (let ((definition (pichat-get-preset 'fixture-all)))
                  (should (equal (append manual (list (cons fixture :all)))
                                 (plist-get definition :tools)))
                  (should (equal (list fixture) (plist-get definition :extensions))))
                ;; The added entry stays listed, unchecked: the preset loads it.
                (should (equal (list (cons fixture nil)) (plist-get (pichat--launch-menu-context) :extensions)))
                (should (string-match-p "l Extensions →" (pichat-test-presets-live--menu)))
                (should-not pichat-test-presets-live--answers)
                (should-not (pichat-session-list))
                (execute-kbd-macro (kbd "C-g"))
                ;; A fresh Emacs reloads and resolves the saved forms.
                (with-temp-buffer
                  (should (eql 0 (call-process
                                  (expand-file-name invocation-name invocation-directory)
                                  nil (list t nil) nil "-Q" "--batch" "-L"
                                  (file-name-directory (locate-library "pichat-presets"))
                                  "--eval"
                                  (format "(progn (load %S nil t) (require 'pichat-presets) (let ((spec (pichat-presets-resolve 'fixture-all))) (prin1 (list (plist-get spec :tool-groups) (plist-get spec :load-extensions) pichat-recent-extensions))))"
                                          custom-file))))
                  (should (equal (list (list (cons fixture :all)) (list fixture) (list fixture))
                                 (car (read-from-string (buffer-string))))))
                (message "PICHAT-PRESETS-LIVE-EXTENSIONS-OK evil=%s" (bound-and-true-p evil-mode)))
            (remove-hook 'minibuffer-setup-hook #'pichat-test-presets-live--answer)
            (when transient--prefix (transient-quit-all))))))))

(ert-deftest pichat-integration-presets-live-ui-old-style-saved-preset-is-listed-and-refused ()
  (should-not noninteractive)
  (pichat-test-with-clean-state
    (pichat-test-with-temp-dir agent-dir
      (let* ((transient-history nil)
             (transient-history-file (expand-file-name "transient-history.el" agent-dir))
             (pichat-presets (copy-tree pichat-presets))
             ;; Saved before :extensions meant extensions to load.
             (pichat-saved-presets '((legacy :description "Old form"
                                             :tools ("read") :extensions ("project_search"))))
             (pichat-default-preset 'manual)
             (pichat-rpc-command nil)
             (default-directory agent-dir)
             (use-dialog-box nil)
             (pichat-test-presets-live--answers nil)
             (messages (lambda ()
                         (with-current-buffer (messages-buffer) (buffer-string))))
             (refusal "\"project_search\" looks like an extension tool name"))
        (add-hook 'minibuffer-setup-hook #'pichat-test-presets-live--answer)
        (unwind-protect
            (progn
              (execute-kbd-macro (kbd "M-x pichat-launch RET"))
              (pichat-test-presets-live--wait-menu 'pichat-launch "Save preset as" "launcher")
              ;; p still lists and selects it, so it can be found and replaced.
              (pichat-test-presets-live--expect "Preset" "legacy")
              (execute-kbd-macro (kbd "p"))
              (pichat-test-presets-live--wait-menu 'pichat-launch "(legacy)" "legacy selected")
              ;; Tools and launching refuse it with the upgrade hint.
              (dolist (key '("x" "RET"))
                (let* ((start (length (funcall messages)))
                       (shown (condition-case err
                                  (progn (execute-kbd-macro (kbd key)) nil)
                                (error (error-message-string err)))))
                  ;; The refusal reaches the user as the command's error
                  ;; (here, out of the keyboard macro) or as a message.
                  (pichat-test-wait-until
                   (lambda () (string-match-p refusal (concat shown (substring (funcall messages) start))))
                   10 (format "%s refused" key))
                  (unless (and transient--prefix (eq (oref transient--prefix command) 'pichat-launch))
                    (execute-kbd-macro (kbd "M-x pichat-launch RET"))
                    (pichat-test-presets-live--wait-menu 'pichat-launch "Save preset as" "launcher again")
                    (pichat-test-presets-live--expect "Preset" "legacy")
                    (execute-kbd-macro (kbd "p"))
                    (pichat-test-presets-live--wait-menu 'pichat-launch "(legacy)" "legacy again"))))
              (should-not (pichat-session-list))
              (should-not pichat-test-presets-live--answers)
              (message "PICHAT-PRESETS-LIVE-LEGACY-OK evil=%s" (bound-and-true-p evil-mode)))
          (remove-hook 'minibuffer-setup-hook #'pichat-test-presets-live--answer)
          (when transient--prefix (transient-quit-all)))))))

(ert-deftest pichat-integration-presets-live-ui-launches-exact-indirect-mcp-selection ()
  (should-not noninteractive)
  (pichat-test-require-pi)
  (pichat-test-with-clean-state
    (pichat-test-with-temp-dir project-dir
      (pichat-test-with-temp-dir agent-dir
        (let* ((fixture (expand-file-name "fixtures/mcp-server.py"
                                          (file-name-directory
                                           (locate-library "pichat-test-support"))))
               (python (or (executable-find "python3") (ert-fail "MCP fixture needs python3")))
               (script-file (expand-file-name "provider-script.json" agent-dir))
               (status-file (expand-file-name "provider-status.json" agent-dir))
               (process-environment
                (append (list "PI_OFFLINE=1" "PI_SKIP_VERSION_CHECK=1" "PI_TELEMETRY=0"
                              (concat "PI_CODING_AGENT_DIR=" agent-dir)
                              (concat "PI_CODING_AGENT_SESSION_DIR=" agent-dir)
                              (concat "PICHAT_FAKE_PROVIDER_SCRIPT=" script-file)
                              (concat "PICHAT_FAKE_PROVIDER_STATUS=" status-file))
                        process-environment))
               (transient-history nil)
               (pichat-presets (copy-tree pichat-presets))
               (pichat-saved-presets nil)
               (pichat-rpc-command nil)
               (pichat-bridge-extension-file nil)
               (pichat-pi-executable pichat-test-pi-executable)
               (pichat-pi-default-args
                '("--mode" "rpc" "--offline" "--no-approve" "--no-context-files"
                  "--no-skills" "--no-prompt-templates" "--no-themes" "--no-extensions"))
               (pichat-pi-extra-args (list "-e" pichat-test-fake-provider-extension))
               (default-directory project-dir)
               (pichat-test-presets-live--answers nil))
          (pichat-make-preset 'indirect-fixture :tools nil
            :extensions '("builtin:mcp" "builtin:codemode") :model "pichat-fake/pichat-fake")
          (with-temp-file (expand-file-name "mcp.json" agent-dir)
            (insert (json-serialize
                     `(:autoEnableCodemode :json-false
                       :mcpServers (:probe (:command ,python :args [,fixture "coded" "other"]
                                            :exposure "codemode")))
                     :false-object :json-false)))
          (with-temp-file script-file
            (insert (json-serialize
                     '(:turns
                       [(:expectDeclaredTools ["codemode"]
                         :toolCall (:name "codemode" :arguments
                                    (:code "const names = ALL_TOOLS.filter(x => x.name.startsWith('mcp__')).map(x => x.name); if (names.join(',') !== 'mcp__probe__coded') throw Error(names.join(',')); text((await tools.mcp__probe__coded({})).content[0].text);")))
                        (:expectDeclaredTools ["codemode"] :text "done")]))))
          (add-hook 'minibuffer-setup-hook #'pichat-test-presets-live--answer)
          (unwind-protect
              (progn
                (execute-kbd-macro (kbd "M-x pichat-launch RET"))
                (pichat-test-presets-live--expect "Preset" "indirect-fixture")
                (execute-kbd-macro (kbd "p"))
                (pichat-test-presets-live--wait-menu 'pichat-launch "indirect-fixture" "fixture preset")
                (execute-kbd-macro (kbd "x"))
                (pichat-test-presets-live--wait-tools "coded +codemode$" "exposure on fixture row")
                ;; Mark as soon as MCP is ready, even if extension discovery
                ;; is still pending. Its eventual result must update Tools.
                (pichat-test-presets-live--tools-key '(mcp "probe" . "coded") "m")
                (pichat-test-presets-live--wait-tools
                 "codemode (required by MCP selection at launch)" "derived route")
                (execute-kbd-macro (kbd "RET"))
                (pichat-test-presets-live--wait-menu 'pichat-launch "indirect-fixture" "applied Tools")
                (let ((selection (plist-get (pichat--launch-menu-context) :tool-selection)))
                  (should (equal '(("probe" . "coded")) (plist-get selection :mcp)))
                  (should-not (plist-get selection :extensions)))
                (execute-kbd-macro (kbd "e"))
                (execute-kbd-macro (kbd "RET"))
                (let* ((session (pichat-test-wait-until
                                 (lambda () (car (pichat-session-list))) 30 "launched runtime"))
                       (argv (pichat-session-rpc-command session)))
                  (should (member "--no-session" argv))
                  (should (equal "mcp__probe__coded,codemode" (cadr (member "--tools" argv))))
                  (should-not (member "--no-mcp" argv))
                  (pichat-test-wait-until
                   (lambda ()
                     (and (pichat-session-rpc-ready-p session)
                          (plist-get (pichat-session-rpc-startup-control session) :verified)))
                   30 "access tool startup verification")
                  (pichat-test-prompt-and-wait session "Check the selected MCP tool")
                  (pichat-test-assert-provider-script-consumed status-file)
                  (should-not (plist-get (pichat-test-provider-status status-file) :error))
                  (let* ((response (pichat-test-rpc-call session "get_messages"))
                         (messages (plist-get (plist-get response :data) :messages))
                         (result (cl-find "toolResult" messages :test #'equal
                                          :key (lambda (msg) (plist-get msg :role)))))
                    (should result)
                    (should-not (eq t (plist-get result :isError)))
                    (should (cl-some (lambda (content)
                                       (string-search "CALLED coded" (or (plist-get content :text) "")))
                                     (plist-get result :content))))))
            (remove-hook 'minibuffer-setup-hook #'pichat-test-presets-live--answer)
            (when transient--prefix (transient-quit-all))
            (dolist (session (pichat-session-list))
              (pichat-rpc-stop session)
              (when-let* ((proc (pichat-session-process session)))
                (when (process-live-p proc) (delete-process proc))))))))))

(provide 'pichat-test-presets-live-ui)
;;; pichat-test-presets-live-ui.el ends here
