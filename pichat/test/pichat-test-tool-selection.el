;;; pichat-test-tool-selection.el --- Preset-aware tool policy -*- lexical-binding: t; -*-

(require 'pichat-test-support)
(require 'pichat-tool-picker)

(ert-deftest pichat-tool-selection-preset-baseline-disables-mcp ()
  (let ((selection (pichat-tool-selection-resolve
                    (pichat-presets-resolve 'manual))))
    (should (equal '("read" "grep" "find" "ls" "edit" "write")
                   (plist-get selection :builtins)))
    (should (equal '("--tools" "read,grep,find,ls,edit,write" "--no-mcp")
                   (pichat-tool-selection-args selection)))
    (should-not (pichat-tool-selection-resolve (pichat-presets-resolve 'standard)))))

(ert-deftest pichat-tool-selection-restricts-builtins-to-preset ()
  (let ((manual (pichat-presets-resolve 'manual))
        (review (pichat-presets-resolve 'review)))
    (should-error (pichat-tool-selection-resolve manual
                                                 '(:builtins ("bash") :mcp nil))
                  :type 'user-error)
    (should-error (pichat-tool-selection-resolve review
                                                 '(:builtins ("edit") :mcp nil))
                  :type 'user-error)
    (should (equal '("--no-tools" "--no-mcp")
                   (pichat-tool-selection-args
                    (pichat-tool-selection-resolve review
                                                   '(:builtins nil :mcp nil)))))))

(ert-deftest pichat-tool-selection-direct-mcp-is-exact ()
  (let ((selection (pichat-tool-selection-resolve
                    (pichat-presets-resolve 'review)
                    '(:builtins ("read") :mcp (("ketch" . "search"))))))
    (should (equal '("--tools" "read,mcp__ketch__search")
                   (pichat-tool-selection-args selection)))
    (should-error (pichat-tool-selection-resolve
                   (pichat-presets-resolve 'review)
                   '(:builtins ("read") :mcp (("x" . "a-b") ("x" . "a_b"))))
                  :type 'user-error)))

(ert-deftest pichat-tool-selection-discovery-handles-partial-failure-and-collisions ()
  (pcase-let* ((`(,servers . ,errors)
                (pichat-mcp-discovery--normalize
                 (concat "{\"servers\":["
                         "{\"name\":\"probe\",\"enabled\":true,\"state\":\"connected\","
                         "\"exposure\":\"direct\",\"tools\":[\"search\",\"alpha-beta\",\"alpha_beta\",\"other\"],"
                         "\"toolExposure\":{\"other\":\"hidden\"}},"
                         "{\"name\":\"bad\",\"state\":\"failed\",\"tools\":[],\"error\":\"offline\"}],"
                         "\"errors\":[\"partial\"]}")))
               (tools (plist-get (car servers) :tools)))
    (should (equal '("partial") errors))
    (should (plist-get (car tools) :eligible))
    (dolist (tool (cdr tools)) (should-not (plist-get tool :eligible)))
    (should-error
     (pichat-tool-selection-check-catalogue
      (pichat-tool-selection-resolve
       (pichat-presets-resolve 'manual)
       '(:builtins nil :mcp (("probe" . "alpha-beta"))))
      servers)
     :type 'user-error)
    (should (pichat-tool-selection-check-catalogue
             (pichat-tool-selection-resolve
              (pichat-presets-resolve 'manual)
              '(:builtins nil :mcp (("probe" . "search"))))
             servers))))

(defun pichat-test-mcp-eligibility-catalogue ()
  "Return an MCP catalogue with inherited and overridden exposures."
  (car (pichat-mcp-discovery--normalize
        (concat "{\"servers\":["
                "{\"name\":\"probe\",\"enabled\":true,\"state\":\"connected\","
                "\"exposure\":\"codemode\",\"tools\":[\"coded\",\"later\",\"direct\",\"hidden\",\"unknown\"],"
                "\"toolExposure\":{\"later\":\"deferred\",\"direct\":\"direct\",\"hidden\":\"hidden\",\"unknown\":\"unknown\"}},"
                "{\"name\":\"disabled\",\"enabled\":false,\"state\":\"connected\",\"exposure\":\"deferred\",\"tools\":[\"x\"]},"
                "{\"name\":\"offline\",\"enabled\":true,\"state\":\"failed\",\"exposure\":\"codemode\",\"tools\":[\"x\"]},"
                "{\"name\":\"a-b\",\"enabled\":true,\"state\":\"connected\",\"exposure\":\"codemode\",\"tools\":[\"x\"]},"
                "{\"name\":\"a_b\",\"enabled\":true,\"state\":\"connected\",\"exposure\":\"deferred\",\"tools\":[\"x\"]}]}"))))

(ert-deftest pichat-tool-selection-mcp-eligibility-fails-closed ()
  (let* ((servers (pichat-test-mcp-eligibility-catalogue))
         (eligible (cl-loop for server in servers
                            append (cl-loop for tool in (plist-get server :tools)
                                            when (plist-get tool :eligible)
                                            collect (plist-get tool :exposure)))))
    (should (equal eligible '("codemode" "deferred" "direct")))
    (dolist (pair '(("probe" . "hidden") ("probe" . "unknown") ("probe" . "absent")
                    ("disabled" . "x") ("offline" . "x") ("a-b" . "x") ("a_b" . "x")))
      (should-error (pichat-tool-selection-mcp-access
                     (list :mcp (list pair)) servers
                     '((:name "codemode" :eligible t :reaches-tools t)))
                    :type 'user-error))))

(ert-deftest pichat-tool-selection-mcp-access-derives-one-route-without-persisting ()
  (let* ((servers (pichat-test-mcp-eligibility-catalogue))
         (tools '((:name "tool_search" :eligible t :reaches-tools t)
                  (:name "codemode" :eligible t :reaches-tools t)))
         (snapshot '(:mcp (("probe" . "coded") ("probe" . "later") ("probe" . "direct")))))
    (should-not (pichat-tool-selection-mcp-access nil nil nil))
    (should-not (pichat-tool-selection-mcp-access '(:mcp (("probe" . "direct"))) servers nil))
    (should (equal "codemode" (pichat-tool-selection-mcp-access snapshot servers tools)))
    (should-not (pichat-tool-selection-mcp-access
                 (append snapshot '(:extensions ("tool_search"))) servers tools))
    ;; A same-name replacement that cannot reach tools does not count, even
    ;; when explicitly selected. Recheck against the destination catalogue.
    (let ((replacement '(:name "codemode" :eligible t)))
      (should (equal "tool_search"
                     (pichat-tool-selection-mcp-access
                      (append snapshot '(:extensions ("codemode"))) servers
                      (list (car tools) replacement))))
      (should-error (pichat-tool-selection-mcp-access snapshot servers (list replacement))
                    :type 'user-error))
    (should-error (pichat-tool-selection-mcp-access
                   snapshot servers '((:name "codemode" :reaches-tools t :eligible nil)))
                  :type 'user-error)
    (should (equal "tool_search"
                   (pichat-tool-selection-mcp-access
                    (append snapshot '(:emacs ("codemode"))) servers tools)))
    (should-error (pichat-tool-selection-check-catalogue snapshot servers) :type 'user-error)
    (should (equal snapshot '(:mcp (("probe" . "coded") ("probe" . "later") ("probe" . "direct")))))))

(ert-deftest pichat-tool-selection-launch-customization-forces-independent-runtime ()
  (let ((profile (pichat--launch-profile-from-arguments
                  '("--preset=default")
                  '(:directory "/tmp/" :tool-selection
                    (:builtins ("read") :mcp (("ketch" . "search")))))))
    (should (eq 'new (plist-get profile :reuse)))
    (should (equal '(("ketch" . "search"))
                   (plist-get (plist-get profile :tools) :mcp)))))

(ert-deftest pichat-tool-selection-picker-reset-and-empty-are-distinct ()
  (pichat-test-with-tool-picker
      (list :baseline '("read" "edit")
            :draft '(:builtins ("read") :mcp nil))
    (pichat-test-tool-picker-mark '(builtin . "read") 'toggle)
    (should-not (plist-get (pichat-tool-picker--selection) :builtins))
    (pichat-tool-picker-reset)
    (should (equal '("read" "edit")
                   (plist-get (pichat-tool-picker--selection) :builtins)))))

(ert-deftest pichat-tool-selection-changing-preset-discards-confirmed-customization ()
  (let* ((scope (list :tool-selection '(:builtins ("read") :mcp nil)
                      :tool-target '("/tmp/" current inferred)))
         (transient--prefix (transient--init-prefix
                             'pichat-launch (list :draft (pichat--launcher-draft-create :context scope)))))
    (cl-letf (((symbol-function 'completing-read)
               (lambda (&rest _args) "review"))
              ((symbol-function 'yes-or-no-p)
               (lambda (&rest _args) t)))
      (should (equal "review"
                     (pichat--launch-read-preset "Preset: " "manual" nil))))
    (should-not (plist-get scope :tool-selection))
    (should-not (plist-get scope :tool-target))))

(ert-deftest pichat-tool-picker-lists-builtins-and-mcp-servers-by-group ()
  (pichat-test-with-tool-picker
      (list :preset (pichat-presets-resolve 'manual)
            :baseline '("read" "edit")
            :draft '(:builtins ("read") :mcp nil)
            :loaded t
            :servers (list (list :name "probe" :state "connected"
                                 :tools (list (list :name "search"
                                                    :exposure "direct"
                                                    :eligible t)))))
    (should (equal '((heading builtin) (builtin . "read") (builtin . "edit")
                     (heading extension) (heading mcp) (heading mcp "probe")
                     (mcp "probe" . "search") (heading emacs))
                   (mapcar #'car tabulated-list-entries)))
    (should (string-match-p "^  Built-in tools +1/2$" (pichat-test-tool-picker-line '(heading builtin))))
    (should (string-match-p "^\\*   read$" (pichat-test-tool-picker-line '(builtin . "read"))))
    (should (string-match-p "^    probe +connected, 0/1$"
                            (pichat-test-tool-picker-line '(heading mcp "probe"))))
    ;; The list needs no more than 80 columns apart from descriptions.
    (should (<= (string-width (pichat-test-tool-picker-line '(heading mcp "probe"))) 80))))

(ert-deftest pichat-tool-picker-renders-mcp-exposures-and-derived-route ()
  (pichat-test-with-tool-picker
      (list :draft '(:mcp (("probe" . "later")))
            :loaded t
            :servers (pichat-test-mcp-eligibility-catalogue)
            :discovery (pichat-tool-discovery-draft-create
                        :status 'ready
                        :tools '((:name "tool_search" :description "Search tools"
                                  :eligible t :reaches-tools t))))
    (should (string-search "tool_search (required by MCP selection at launch)"
                           (pichat-test-tool-picker-line '(heading mcp))))
    (dolist (row '((("probe" . "coded") . "^      coded +codemode$")
                   (("probe" . "later") . "^\\*     later +deferred$")
                   (("probe" . "direct") . "^      direct +direct$")
                   (("probe" . "hidden") . "^      hidden +hidden, unavailable$")))
      (should (string-match-p (cdr row) (pichat-test-tool-picker-line (cons 'mcp (car row))))))
    ;; An unreachable selection is explained in the section, in text.
    (setf (plist-get pichat-tool-picker--state :discovery)
          (pichat-tool-discovery-draft-create :status 'ready))
    (revert-buffer)
    (should (string-match-p "MCP servers +[0-9]+ servers; ."
                            (pichat-test-tool-picker-line '(heading mcp))))))

(ert-deftest pichat-tool-picker-mcp-bulk-actions-keep-exact-choices ()
  (let* ((pairs '(("probe" . "coded") ("probe" . "later") ("probe" . "direct")))
         (peer '("peer" . "later"))
         (hidden '("probe" . "hidden"))
         (baseline (list :mcp (list hidden peer)))
         (mcp (lambda () (plist-get (pichat-tool-picker--selection) :mcp))))
    (pichat-test-with-tool-picker
        (list :preset baseline :draft (copy-tree baseline) :loaded t
              :servers (append (pichat-test-mcp-eligibility-catalogue)
                               '((:name "peer" :tools ((:name "later" :exposure "direct" :eligible t)))))
              :discovery (pichat-tool-discovery-draft-create :status 'ready))
      ;; A server heading adds its eligible tools and keeps other choices.
      (pichat-test-tool-picker-mark '(heading mcp "probe"))
      (should (equal (append (list hidden peer) pairs) (funcall mcp)))
      (pichat-test-tool-picker-mark '(heading mcp "probe") 'unmark)
      (should (equal (list peer) (funcall mcp)))
      (pichat-tool-picker-mark-all)
      (should (equal (append pairs (list peer)) (funcall mcp)))
      (should-not (plist-get (pichat-tool-picker--selection) :extensions))
      (pichat-tool-picker-unmark-all)
      (should-not (funcall mcp))
      (pichat-tool-picker-reset)
      (should (equal (plist-get baseline :mcp) (funcall mcp)))
      ;; A checked row that became unavailable can be removed but not re-added.
      (pichat-test-tool-picker-mark (cons 'mcp hidden) 'toggle)
      (should (equal (list peer) (funcall mcp)))
      (should-error (pichat-test-tool-picker-mark (cons 'mcp hidden) 'toggle) :type 'user-error)
      ;; Before MCP discovery completes, a server heading cannot add tools.
      (setf (plist-get pichat-tool-picker--state :loaded) nil)
      (should-error (pichat-test-tool-picker-mark '(heading mcp "probe")) :type 'user-error))))

(ert-deftest pichat-tool-picker-apply-does-not-save-derived-mcp-access ()
  (let* ((selection '(:builtins nil :mcp (("probe" . "later"))))
         (draft (pichat-tool-discovery-draft-create :status 'ready))
         applied
         (pichat-tool-picker--state
          (list :preset (pichat-presets-resolve 'review) :draft (copy-tree selection)
                :loaded t :servers (pichat-test-mcp-eligibility-catalogue)
                :discovery draft :callback (lambda (value) (setq applied value)))))
    (should-error (pichat-tool-picker-apply) :type 'user-error)
    (should-not applied)
    (setf (pichat-tool-discovery-draft-tools draft)
          '((:name "codemode" :eligible t :reaches-tools t)))
    (pichat-tool-picker-apply)
    (should (equal (plist-get selection :mcp) (plist-get applied :mcp)))
    (should-not (plist-get applied :extensions))))

(ert-deftest pichat-tool-picker-discovery-updates-the-list-in-place ()
  (let (callback)
    (cl-letf (((symbol-function 'pichat-mcp-discovery-start)
               (lambda (_transport _cwd _executable done)
                 (setq callback done)
                 (lambda () nil))))
      (pichat-test-with-tool-picker
          (list :preset (pichat-presets-resolve 'manual)
                :baseline '("read" "edit")
                :draft '(:builtins ("read" "edit") :mcp nil)
                :transport (pichat-transport-resolve default-directory 'local)
                :runtime-cwd default-directory :executable "pi")
        (pichat-test-tool-picker-goto '(builtin . "edit"))
        (pichat-tool-picker--discover)
        (should (string-match-p "Discovering MCP servers"
                                (pichat-test-tool-picker-line '(heading mcp))))
        (let ((picker (current-buffer)))
          (with-temp-buffer
            (funcall callback
                     (list (list :name "probe" :state "connected"
                                 :tools (list (list :name "search" :exposure "direct"
                                                    :eligible t))))
                     nil))
          (should (eq picker (current-buffer))))
        (should (string-match-p "probe +connected, 0/1"
                                (pichat-test-tool-picker-line '(heading mcp "probe"))))
        ;; Point stays on its row while rows are added above and below.
        (should (equal '(builtin . "edit") (tabulated-list-get-id)))
        (pichat-tool-picker--discover)
        (funcall callback
                 (list (list :name "probe" :state "connected"
                             :tools (list (list :name "search" :eligible t)
                                          (list :name "lookup" :eligible t))))
                 nil)
        (should (pichat-test-tool-picker-line '(mcp "probe" . "lookup")))
        ;; A list window that is not selected also keeps its row.
        (save-window-excursion
          (let* ((window (progn (switch-to-buffer (current-buffer) nil t)
                                (selected-window)))
                 (other (split-window window)))
            (pichat-test-tool-picker-goto '(builtin . "edit"))
            (set-window-point window (point))
            (pichat-tool-picker--discover)
            (select-window other)
            (with-temp-buffer
              (funcall callback
                       (list (list :name "probe" :state "connected"
                                   :tools (list (list :name "search" :eligible t))))
                       nil))
            (should (pichat-test-tool-picker-line '(mcp "probe" . "search")))
            (save-excursion
              (goto-char (window-point window))
              (should (equal '(builtin . "edit") (tabulated-list-get-id))))))))))

(ert-deftest pichat-tool-picker-open-uses-the-tools-display-category ()
  (cl-letf (((symbol-function 'pichat-mcp-discovery-start)
             (lambda (&rest _) (lambda () nil))))
    (save-window-excursion
      (let ((buffer (pichat-test-with-display-category 'pichat-tools
                      (pichat-tool-picker-open
                       (pichat-presets-resolve 'manual)
                       '(:builtins ("read") :mcp nil)
                       default-directory
                       (pichat-transport-resolve default-directory 'local)
                       "pi" #'ignore)
                      (window-buffer (selected-window)))))
        (unwind-protect
            (with-current-buffer buffer
              (should (derived-mode-p 'pichat-tool-picker-mode)))
          (when (buffer-live-p buffer)
            (with-current-buffer buffer (pichat-tool-picker--take-callback))
            (kill-buffer buffer)))))))

(provide 'pichat-test-tool-selection)
;;; pichat-test-tool-selection.el ends here
