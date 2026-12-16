;;; pichat-plan-control-test.el --- Plan review tests -*- lexical-binding: t; -*-

;; Load after pichat-plan-loop-test.el and pichat-plan-control.el.
(require 'pichat-test-job-tools)
(require 'pichat-test-jobs)
(require 'pichat-plan-control)
(require 'pichat-plan-review)

(defconst my/test-review-tools
  (mapcar (lambda (name) (cons name (gethash name pichat-tools-registry)))
          '("pichat_plan_review" "pichat_job_report_verdict" "pichat_plan_start"
            "pichat_plan_chain" "pichat_plan_continue" "pichat_plan_run_reply"
            "pichat_plan_start_review" "pichat_plan_restart")))

(defconst my/test-start-tool (gethash "pichat_plan_start" pichat-tools-registry))

(defmacro my/with-plan-chat (&rest body)
  "Run BODY with an inert chat, the plan-loop jobs and a fake plans helper.
Tool calls go through `pichat-tools-execute-json', as from a runtime, so
parameters arrive as parsed JSON (arrays as lists)."
  (declare (indent 0))
  `(pichat-test-with-chain-delivery
     (pichat-plan-loop-test--with-helper
       (let* ((repo (pichat-test-jj-repository (expand-file-name "repo" directory)))
              (w1 (pichat-test-jj-workspace repo (expand-file-name "ws/one" directory)))
              (w2 (pichat-test-jj-workspace repo (expand-file-name "ws/two" directory)))
              (default-directory repo)
              (pichat-presets (copy-tree pichat-presets t))
              (_preset (pichat-make-preset 'plan-reviewer :tools '("read")
                         :emacs-tools '("pichat_plan_review" "pichat_job_report_verdict")))
              (reviewer (pichat-test-job--import
                         store (pichat-test-job--define "global" agent-dir "plan-reviewer-chat"
                                                        :preset "plan-reviewer")))
              (worker (pichat-test-job--import
                       store (pichat-test-job--define
                              "global" agent-dir "plan-worker-chat" :input "Task"
                              :after_job '(:scope "global" :id "plan-reviewer-chat"))))
              (pichat-tools-calling-session session)
              (pichat-jobs-max-notified-runs 10)
              (pichat-jobs-max-concurrency 9)
              (my/plan--reservations (make-hash-table :test #'equal))
              (change (make-string 32 ?k))
              (plan-id "a")
              (plan-path w1))
         (ignore reviewer)
         (dolist (tool my/test-review-tools)
           (puthash (car tool) (cdr tool) pichat-tools-registry))
         (setf (pichat-session-owner-directory session) repo
               (pichat-session-owner-scope-key session) (concat "project|local|" repo))
         (cl-labels
             ((json (text) (json-parse-string text :object-type 'plist :array-type 'list
                                              :null-object :null :false-object :false))
              (call (name params)
                ;; As from a runtime: JSON in, JSON out, errors as text.
                (cl-letf (((symbol-function 'pichat-approval-approve-p) (lambda (&rest _) t)))
                  (let* ((reply (json (pichat-tools-execute-json
                                       (json-serialize (list :name name :params params)
                                                       :null-object :null :false-object :false)
                                       pichat-tools-calling-session 'all)))
                         (text (plist-get (car (plist-get reply :content)) :text)))
                    (if (eq t (plist-get reply :isError)) (user-error "%s" text) text))))
              (bound (&rest changes)
                (apply #'pichat-plan-loop-test--workspace
                       :plan_id plan-id :local (list :workspace_path plan-path)
                       :binding (list :binding_id "binding-1"
                                      :changes (vector (list :change_id change :scope "One")))
                       changes))
              (facts (state &optional next workspace)
                ;; Also from inside a tool call, which binds its own directory.
                (let ((default-directory repo))
                  (pichat-plan-loop-test--write "show.json"
                    (pichat-plan-loop-test--plan :id plan-id :next_action (or next my/plan-review-ready)
                                                 :tasks (vector (list :title "One" :state state :depth 2))))
                  (pichat-plan-loop-test--write "workspace-show.json" (or workspace (bound)))))
              (prepare (plan path)
                (setq plan-id plan plan-path path)
                (pichat-plan-loop-test--write "workspace-show.json" (bound))
                (pichat-plan-loop-test--write "show.json"
                  (pichat-plan-loop-test--plan :id plan :tasks [(:title "One" :state "TODO" :depth 2)])))
              (start (plan auto &optional job)
                (plist-get (json (pichat-tool/pichat_plan_start
                                  (list :job_id (or job worker)
                                        :input (format "plan: %s; scope: One" plan)
                                        :automatic auto)))
                           :run_id))
              (chat-start (&optional job) (start "a" t job))
              (chain (id) (json (call "pichat_plan_chain" (list :run_id id))))
              (to-review (id) (plist-get (json (call "pichat_plan_start_review"
                                                     (list :worker_run_id id :reason "Record agrees")))
                                         :run_id))
              (to-worker (id) (plist-get (json (call "pichat_plan_restart"
                                                     (list :reviewer_run_id id :reason "Findings are clear")))
                                         :run_id))
              (refused (thunk pattern)
                (let ((err (should-error (funcall thunk))))
                  (ert-info ((format "%S" err))
                    (should (string-match-p pattern (error-message-string err))))))
              (notified () (pichat-test-chain-answer (car sent)))
              (running (id)
                (pichat-job-advance store id (plist-get (pichat-job-claim store id 9) :attempt) "running"))
              (review (root)
                ;; The worker finishes its task; the chat starts the review.
                (pichat-test-chain-end executor root "completed")
                (notified)
                (facts "DONE")
                (let ((id (to-review root)))
                  (running id)
                  id))
              (verdict (id worker-run verdict &optional findings round plan)
                (cl-letf (((symbol-function 'my/plan-review-accept) #'ignore)
                          ((symbol-function 'pichat-job-executor-session-run)
                           (lambda (_owner _session) id)))
                  (call "pichat_job_report_verdict"
                        (append (list :worker_run_id worker-run :plan_id (or plan "a") :scope "One"
                                      :round (or round 1) :verdict verdict)
                                (and findings (list :findings findings))))))
              (report (id root verdict &optional plan) (verdict id root verdict nil 1 plan))
              (finish (id)
                (pichat-test-job-tools-finish store id)
                (pichat-job-executor-notify-changed executor))
              (status (id) (my/plan-status executor (pichat-job-chain store id))))
           (prepare "a" w1)
           (pichat-plan-loop-test--write "next.json" (pichat-plan-loop-test--plan))
           (pichat-plan-loop-test--write "check.json" [])
           ,@body)))))

(defmacro my/with-chat-chain (&rest body)
  "Run BODY in `my/with-plan-chat' with one job slot."
  (declare (indent 0))
  `(my/with-plan-chat
     (let ((pichat-jobs-max-concurrency 1))
       ,@body)))

(ert-deftest pichat-plan-loop-advance-needs-a-live-approved-chain ()
  (dolist (case '(single stopped missed rebound missing failed decision limit approved))
    (ert-info ((format "Mode: %s" case))
      (my/with-plan-chat
        (let* ((root (start "a" (if (eq case 'single) :false t)))
               (id (review root)))
          (should-error (report id root "CHANGES"))
          (should-error (report id root "ACCEPT" "b"))
          (unless (eq case 'missing)
            (report id root "ACCEPT")
            (should-error (report id root "ACCEPT")))
          (should-not (pichat-job-verdict (pichat-job-record store 'runs id)))
          (when (eq case 'stopped)
            (let ((request (list :action "stop" :run_id id)))
              (let ((pichat-tools-calling-session nil))
                (should-error (pichat-tool/pichat_plan_continue request)))
              (pichat-tool/pichat_plan_continue request)))
          (if (eq case 'failed)
              (progn (pichat-test-job--stop store id) (pichat-job-executor-notify-changed executor))
            (finish id))
          (should (equal (plist-get (status root) :verdict)
                         (if (memq case '(failed missing)) :null "ACCEPT")))
          (should-error (my/plan-advance executor root))
          (pichat-test-chain-answer (car sent) nil (and (eq case 'missed) "gone"))
          (when (eq case 'rebound) (cl-incf (pichat-session-process-generation session)))
          (when (eq case 'limit) (setq pichat-jobs-max-notified-runs 1))
          (pichat-plan-loop-test--write "show.json"
            (pichat-plan-loop-test--plan :id "a" :tasks
              (vector '(:title "One" :state "DONE" :depth 2)
                      (list :title (if (eq case 'decision) "Decide format" "Two") :state "TODO" :depth 2))))
          (if (eq case 'approved)
              (let* ((reply (json-parse-string (my/plan-advance executor id) :object-type 'plist))
                     (next (status (plist-get reply :run_id))))
                (should (eq t (plist-get next :automatic)))
                (should (equal "Two" (plist-get next :scope)))
                (let ((queued (pichat-job-record store 'runs (plist-get reply :run_id))))
                  ;; The next task runs the same worker and waits for its chat.
                  (should (equal worker (plist-get queued :job-id)))
                  (should (equal "deferred" (plist-get queued :followup)))
                  (should-not (pichat-job-task-recheck queued))
                  (cl-incf (pichat-session-process-generation session))
                  (should (pichat-job-task-recheck queued))))
            (should-error (my/plan-advance executor id)))
          (should-error (my/plan-advance executor root))
          (should (= (length (pichat-job-records store 'runs)) (if (eq case 'approved) 3 2))))))))

(ert-deftest pichat-plan-loop-independent-reviews ()
  (my/with-plan-chat
    (let* ((a (start "a" t)) (ra (review a)))
      (prepare "b" w2)
      (let* ((b (start "b" t)) (rb (review b)))
        (should-error (report ra b "ACCEPT"))
        (report ra a "ACCEPT")
        (verdict rb b "CHANGES" ["Fix"] 1 "b")
        (finish rb) (finish ra)
        (should (equal "ACCEPT" (plist-get (status a) :verdict)))
        (should (equal "CHANGES" (plist-get (status b) :verdict)))
        ;; CHANGES waits for the chat's correction: still one loop, never an advance.
        (should (eq :false (plist-get (status b) :can_advance)))
        (should (eq t (plist-get (status b) :automatic)))))))

(ert-deftest pichat-plan-loop-stop-from-chat ()
  (my/with-plan-chat
    (let* ((root (start "a" t)) (id (review root)))
      (save-window-excursion
        (switch-to-buffer buffer)
        (when (getenv "PLAN_NARROW") (split-window-right))
        (execute-kbd-macro (kbd "M-x pichat-jobs-chat-chain RET"))
        (when (getenv "PLAN_NARROW") (should (< (window-body-width) 45)))
        (unwind-protect
            (progn
              (goto-char (point-min))
              (search-forward "Stop after this task")
              (backward-char)
              (execute-kbd-macro (kbd "RET"))
              (should (eq :false (plist-get (status root) :automatic)))
              (report id root "ACCEPT") (finish id)
              (pichat-test-chain-answer (car sent))
              (should-error (my/plan-advance executor id))
              (should (= 2 (length (pichat-job-records store 'runs)))))
          (when (derived-mode-p 'pichat-jobs-chain-mode) (kill-buffer)))))))

(ert-deftest pichat-plan-loop-approval-prompts-use-short-questions-and-fallback ()
  (my/with-plan-chat
    (let* ((start-tool (gethash "pichat_plan_start" pichat-tools-registry))
           (continue-tool (gethash "pichat_plan_continue" pichat-tools-registry))
           (root (start "a" t))
           (prompt-for
            (lambda (tool params)
              (pichat-approval-format-prompt
               (pichat-tool-name tool) params
               (pichat-tools-approval-summary tool params session))))
           (one-task (funcall prompt-for start-tool
                              (list :job_id worker :input "plan: a; scope: One" :automatic :false)))
           (automatic (funcall prompt-for start-tool
                               (list :job_id worker :input "plan: a; scope: One" :automatic t)))
           (stop-known (funcall prompt-for continue-tool (list :run_id root :action "stop")))
           (advance-known (funcall prompt-for continue-tool (list :run_id root :action "advance")))
           (stop-unknown (funcall prompt-for continue-tool (list :run_id "run-missing" :action "stop")))
           (advance-unknown (funcall prompt-for continue-tool (list :run_id "run-missing" :action "advance")))
           (bad-start (funcall prompt-for start-tool
                               (list :job_id worker :input "not a plan" :automatic :false)))
           (bad-continue (funcall prompt-for continue-tool (list :run_id root :action "bogus"))))
      (should (equal "Start a · One (one task only)? " one-task))
      (should (equal "Start a · One and continue after each ACCEPT? " automatic))
      (should-not (equal one-task automatic))
      (should (equal "Stop a · One after the current task and review? " stop-known))
      (should (equal "Start the next task after a · One? " advance-known))
      (should (equal "Stop run run-missing after the current task and review? " stop-unknown))
      (should (equal "Start the next task after run run-missing? " advance-unknown))
      (dolist (prompt (list one-task automatic stop-known advance-known stop-unknown advance-unknown))
        (should-not (string-match-p "pichat_plan_\\|arguments\\|Allow\\?" prompt)))
      (should (string-match-p "\\`Emacs tool pichat_plan_start, arguments.*not a plan.*Allow\\? \\'"
                              bad-start))
      (should (string-match-p "\\`Emacs tool pichat_plan_continue, arguments.*bogus.*Allow\\? \\'"
                              bad-continue))
      ;; Long task names truncate the target, keeping the mode suffix intact.
      (let* ((long-task (make-string 300 ?x))
             (long-input (format "plan: a; scope: %s" long-task))
             (long-one (funcall prompt-for start-tool
                                (list :job_id worker :input long-input :automatic :false)))
             (long-auto (funcall prompt-for start-tool
                                 (list :job_id worker :input long-input :automatic t)))
             (long-stop (cl-letf (((symbol-function 'my/plan--continue-approval-target)
                                   (lambda (_run-id) (format "a · %s" long-task))))
                          (funcall prompt-for continue-tool (list :run_id root :action "stop"))))
             (long-advance (cl-letf (((symbol-function 'my/plan--continue-approval-target)
                                      (lambda (_run-id) (format "a · %s" long-task))))
                             (funcall prompt-for continue-tool (list :run_id root :action "advance")))))
        (should (string-suffix-p "… (one task only)? " long-one))
        (should (string-suffix-p "… and continue after each ACCEPT? " long-auto))
        (should-not (equal long-one long-auto))
        (should (string-suffix-p "… after the current task and review? " long-stop))
        (should (string-suffix-p "…? " long-advance))
        (dolist (prompt (list long-one long-auto long-stop long-advance))
          (should (<= (string-width (string-trim-right prompt))
                      pichat-tools-approval-summary-limit)))))))

(ert-deftest pichat-plan-loop-fresh-start-never-inherits-approval ()
  (let ((pichat-approval-policy-file (make-temp-file "plan-approval"))
        (pichat-approval-rules nil))
    (unwind-protect
        (progn
          (pichat-approval-set "pichat_plan_start" 'allow)
          (cl-letf (((symbol-function 'completing-read)
                     (lambda (_prompt choices _pred _req _init _hist default &rest _)
                       (let ((items (all-completions "" choices)))
                         (should (equal '("Allow once" "Deny") items))
                         (should (equal "Allow once" default)))
                       "Deny")))
            (should-not (pichat-approval-approve-p
                         "pichat_plan_start" (pichat-tool-mutating-p my/test-start-tool)))))
      (delete-file pichat-approval-policy-file))))

(ert-deftest pichat-plan-loop-emergency-cancellation-does-not-release-or-advance ()
  (my/with-plan-chat
    (let ((a (start "a" t)))
      (prepare "b" w2)
      (let ((b (start "b" t)))
        (prepare "a" w1)
        (facts "DONE")
        (pichat-test-chain-end executor a "uncertain")
        ;; An uncertain worker keeps its reservation and starts no review.
        (should (equal "uncertain" (plist-get (pichat-job-record store 'runs a) :state)))
        (should (= 2 (length (pichat-job-records store 'runs))))
        (should (eq :false (plist-get (status a) :automatic)))
        (should-error (my/plan-advance executor a))
        (should (string-match-p "uncertain" (plist-get (chain a) :blocking_reason)))
        (should (eq t (plist-get (status b) :automatic)))
        (should (pichat-job-claim store b 9))))))

(ert-deftest pichat-plan-loop-review-reads-only-the-assigned-jj-change ()
  (pichat-test-with-job-executor ()
    (let* ((process-environment (cons (concat "HOME=" agent-dir) process-environment))
           (root (file-truename project-dir))
           (default-directory root)
           (_ (should (zerop (call-process "jj" nil nil nil "git" "init"))))
           ;; A change whose diff takes several pages; jj records it in @.
           (_ (let ((coding-system-for-write 'utf-8-unix))
                (write-region (my/test-review-diff-text 200000) nil
                              (expand-file-name "large.txt" root) nil 'silent)
                (should (zerop (call-process "jj" nil nil nil "status")))))
           (my/plan-review--pins (make-hash-table :test #'equal))
           (project (pichat-job-project root))
           (change (my/plan-review-jj root "log" "--no-graph" "-r" "@" "-T" "change_id"))
           (workspace (pichat-job-workspace-key (pichat-job-workspace-identity root)))
           (spec (list :directory root :project project))
           (data (list :plan "a" :project "example" :path root :binding "binding" :task "One"))
           (task (list :adapter "plan-loop" :data data))
           (work (list :id "work" :spec spec :workspace workspace :dispatch '(:run-id "review")
                       :task (cons :role (cons "work" task))))
           (review (list :id "review" :state "running" :spec spec :workspace workspace
                         :task (cons :role (cons "after-run" task))
                         :trigger '(:origin-run "work") :event (list :run-id "work")))
           (pichat-jobs--executor executor)
           (pichat-jobs-file (pichat-job-store-file store)))
      (cl-letf (((symbol-function 'pichat-job-executor-session-run) (lambda (&rest _) "review"))
                ((symbol-function 'pichat-job-record)
                 (lambda (_store _kind id) (if (equal id "work") work review)))
                ((symbol-function 'my/plan-loop--helper)
                 (lambda (directory &rest args)
                   (should (equal directory root))
                   (should (equal args '("workspace" "show" "a")))
                   (list :plan_id "a" :state "bound" :project "example" :local (list :workspace_path root)
                         :binding (list :binding_id "binding" :changes (list (list :change_id change :scope "One")))))))
        (dolist (section '("workspace" "log" "diff"))
          (should (json-parse-string (my/plan-review-read (list :section section)))))
        (let ((expected (with-temp-buffer
                          (let ((coding-system-for-read 'utf-8-unix))
                            (should (zerop (call-process "jj" nil t nil "--ignore-working-copy"
                                                         "--color=never" "diff" "--git")))
                            (string-trim-right (buffer-string)))))
              (result (my/test-review-pages
                       (lambda (offset)
                         (json-parse-string
                          (my/plan-review-read (list :section "diff" :offset offset))
                          :object-type 'plist :null-object :null)))))
          (should (> (length expected) my/plan-review-jj-limit))
          (should (equal expected (car result))))
        (should-error (my/plan-review-read '(:section "log" :revision "all()")))
        (should-error (my/plan-review-read '(:section "diff" :path "/")))
        (setf (plist-get (plist-get review :event) :run-id) "foreign")
        (should-error (my/plan-review-context))
        (setf (plist-get (plist-get review :event) :run-id) "work")
        (cl-flet ((refused (pattern)
                    (let ((err (should-error (my/plan-review-context))))
                      (should (string-match-p pattern (error-message-string err))))))
          ;; Read failures and malformed output are not reported as a mismatch.
          (cl-letf (((symbol-function 'my/plan-review-jj)
                     (lambda (&rest _) (user-error "STOP: jj failed (exit 1): boom"))))
            (refused "\\`STOP: jj failed (exit 1): boom\\'"))
          (cl-letf (((symbol-function 'my/plan-review-jj)
                     (lambda (&rest _) (concat "Warning: noise\n" (make-string 40 ?a)))))
            (refused "malformed output"))
          ;; A genuine mismatch: the workspace moved on to another change.
          (should (zerop (call-process "jj" nil nil nil "new")))
          (refused "no longer current"))
        (setq change "@ | all()")
        (should-error (my/plan-review-context))))))

(defmacro my/with-fake-jj (script &rest body)
  "Run BODY with a jj on `exec-path' that runs shell SCRIPT.
Afterwards no review process or buffer may remain."
  (declare (indent 1))
  `(let* ((bin (make-temp-file "plan-review-jj" t))
          (exec-path (list bin)))
     (unwind-protect
         (progn
           (with-temp-file (expand-file-name "jj" bin)
             (insert "#!/bin/sh\n" ,script "\n"))
           (set-file-modes (expand-file-name "jj" bin) #o755)
           ,@body
           (should-not (seq-filter (lambda (process)
                                     (string-prefix-p "plan-review" (process-name process)))
                                   (process-list)))
           (should-not (seq-filter (lambda (buffer)
                                     (string-prefix-p " *plan-review-jj" (buffer-name buffer)))
                                   (buffer-list))))
       (delete-directory bin t))))

(defun my/test-review-jj-refused (pattern)
  "Assert that a review jj read fails with a STOP matching PATTERN."
  (let ((err (should-error (my/plan-review-jj temporary-file-directory "log") :type 'user-error)))
    (should (string-match-p (concat "\\`STOP: " pattern) (error-message-string err)))
    err))

(ert-deftest pichat-plan-loop-review-jj-reads-complete-output ()
  (let ((commit "0123456789abcdef0123456789abcdef01234567"))
    (my/with-fake-jj (format "printf 'Warning: noise\\n' >&2; echo \"$*\"; echo %s" commit)
      ;; Fixed options first; standard error stays out of the result.
      (should (equal (concat "--ignore-working-copy --color=never --no-pager log\n" commit)
                     (my/plan-review-jj temporary-file-directory "log")))
      ;; jj exits before the first wait (a pause right after the start): its
      ;; output is still read in full instead of an empty result.
      (let ((start (symbol-function 'make-process)))
        (cl-letf (((symbol-function 'make-process)
                   (lambda (&rest args)
                     (prog1 (apply start args)
                       (let ((end (+ (float-time) 0.3)))
                         (while (< (float-time) end)))))))
          (dotimes (_ 3)
            (should (string-suffix-p commit (my/plan-review-jj temporary-file-directory "log")))))))
    ;; Output larger than a pipe buffer arrives complete, up to the limit.
    (my/with-fake-jj "head -c 120000 /dev/zero | tr '\\0' x"
      (should (equal (make-string 120000 ?x) (my/plan-review-jj temporary-file-directory "diff"))))))

(ert-deftest pichat-plan-loop-review-jj-fails-closed-with-diagnostics ()
  ;; A failed exit names jj's diagnostic, never its standard output.
  (my/with-fake-jj "echo partial; printf '\\n\\033[1mError: Revision does not exist\\n' >&2; exit 3"
    (let ((message (error-message-string
                    (my/test-review-jj-refused "jj failed (exit 3): \\[1mError: Revision does not exist\\'"))))
      (should-not (string-match-p "partial\\|\033" message))))
  (my/with-fake-jj "exit 1"
    (my/test-review-jj-refused "jj failed (exit 1): no diagnostic\\'"))
  ;; Diagnostics stay one bounded line.
  (my/with-fake-jj "head -c 5000 /dev/zero | tr '\\0' e >&2; exit 1"
    (should (< (length (error-message-string (my/test-review-jj-refused "jj failed"))) 260)))
  (my/with-fake-jj "kill -9 $$"
    (my/test-review-jj-refused "jj failed (signal 9)"))
  ;; Time and size limits stop the read and clean up.
  (let ((my/plan-review-jj-seconds 0.3) (start (float-time)))
    (my/with-fake-jj "echo partial; exec sleep 5"
      (my/test-review-jj-refused "jj did not finish within 0.3 seconds")
      (should (< (- (float-time) start) 3))))
  (let ((my/plan-review-jj-limit 100))
    (dolist (stream '("" " >&2"))
      (let ((start (float-time)))
        (my/with-fake-jj (format "head -c 1000 /dev/zero | tr '\\0' x%s; exec sleep 30" stream)
          (my/test-review-jj-refused "jj output exceeded the review limit")
          (should (< (- (float-time) start) 3))))))
  ;; No jj at all.
  (let ((exec-path (list (make-temp-file "plan-review-empty" t))))
    (unwind-protect (my/test-review-jj-refused "jj could not be started")
      (delete-directory (car exec-path) t))))

(defun my/test-review-diff-text (size)
  "Return SIZE characters of diff-like text with multibyte characters."
  (let ((pieces ["+ascii line\n" "+ä ö ü ß €\n" "+漢字かな\n" "+😀 e\u0301 \U0001F468\u200D\U0001F4BB\n"]))
    (with-temp-buffer
      (let ((i 0))
        (while (< (buffer-size) size)
          (insert (aref pieces (% i (length pieces))))
          (setq i (1+ i))))
      (buffer-substring (point-min) (+ (point-min) size)))))

(defun my/test-review-pages (fetch)
  "Return the text of every page FETCH returns from offset 0, and the pages.
FETCH takes an offset and returns a page plist."
  (let ((offset 0) pages)
    (while (integerp offset)
      (let ((page (funcall fetch offset)))
        (push page pages)
        (setq offset (plist-get page :next_offset))))
    (setq pages (nreverse pages))
    (cons (mapconcat (lambda (page) (or (plist-get page :text) (plist-get page :content))) pages)
          pages)))

(defmacro my/with-fake-diff (text &rest body)
  "Run BODY with a fake jj whose standard output is TEXT in UTF-8."
  (declare (indent 1))
  `(let ((file (make-temp-file "plan-review-diff")))
     (unwind-protect
         (progn
           (let ((coding-system-for-write 'utf-8-unix))
             (write-region ,text nil file nil 'silent))
           (my/with-fake-jj (format "cat %s" (shell-quote-argument file))
             ,@body))
       (delete-file file))))

(ert-deftest pichat-plan-loop-review-pages-reconstruct-large-diffs ()
  (let* ((text (my/test-review-diff-text 300001))
         (fetch (lambda (offset) (my/plan-review-jj-page temporary-file-directory '("diff") offset))))
    ;; Well beyond the old single-read limit, with trailing whitespace.
    (my/with-fake-diff (concat text " \n\t\n")
      (should (> (length text) my/plan-review-jj-limit))
      (let* ((result (my/test-review-pages fetch)) (pages (cdr result)))
        (should (equal text (car result)))
        (should (= 5 (length pages)))
        (dolist (page pages)
          (should (= (length text) (plist-get page :length)))
          (should (<= (length (plist-get page :text)) my/plan-review-page-limit)))
        (should (eq :null (plist-get (car (last pages)) :next_offset)))
        ;; Any offset up to the end; beyond it the read is refused.
        (should (equal (substring text 12345 (+ 12345 my/plan-review-page-limit))
                       (plist-get (funcall fetch 12345) :text)))
        (should (equal "" (plist-get (funcall fetch (length text)) :text)))
        (should-error (funcall fetch (1+ (length text))) :type 'user-error)))
    ;; Page boundaries: empty, exactly one page, one character more, and
    ;; whitespace that only trails the text beyond a page.
    (let ((my/plan-review-page-limit 10))
      (dolist (case '("" "0123456789" "0123456789€" "€€€€€€€€€€          \n\n"))
        (my/with-fake-diff case
          (let ((result (my/test-review-pages fetch)))
            (should (equal (string-trim-right case) (car result)))
            (should (= (max 1 (ceiling (length (string-trim-right case)) 10))
                       (length (cdr result))))))))
    ;; Trailing whitespace that arrives in several chunks is dropped too.
    (my/with-fake-jj "printf 'ab \\t'; sleep 0.2; printf ' \\n'; sleep 0.2; printf '\\n\\n'"
      (should (equal '("ab" 2) (let ((page (funcall fetch 0)))
                                 (list (plist-get page :text) (plist-get page :length))))))
    ;; Small output reads as before.
    (let ((small (my/test-review-diff-text 5000)))
      (my/with-fake-diff small
        (should (equal (my/plan-review-jj temporary-file-directory "diff")
                       (plist-get (funcall fetch 0) :text)))
        (should (eq :null (plist-get (funcall fetch 0) :next_offset)))))
    ;; Limits and failures fail closed, without a page.
    (let ((my/plan-review-diff-limit 1000))
      (my/with-fake-diff (make-string 2000 ?x)
        (should (string-match-p "\\`STOP: jj output exceeded"
                                (error-message-string (should-error (funcall fetch 0)))))))
    (my/with-fake-jj "head -c 200000 /dev/zero | tr '\\0' x; echo 'Error: gone' >&2; exit 1"
      (should (string-match-p "\\`STOP: jj failed (exit 1): Error: gone"
                              (error-message-string (should-error (funcall fetch 65536))))))
    (let ((my/plan-review-jj-seconds 0.3))
      (my/with-fake-jj "head -c 200000 /dev/zero | tr '\\0' x; exec sleep 5"
        (should (string-match-p "did not finish"
                                (error-message-string (should-error (funcall fetch 0)))))))))

(ert-deftest pichat-plan-loop-review-pages-the-diff-of-one-commit ()
  (let* ((my/plan-review--pins (make-hash-table :test #'equal))
         (commit (make-string 40 ?a))
         (context (list :reviewer "review" :commit commit :path temporary-file-directory
                        :worker '(:id "work" :result "completed")))
         (text (my/test-review-diff-text 150000))
         (read (lambda (&rest params)
                 (json-parse-string (my/plan-review-read params) :object-type 'plist
                                    :null-object :null)))
         (refused (lambda (pattern &rest params)
                    (let ((err (should-error (my/plan-review-read params) :type 'user-error)))
                      (ert-info ((error-message-string err))
                        (should (string-match-p pattern (error-message-string err))))))))
    (cl-letf (((symbol-function 'my/plan-review-context) (lambda () context))
              ((symbol-function 'my/plan-loop--helper) (lambda (&rest _) '(:org "* Plan")))
              ((symbol-function 'pichat-jobs-run-answer)
               ;; The worker always reports the current commit: only the pin can refuse.
               (lambda (_) (format "Verification: {\"commit\":\"%s\",\"checks\":[{\"name\":\"ERT\",\"passed\":true,\"result\":\"ok\"}]}"
                                   (plist-get context :commit)))))
      (my/with-fake-diff text
        ;; Later pages only follow the last page of this reviewer run.
        (funcall refused "Pass offset 0" :section "diff" :offset 65536)
        (funcall refused "Only the diff section" :section "plan" :offset 0)
        (funcall refused "Pass offset as an integer" :section "diff" :offset -1)
        (funcall refused "Pass offset as an integer" :section "diff" :offset "1")
        (let ((first (funcall read :section "diff")))
          (should (equal commit (plist-get first :commit)))
          (should (= 150000 (plist-get first :length)))
          (should (string-match-p "read every page.*offset 65536" (plist-get first :notice)))
          (funcall refused "Pass offset 65536" :section "diff" :offset 100)
          ;; Another reviewer run has no position of its own yet.
          (let ((saved context))
            (setq context (plist-put (copy-sequence context) :reviewer "other"))
            (funcall refused "Pass offset 0" :section "diff" :offset 65536)
            (setq context saved))
          (should (equal (plist-get first :content)
                         (plist-get (funcall read :section "diff" :offset 0) :content))))
        (let ((result (my/test-review-pages
                       (lambda (offset) (funcall read :section "diff" :offset offset)))))
          (should (equal text (car result)))
          (should (string-match-p "Last page" (plist-get (car (last (cdr result))) :notice)))
          (dolist (page (cdr result))
            (should (equal commit (plist-get page :commit)))))
        ;; Other sections keep their shape and the pinned commit.
        (should (equal '(:commit :content) (seq-filter #'keywordp (funcall read :section "plan")))))
      ;; Pages that disagree are an incomplete read.
      (my/with-fake-diff text (funcall read :section "diff"))
      (my/with-fake-diff (my/test-review-diff-text 140000)
        (funcall refused "STOP: the diff of a+ changed length" :section "diff" :offset 65536))
      ;; A rewritten change stops every section and ACCEPT.
      (my/plan-review-accept "work")
      (setq context (plist-put context :commit (make-string 40 ?b)))
      (dolist (section '("diff" "plan" "log" "workspace" "verification"))
        (funcall refused "STOP: the assigned change was rewritten from a+ to b+" :section section))
      (should (string-match-p "rewritten" (error-message-string
                                           (should-error (my/plan-review-accept "work")))))
      ;; The reviewer's context check runs first: no other run reads a page.
      (cl-letf (((symbol-function 'my/plan-review-context)
                 (lambda () (user-error "Not the assigned plan reviewer; reimport the global jobs"))))
        (funcall refused "Not the assigned plan reviewer" :section "diff" :offset 0)))
    ;; Old pins expire.
    (let ((my/plan-review-pin-seconds 0))
      (puthash "stale" (list :commit commit :time 0) my/plan-review--pins)
      (my/plan-review--pin "fresh" commit)
      (should-not (gethash "stale" my/plan-review--pins)))))

(ert-deftest pichat-plan-loop-review-requires-current-verification ()
  (let* ((my/plan-review--pins (make-hash-table :test #'equal))
         (commit (make-string 40 ?a))
         (context (list :reviewer "rev-1" :commit commit :path temporary-file-directory
                        :worker '(:id "work" :result "completed")))
         (answer (format "Verification: {\"commit\":\"%s\",\"checks\":[{\"name\":\"ERT\",\"passed\":true,\"result\":\"2 passed\"}]}"
                         commit)))
    (cl-letf (((symbol-function 'my/plan-review-context) (lambda () context))
              ((symbol-function 'pichat-jobs-run-answer) (lambda (_) answer)))
      (my/plan-review-accept "work")
      (should-error (my/plan-review-accept "other"))
      ;; Stale worker verification fails closed.
      (let ((stale (plist-put (copy-sequence context) :commit (make-string 40 ?b))))
        (should-not (eq t (plist-get (my/plan-review-verification stale) :passed)))
        (should (equal "stale" (plist-get (my/plan-review-verification stale) :worker_status))))
      ;; Independent required without runner blocks ACCEPT.
      (setq context (plist-put (copy-sequence context) :policy '(:independent t)))
      (should-error (my/plan-review-accept "work"))
      ;; Missing required check blocks ACCEPT.
      (setq context (plist-put (copy-sequence context) :policy '(:checks ("other"))))
      (should-error (my/plan-review-accept "work"))
      ;; Skipped required check stays outstanding.
      (setq context (plist-put (copy-sequence context) :policy '(:checks ("ERT" "live"))))
      (setq answer (format "Verification: {\"commit\":\"%s\",\"checks\":[{\"name\":\"ERT\",\"passed\":true,\"result\":\"1829 passed, 21 skipped (optional RPC without --full)\"},{\"name\":\"live\",\"passed\":false,\"status\":\"skipped\",\"result\":\"live Emacs check not run\"}]}"
                           commit))
      (let ((v (my/plan-review-verification context)))
        (should (eq :false (plist-get v :passed)))
        (should (equal ["live"] (plist-get v :missing_checks)))
        (should (equal [] (plist-get v :failed_checks))))
      (should-error (my/plan-review-accept "work"))
      ;; Passing suite with documented optional skips passes when all required checks pass.
      (setq context (plist-put (copy-sequence context) :policy '(:checks ("ERT"))))
      (let ((v (my/plan-review-verification context)))
        (should (eq t (plist-get v :passed)))
        (should (equal [] (plist-get v :missing_checks))))
      (my/plan-review-accept "work")
      ;; Explicit failure blocks ACCEPT.
      (setq context (plist-put (copy-sequence context) :policy nil))
      (setq answer (format "Verification: {\"commit\":\"%s\",\"checks\":[{\"name\":\"ERT\",\"passed\":false,\"result\":\"1 failed\"}]}"
                           commit))
      (should-error (my/plan-review-accept "work"))
      ;; Missing worker verification without reviewer checks blocks ACCEPT.
      (setq answer nil)
      (should-error (my/plan-review-accept "work")))))

(ert-deftest pichat-plan-loop-review-runs-named-checks-and-validates-combined-evidence ()
  (let* ((my/plan-review--pins (make-hash-table :test #'equal))
         (commit (make-string 40 ?c))
         (live-ran 0)
         (workspace (make-temp-file "plan-review-ws-" t))
         (policy (list :checks '("ERT" "live")
                       :runners (list
                                 (cons "live"
                                       (list :fn (lambda (dir)
                                                   (cl-incf live-ran)
                                                   (should (equal (file-name-as-directory workspace) dir))
                                                   ;; Editor state mutated here must be restored.
                                                   (set-buffer (get-buffer-create " *scratch-temp*"))
                                                   (list :passed t :status "passed"
                                                         :result "live Emacs reload verified"))))
                                 (cons "failing"
                                       (list :command (list "sh" "-c" "echo 'defect at foo.el:12'; exit 1")))
                                 (cons "passing-cmd"
                                       (list :command (list "sh" "-c" "echo 'ok 10 passed'")))
                                 (cons "unavailable"
                                       (list :fn (lambda (_dir)
                                                   (list :passed nil :status "unavailable"
                                                         :result "daemon socket not found"))))
                                 (cons "slow"
                                       (list :command (list "sh" "-c" "sleep 5") :timeout 0.2))
                                 (cons "noisy"
                                       (list :command (list "sh" "-c" "head -c 2000 /dev/zero | tr '\\0' x")
                                             :output-limit 100)))))
         (context (list :reviewer "rev-2" :commit commit :path workspace
                        :worker '(:id "work" :result "completed")
                        :policy policy))
         (answer (format "Verification: {\"commit\":\"%s\",\"checks\":[{\"name\":\"ERT\",\"passed\":true,\"result\":\"31 passed\"}]}"
                         commit))
         (read-json (lambda (&rest params)
                      (json-parse-string (my/plan-review-read params)
                                         :object-type 'plist :null-object :null :false-object :false))))
    (unwind-protect
        (cl-letf (((symbol-function 'my/plan-review-context) (lambda () context))
                  ((symbol-function 'pichat-jobs-run-answer) (lambda (_) answer)))
          ;; Missing worker evidence for "live" is reported, with "live" available to run.
          (let* ((before (plist-get (funcall read-json :section "verification") :content)))
            (should (eq :false (plist-get before :passed)))
            (should (equal ["live"] (plist-get before :missing_checks)))
            (should (seq-contains-p (plist-get before :available_checks) "live" #'equal)))
          (should-error (my/plan-review-accept "work"))
          ;; Disallowed / unconfigured check names and bad params are refused.
          (should-error (my/plan-review-read '(:section "run_check" :check "rm -rf /")) :type 'user-error)
          (should-error (my/plan-review-read '(:section "run_check")) :type 'user-error)
          (should-error (my/plan-review-read '(:section "verification" :check "live")) :type 'user-error)
          ;; Running the missing check recovers evidence and restores current buffer.
          (let* ((orig-buf (current-buffer))
                 (res (funcall read-json :section "run_check" :check "live"))
                 (entry (plist-get res :content)))
            (should (eq orig-buf (current-buffer)))
            (should (= 1 live-ran))
            (should (equal commit (plist-get res :commit)))
            (should (equal "reviewer" (plist-get entry :source)))
            (should (eq t (plist-get entry :passed)))
            (should (equal "passed" (plist-get entry :status)))
            (should (string-match-p "live Emacs reload" (plist-get entry :result))))
          ;; Combined worker + reviewer verification now satisfies ACCEPT.
          (let* ((after (plist-get (funcall read-json :section "verification") :content)))
            (should (eq t (plist-get after :passed)))
            (should (equal "Combined worker and reviewer verification" (plist-get after :source)))
            (should (equal [] (plist-get after :missing_checks))))
          (my/plan-review-accept "work")
          ;; Command runner: passing, timeout, output limit, unavailable.
          (let ((ok (plist-get (funcall read-json :section "run_check" :check "passing-cmd") :content)))
            (should (eq t (plist-get ok :passed)))
            (should (string-match-p "ok 10 passed" (plist-get ok :result))))
          (let ((unavail (plist-get (funcall read-json :section "run_check" :check "unavailable") :content)))
            (should (eq :false (plist-get unavail :passed)))
            (should (equal "unavailable" (plist-get unavail :status))))
          (let ((slow (plist-get (funcall read-json :section "run_check" :check "slow") :content)))
            (should (eq :false (plist-get slow :passed)))
            (should (equal "failed" (plist-get slow :status)))
            (should (string-match-p "did not finish" (plist-get slow :result))))
          ;; A recorded failure cannot be silently discarded: ACCEPT is now blocked.
          (should-error (my/plan-review-accept "work"))
          ;; Fresh reviewer run: test output limit and conflicting worker pass vs reviewer fail.
          (clrhash my/plan-review--pins)
          (let ((noisy (plist-get (funcall read-json :section "run_check" :check "noisy") :content)))
            (should (eq :false (plist-get noisy :passed)))
            (should (string-match-p "exceeded 100" (plist-get noisy :result))))
          (clrhash my/plan-review--pins)
          (setq answer (format "Verification: {\"commit\":\"%s\",\"checks\":[{\"name\":\"failing\",\"passed\":true,\"result\":\"worker claimed pass\"}]}"
                               commit))
          (setq context (plist-put (copy-sequence context)
                                   :policy (list :checks '("failing")
                                                 :runners (plist-get policy :runners))))
          (let ((fail (plist-get (funcall read-json :section "run_check" :check "failing") :content)))
            (should (eq :false (plist-get fail :passed)))
            (should (string-match-p "defect at foo.el:12" (plist-get fail :result))))
          (let ((v (plist-get (funcall read-json :section "verification") :content)))
            (should (eq :false (plist-get v :passed)))
            (should (equal ["failing"] (plist-get v :conflicts))))
          (should (string-match-p "conflicting check failures"
                                  (error-message-string (should-error (my/plan-review-accept "work")))))
          ;; Missing worker verification entirely can still be satisfied by reviewer checks.
          (clrhash my/plan-review--pins)
          (setq answer "scope-done without verification line")
          (setq context (plist-put (copy-sequence context)
                                   :policy (list :checks '("passing-cmd")
                                                 :runners (plist-get policy :runners))))
          (should-error (my/plan-review-accept "work"))
          (funcall read-json :section "run_check" :check "passing-cmd")
          (my/plan-review-accept "work")
          ;; Stale revision change during a check stops the check and blocks ACCEPT.
          (clrhash my/plan-review--pins)
          (let ((calls 0))
            (cl-letf (((symbol-function 'my/plan-review-context)
                       (lambda ()
                         (cl-incf calls)
                         (if (> calls 1)
                             (plist-put (copy-sequence context) :commit (make-string 40 ?d))
                           context))))
              (should (string-match-p "revision or assignment changed"
                                      (error-message-string
                                       (should-error (my/plan-review-read '(:section "run_check" :check "passing-cmd")))))))))
      (when (get-buffer " *scratch-temp*") (kill-buffer " *scratch-temp*"))
      (delete-directory workspace t))))

(ert-deftest pichat-plan-loop-review-correction-cycle-with-reviewer-checks ()
  ;; End-to-end fixture: worker omits a required check, reviewer runs it,
  ;; finds a defect -> CHANGES -> correction round -> reviewer confirms -> ACCEPT.
  (my/with-chat-chain
    (let* ((my/plan-review--pins (make-hash-table :test #'equal))
           (defect-fixed nil)
           (commit1 (make-string 40 ?1))
           (commit2 (make-string 40 ?2))
           (current-commit commit1)
           (policy (list :checks '("ERT" "live")
                         :runners (list (cons "live"
                                              (lambda (_dir)
                                                (if defect-fixed
                                                    (list :passed t :status "passed"
                                                          :result "live reload clean")
                                                  (list :passed nil :status "failed"
                                                        :result "void-function my/missing at user/foo.el:9")))))))
           (root (chat-start)))
      (facts "DONE")
      ;; Round 1 worker completes with ERT passing (including optional skips) but omits live check.
      (pichat-test-chain-end
       executor root "completed"
       (list :version 2 :leaf "final"
             :entries [(:id "final" :type "message"
                        :message (:role "assistant" :content []))]
             :response (format "scope-done\nVerification: {\"commit\":\"%s\",\"checks\":[{\"name\":\"ERT\",\"passed\":true,\"result\":\"1829 passed, 21 skipped (optional RPC)\"}]}"
                               commit1)))
      (notified)
      (let ((rev1 (to-review root)))
        (running rev1)
        (cl-letf (((symbol-function 'my/plan-review-context)
                   (lambda ()
                     (list :reviewer rev1 :commit current-commit :path w1
                           :worker (pichat-job-record store 'runs root)
                           :policy policy)))
                  ((symbol-function 'pichat-job-executor-session-run)
                   (lambda (_owner _session) rev1)))
          ;; Reviewer runs missing check -> discovers defect -> ACCEPT blocked, reports CHANGES.
          (let ((res (json (my/plan-review-read '(:section "run_check" :check "live")))))
            (should (eq :false (plist-get (plist-get res :content) :passed))))
          (refused (lambda () (call "pichat_job_report_verdict"
                                    (list :worker_run_id root :plan_id "a" :scope "One"
                                          :round 1 :verdict "ACCEPT")))
                   "failed checks")
          (call "pichat_job_report_verdict"
                (list :worker_run_id root :plan_id "a" :scope "One"
                      :round 1 :verdict "CHANGES"
                      :findings ["user/foo.el:9 calls void-function my/missing during live reload"])))
        (finish rev1)
        (notified)
        ;; Orchestrator restarts worker for round 2 correction.
        (let ((fix (to-worker rev1)))
          (setq defect-fixed t
                current-commit commit2)
          (pichat-test-chain-end
           executor fix "completed"
           (list :version 2 :leaf "final"
                 :entries [(:id "final" :type "message"
                            :message (:role "assistant" :content []))]
                 :response (format "scope-done\nVerification: {\"commit\":\"%s\",\"checks\":[{\"name\":\"ERT\",\"passed\":true,\"result\":\"1829 passed, 21 skipped (optional RPC)\"}]}"
                                   commit2)))
          (notified)
          (let ((rev2 (to-review fix)))
            (running rev2)
            (cl-letf (((symbol-function 'my/plan-review-context)
                       (lambda ()
                         (list :reviewer rev2 :commit current-commit :path w1
                               :worker (pichat-job-record store 'runs fix)
                               :policy policy)))
                      ((symbol-function 'pichat-job-executor-session-run)
                       (lambda (_owner _session) rev2)))
              ;; Reviewer runs missing live check -> passes -> ACCEPT succeeds through real gate.
              (let ((res (json (my/plan-review-read '(:section "run_check" :check "live")))))
                (should (eq t (plist-get (plist-get res :content) :passed))))
              (call "pichat_job_report_verdict"
                    (list :worker_run_id fix :plan_id "a" :scope "One"
                          :round 2 :verdict "ACCEPT")))
            (finish rev2)
            (notified)
            (should (equal "ACCEPT" (plist-get (chain rev2) :verdict)))))))))

;;; Chat-driven chains

(ert-deftest pichat-plan-loop-chat-drives-review-and-corrections ()
  (my/with-chat-chain
    (let* ((root (chat-start))
           (entry (pichat-job-executor-chain-entry executor root)))
      (should (plist-get entry :notice))
      (should (equal "deferred" (plist-get (pichat-job-record store 'runs root) :followup)))
      (refused (lambda () (to-review root)) "is queued")
      (facts "DONE")
      (pichat-test-chain-end executor root "completed")
      ;; One bounded notice for the settled run, not the chain finish message.
      (should (= 1 (length sent)))
      (should (string-match-p "A run of a plan chain started from this chat settled"
                              (format "%S" (car sent))))
      (should (string-match-p "pichat_plan_run_reply" (format "%S" (car sent))))
      (refused (lambda () (to-review root)) "not notified")
      (notified)
      ;; Records decide, not the reply.
      (dolist (case (list (list "TODO" nil nil "not DONE")
                          (list "DONE" "finish One" nil "next action")
                          (list "DONE" nil (bound :state "claimed" :claim '(:owner "pid:9" :owner_alive t))
                                "still claimed")
                          (list "DONE" nil (bound :binding '(:binding_id "binding-2")) "binding changed")))
        (apply #'facts (butlast case))
        (should (string-match-p (car (last case)) (plist-get (chain root) :blocking_reason)))
        (refused (lambda () (to-review root)) (car (last case))))
      (facts "DONE")
      (should (equal "review" (plist-get (chain root) :eligible_action)))
      (let ((review (to-review root)))
        (should (equal review (plist-get (plist-get (pichat-job-record store 'runs root) :dispatch) :run-id)))
        (refused (lambda () (to-review root)) "not the latest\\|already")
        (should (= 2 (pichat-job-executor-chat-runs executor session)))
        ;; One slot: the review is admitted.
        (should (eq t (plist-get (pichat-job-admission store review 1) :ready)))
        (running review)
        (refused (lambda () (to-worker review)) "is running")
        (refused (lambda () (verdict review root "CHANGES")) "does not match")
        (verdict review root "CHANGES" ["Fix the parser at a.el:3" "Add a test"])
        (finish review)
        (notified)
        (should (equal "restart" (plist-get (chain review) :eligible_action)))
        (let* ((fix (to-worker review))
               (run (pichat-job-record store 'runs fix)))
          (should (equal review (plist-get (plist-get run :trigger) :requested-by)))
          (should (equal "deferred" (plist-get run :followup)))
          (should (equal (concat "plan: a; scope: One\nfindings (round 1):\n"
                                 "1. Fix the parser at a.el:3\n2. Add a test")
                         (plist-get run :input)))
          (refused (lambda () (to-worker review)) "not the latest\\|already")
          ;; A changed workspace stops the queued correction at its start.
          (facts "DONE" nil (bound :binding '(:binding_id "binding-2")))
          (should (pichat-job-task-recheck run))
          (facts "DONE")
          (should-not (pichat-job-task-recheck run))
          (pichat-test-chain-end executor fix "completed")
          (notified)
          (let ((second (to-review fix)))
            (running second)
            (verdict second fix "ACCEPT" nil 2)
            (finish second)
            (notified)
            ;; An accepted automatic chain may advance: no blocker with it.
            (pichat-plan-loop-test--write "show.json"
              (pichat-plan-loop-test--plan :id "a" :tasks [(:title "One" :state "DONE" :depth 2)
                                                          (:title "Two" :state "TODO" :depth 2)]))
            (let ((status (chain second)))
              (should (equal "ACCEPT" (plist-get status :verdict)))
              (should (eq t (plist-get status :automatic)))
              (should (eq t (plist-get status :can_advance)))
              (should (equal "advance" (plist-get status :eligible_action)))
              (should (eq :null (plist-get status :blocking_reason))))
            (should (= 4 (length (pichat-job-records store 'runs))))
            ;; One notice per settled run.
            (should (= 4 (length sent)))))))))

(ert-deftest pichat-plan-loop-chat-accept-signals-agree ()
  ;; pichat-subagents Phase 4, review run-24ad711cc27defb15bf0ea3f: ACCEPT
  ;; came with can_advance true and a blocking reason at the same time.
  (dolist (case '((approved nil) (manual nil) (stopped nil)
                  (running "is running") (foreign "Only the starting chat")
                  (missed "not notified") (rebound "starting chat")
                  (decision "decision or blocked") (last "No unstarted next phase")
                  (claimed "claimed by")))
    (ert-info ((format "Case: %s" (car case)))
      (my/with-chat-chain
        (pcase-let* ((`(,name ,pattern) case)
                     (root (start "a" (if (eq name 'manual) :false t)))
                     (review (review root)))
          (when (eq name 'stopped)
            (pichat-tool/pichat_plan_continue (list :action "stop" :run_id root)))
          (verdict review root "ACCEPT")
          (unless (eq name 'running)
            (finish review)
            (pichat-test-chain-answer (car sent) nil (and (eq name 'missed) "gone")))
          (when (eq name 'rebound) (cl-incf (pichat-session-process-generation session)))
          (pichat-plan-loop-test--write "show.json"
            (pichat-plan-loop-test--plan
             :id "a" :tasks (vconcat (list '(:title "One" :state "DONE" :depth 2))
                                     (unless (eq name 'last)
                                       (list (list :title (if (eq name 'decision) "Decide format" "Two")
                                                   :state "TODO" :depth 2))))))
          (when (eq name 'claimed)
            (pichat-plan-loop-test--write "workspace-show.json"
              (bound :state "claimed" :claim '(:owner "pid:9" :owner_alive t))))
          (cl-labels ((as-chat (thunk)
                        ;; The foreign case asks from another chat.
                        (if (eq name 'foreign)
                            (let ((pichat-tools-calling-session (copy-pichat-session session)))
                              (funcall thunk))
                          (funcall thunk)))
                      (inspect () (as-chat (lambda () (chain review))))
                      (advance ()
                        (as-chat (lambda ()
                                   (json (call "pichat_plan_continue"
                                               (list :action "advance" :run_id review)))))))
            (let* ((status (inspect))
                   (action (plist-get status :eligible_action))
                   (blocker (plist-get status :blocking_reason)))
              ;; A verdict counts once its review settled.
              (should (equal (if (eq name 'running) :null "ACCEPT") (plist-get status :verdict)))
              (should (equal review (plist-get status :current_run)))
              ;; One signal: advance exactly with can_advance, never with a blocker.
              (should (eq (equal "advance" action) (eq t (plist-get status :can_advance))))
              (should (or (eq :null action) (eq :null blocker)))
              (pcase name
                ('approved
                 (should (equal "advance" action))
                 (should (eq :null blocker))
                 (let ((next (plist-get (advance) :run_id)))
                   (should (equal "Two" (plist-get (status next) :scope)))
                   ;; Exactly once: the accepted chain now names its successor.
                   (let ((after (chain review)))
                     (should (eq :null (plist-get after :eligible_action)))
                     (should (eq :false (plist-get after :can_advance)))
                     (should (string-match-p (regexp-quote next) (plist-get after :blocking_reason))))
                   (refused #'advance "No automatic continuation")
                   (should (= 3 (length (pichat-job-records store 'runs))))))
                ((or 'manual 'stopped)
                 ;; Waits for the user's Continue: neither action nor blocker.
                 (should (eq :null action))
                 (should (eq :null blocker))
                 (should (eq :false (plist-get status :automatic))))
                (_
                 (should (eq :null action))
                 (should (stringp blocker))
                 (should (string-match-p pattern blocker))))
              (unless (eq name 'approved)
                (should-error (advance))
                (should (= 2 (length (pichat-job-records store 'runs))))))))))))

(ert-deftest pichat-plan-loop-chat-changes-payload-reaches-the-correction ()
  ;; run-eace08bb5d6c200928972912: the reviewer's CHANGES with findings, as a
  ;; runtime sends it (a JSON array), was refused because Jobs stores
  ;; findings as a vector.  The same payload now reaches the correction.
  (my/with-chat-chain
    (let* ((root (chat-start))
           (review (review root))
           (findings ["Phase 3 criterion \"Show the chosen base and files\" is only partly met."
                      "Related to finding 1: the \"unsaved buffers left out\" statement can be false in jj."
                      "pichat/docs/extending.md line 331 is 81 columns."]))
      ;; The refused call: Jobs never accepted findings as a list.
      (should-error (pichat-job-report-verdict store review root 1 "CHANGES"
                                               (append findings nil)))
      ;; Payload checks name the problem instead of a generic refusal.
      (refused (lambda () (verdict review root "ACCEPT" ["Fix"])) "only with CHANGES")
      (refused (lambda () (verdict review root "CHANGES" [1 2])) "array of texts")
      (refused (lambda () (verdict review root "CHANGES" (vector (make-string 2001 ?x))))
               "at most")
      (refused (lambda () (verdict review root "CHANGES" ["  "])) "nonblank")
      (should-not (pichat-job-verdict (pichat-job-record store 'runs review)))
      (should (json (verdict review root "CHANGES" findings)))
      (should (equal findings (plist-get (pichat-job-record store 'runs review) :findings)))
      (refused (lambda () (verdict review root "CHANGES" findings)) "does not match")
      (finish review)
      (notified)
      (let ((fix (pichat-job-record store 'runs (to-worker review))))
        (should (equal (concat "plan: a; scope: One\nfindings (round 1):\n1. " (aref findings 0)
                               "\n2. " (aref findings 1) "\n3. " (aref findings 2))
                       (plist-get fix :input)))
        (should (= 2 (plist-get (pichat-job-chain store (plist-get fix :id)) :round)))))))

(ert-deftest pichat-plan-loop-chat-reads-complete-replies-only-of-its-chains ()
  ;; run-371f62ef3dede23480347f1f: the chat saw only the start of a long
  ;; worker reply and was refused its evidence.
  (my/with-chat-chain
    (let* ((reply (concat "scope-done — a · One\n" (make-string 19000 ?x) "\nChange: END"))
           (evidence (list :version 2 :response reply :leaf "final"
                           :entries [(:id "final" :type "message"
                                      :message (:role "assistant" :content []))]))
           (root (chat-start)))
      (refused (lambda () (call "pichat_plan_run_reply" (list :run_id root))) "not available yet")
      (facts "DONE")
      (pichat-test-chain-end executor root "completed" evidence)
      (notified)
      (let ((inspect (json (call "pichat_job_run_inspect" (list :run_id root)))))
        (should (eq t (plist-get inspect :response_truncated)))
        (should-not (string-match-p "END" (plist-get inspect :response))))
      (refused (lambda () (call "pichat_job_run_evidence" (list :run_id root :part "reply")))
               "Only an after-run job run")
      ;; Page by page, the whole reply.
      (let ((offset 0) (text "") (pages 0))
        (while offset
          (let ((page (json (call "pichat_plan_run_reply" (list :run_id root :offset offset)))))
            (should (= (length reply) (plist-get page :reply_length)))
            (should (equal "reply" (plist-get page :part)))
            (should-not (plist-get page :messages))
            (setq text (concat text (plist-get page :text))
                  offset (let ((next (plist-get page :next_offset))) (and (integerp next) next)))
            (cl-incf pages)))
        (should (equal reply text))
        (should (= 3 pages)))
      ;; Another chat, a runtime without chat, a closed chat: refused.
      (let ((pichat-tools-calling-session (copy-pichat-session session)))
        (refused (lambda () (call "pichat_plan_run_reply" (list :run_id root))) "Only the starting chat")
        (refused (lambda () (call "pichat_plan_start_review" (list :worker_run_id root :reason "x")))
                 "Only the starting chat"))
      (let ((pichat-tools-calling-session nil))
        (refused (lambda () (my/plan-run-reply (list :run_id root))) "Only the starting chat"))
      (refused (lambda () (call "pichat_plan_run_reply" (list :run_id "run-000000000000000000000000")))
               "run-000000000000000000000000")
      ;; The reviewer's reply is readable too, once it settled.
      (let ((review (to-review root)))
        (running review)
        (verdict review root "STOP")
        (pichat-test-job-tools-finish store review (plist-put (copy-sequence evidence) :response "STOP — a"))
        (pichat-job-executor-notify-changed executor)
        (should (equal "STOP — a" (plist-get (json (call "pichat_plan_run_reply" (list :run_id review)))
                                             :text))))
      ;; Runs outside plan chains are not this tool's to read.
      (let ((other (pichat-job-save store (pichat-test-job-spec repo))))
        (let ((id (plist-get (json (call "pichat_job_run_now" (list :job_id other))) :run_id)))
          (pichat-test-chain-end executor id "completed" evidence)
          (refused (lambda () (call "pichat_plan_run_reply" (list :run_id id)))
                   "not part of a plan chain")))
      (pichat-test-chain-answer (car sent))
      (kill-buffer buffer)
      (refused (lambda () (my/plan-run-reply (list :run_id root))) "starting chat"))))

(ert-deftest pichat-plan-loop-runs-only-the-chat-pair-from-its-chat ()
  (my/with-chat-chain
    (let ((old-reviewer (pichat-test-job--import
                         store (pichat-test-job--define "global" agent-dir "plan-reviewer"
                                                        :preset "plan-reviewer")))
          (old-worker (pichat-test-job--import
                       store (pichat-test-job--define "global" agent-dir "plan-worker" :input "Task"
                                                      :after_job '(:scope "global" :id "plan-reviewer")))))
      (ignore old-reviewer)
      (cl-labels ((runs () (length (pichat-job-records store 'runs))))
        ;; The retired unattended pair is refused with what to import.
        (refused (lambda () (chat-start old-worker)) "retired.*plan-reviewer-chat and then plan-worker-chat")
        ;; The worker never starts outside its chat (Jobs, Repeat, Continue work).
        (refused (lambda ()
                   (pichat-job-executor-submit-options
                    executor (list :job-id worker :input "plan: a; scope: One"
                                   :project (pichat-job-project repo))))
                 "runs only from the orchestrator chat")
        (should (= 0 (runs)))
        ;; The tool has no mode; the approval prompt uses a short action question.
        (refused (lambda () (pichat-tool/pichat_plan_start
                             (list :job_id worker :input "plan: a; scope: One" :automatic :false
                                   :mode "unattended")))
                 "mode")
        (should (equal '(:question . "Start a · One (one task only)?")
                       (pichat-tools-approval-summary
                        my/test-start-tool
                        (list :job_id worker :input "plan: a; scope: One" :automatic :false)
                        session)))
        (let ((root (start "a" :false)))
          (should (plist-get (pichat-job-executor-chain-entry executor root) :notice))
          (should (equal "deferred" (plist-get (pichat-job-record store 'runs root) :followup))))))))

(ert-deftest pichat-plan-loop-chat-steps-refuse-what-the-chat-may-not-drive ()
  (dolist (case '(missed rebound closed uncertain failed cancelled foreign rounds))
    (ert-info ((format "Case: %s" case))
      (my/with-chat-chain
        (let ((root (chat-start)))
          (facts "DONE")
          (pcase case
            ('uncertain (pichat-test-chain-end executor root "uncertain"))
            ('failed (pichat-test-chain-end executor root "failed"))
            (_ (pichat-test-chain-end executor root "completed")))
          (pichat-test-chain-answer (car sent) nil (and (eq case 'missed) "gone"))
          (pcase case
            ('rebound (cl-incf (pichat-session-process-generation session)))
            ('closed (kill-buffer buffer)))
          (pcase case
            ('missed (refused (lambda () (to-review root)) "not notified"))
            ((or 'rebound 'closed) (refused (lambda () (my/plan-transition "review" root "x"))
                                            "starting chat"))
            ('uncertain (refused (lambda () (to-review root)) "uncertain"))
            ('failed (refused (lambda () (to-review root)) "ended as failed"))
            ('cancelled
             (let ((review (to-review root)))
               (pichat-job-executor-cancel executor review)
               (pichat-test-chain-answer (car sent))
               (refused (lambda () (to-worker review)) "ended as cancelled")
               (refused (lambda () (to-review root)) "not the latest")))
            ('foreign
             (let ((pichat-tools-calling-session (copy-pichat-session session)))
               (refused (lambda () (to-review root)) "starting chat"))
             (let ((review (to-review root)))
               (refused (lambda () (to-worker root)) "not the latest")
               (running review)
               (verdict review root "STOP")
               (finish review)
               (pichat-test-chain-answer (car sent))
               (refused (lambda () (to-worker review)) "no review that reported CHANGES")))
            ('rounds
             (let ((my/plan-max-round 1) (review (to-review root)))
               (running review)
               (verdict review root "CHANGES" ["Fix"])
               (finish review)
               (pichat-test-chain-answer (car sent))
               (refused (lambda () (to-worker review)) "was the last"))))
          ;; Refusals start nothing and keep no reservation behind.
          (unless (memq case '(cancelled foreign rounds))
            (should (= 1 (length (pichat-job-records store 'runs))))
            (should (= 0 (hash-table-count my/plan--reservations)))))))))

(ert-deftest pichat-plan-loop-chat-dispatches-once-and-never-retries ()
  (my/with-chat-chain
    ;; Two requests at once: the one that loses sees the changed chain.
    (let* ((root (prog1 (chat-start) (facts "DONE"))) (nested nil)
           (helper (symbol-function 'my/plan-loop--helper)))
      (pichat-test-chain-end executor root "completed")
      (notified)
      (cl-letf (((symbol-function 'my/plan-loop--helper)
                 (lambda (&rest args)
                   (unless nested
                     (setq nested 'running
                           nested (list (to-review root))))
                   (apply helper args))))
        (refused (lambda () (to-review root)) "already has a next step"))
      (progn
        (should (= 2 (length (pichat-job-records store 'runs))))
        (should (equal (car nested)
                       (plist-get (plist-get (pichat-job-record store 'runs root) :dispatch) :run-id)))
        (let ((review (car nested)))
          (running review)
          (verdict review root "CHANGES" ["Fix"])
          (finish review)
          (notified)
          ;; A request during the correction's preparation is refused.
          (let (inner)
            (cl-letf (((symbol-function 'my/plan-loop--helper)
                       (lambda (&rest args)
                         (when (and (gethash review my/plan--reservations) (not inner))
                           (setq inner (should-error (to-worker review))))
                         (apply helper args))))
              (to-worker review))
            (should (string-match-p "pending" (error-message-string inner))))
          (should (= 3 (length (pichat-job-records store 'runs)))))))))

(ert-deftest pichat-plan-loop-chat-failed-dispatch-is-not-retried ()
  (my/with-chat-chain
    (let ((root (prog1 (chat-start) (facts "DONE"))))
      (pichat-test-chain-end executor root "completed")
      (notified)
      (cl-letf (((symbol-function 'pichat-job--commit)
                 (lambda (&rest _) (error "Disk full"))))
        (refused (lambda () (to-review root)) "Disk full"))
      ;; Also after the cause is gone: inspect, then start again with approval.
      (refused (lambda () (to-review root)) "failed next step")
      (should (string-match-p "failed next step" (plist-get (chain root) :blocking_reason)))
      (should (= 1 (length (pichat-job-records store 'runs))))
      (should (equal "deferred" (plist-get (plist-get (pichat-job-record store 'runs root) :dispatch)
                                           :state))))))

(ert-deftest pichat-plan-loop-chat-rechecks-the-chat-run-limit-at-dispatch ()
  (my/with-chat-chain
    (let* ((root (prog1 (chat-start) (facts "DONE")))
           (helper (symbol-function 'my/plan-loop--helper))
           (other nil))
      (pichat-test-chain-end executor root "completed")
      (notified)
      (cl-labels
          ((other-run-during (thunk)
             ;; Another run started by this chat during a helper call
             ;; brings it to the limit after the first check passed.
             (setq other nil)
             (cl-letf (((symbol-function 'my/plan-loop--helper)
                        (lambda (&rest args)
                          (unless other
                            (setq other t)
                            (should (< (pichat-job-executor-chat-runs executor session)
                                       pichat-jobs-max-notified-runs))
                            (setq pichat-jobs-max-notified-runs
                                  (1+ (pichat-job-executor-chat-runs executor session)))
                            (pichat-job-executor-chat-run-started executor session))
                          (apply helper args))))
               (funcall thunk))))
        (let ((runs (length (pichat-job-records store 'runs))))
          (other-run-during (lambda () (refused (lambda () (to-review root)) "limit")))
          (should other)
          ;; Refused: nothing started, no reservation kept, worker still deferred.
          (should (= runs (length (pichat-job-records store 'runs))))
          (should (= 0 (hash-table-count my/plan--reservations)))
          (should (equal "deferred" (plist-get (plist-get (pichat-job-record store 'runs root) :dispatch)
                                               :state))))
        (setq pichat-jobs-max-notified-runs 10)
        (let ((review (to-review root)))
          (running review)
          (verdict review root "CHANGES" ["Fix"])
          (finish review)
          (notified)
          (let ((runs (length (pichat-job-records store 'runs))))
            (other-run-during (lambda () (refused (lambda () (to-worker review)) "limit")))
            (should other)
            (should (= runs (length (pichat-job-records store 'runs))))
            ;; Only the earlier review dispatch keeps its reservation.
            (should (= 1 (hash-table-count my/plan--reservations)))
            (should-not (gethash review my/plan--reservations))
            (should (equal review (plist-get (chain review) :current_run)))))))))

(ert-deftest pichat-plan-loop-chat-records-one-history-line-per-step ()
  (my/with-chat-chain
    (let ((root (prog1 (chat-start) (facts "DONE"))))
      (pichat-test-chain-end executor root "completed")
      (notified)
      (pichat-plan-loop-test--argv)
      (let* ((reply (json (pichat-tool/pichat_plan_start_review
                           (list :worker_run_id root :reason "  Treated reply as scope-done  "))))
             (review (plist-get reply :run_id))
             (line (format "Chat-driven review of One after worker run %s (change kkkkkkkkkkkk): Treated reply as scope-done"
                           root))
             (argv (pichat-plan-loop-test--argv)))
        ;; The step records the line once, unchanged next action, then checks.
        (should (equal line (plist-get reply :history)))
        (should (equal (cl-subseq (member "next" argv) 0 5)
                       (list "next" "a" my/plan-review-ready "--note" line)))
        (should (= 1 (cl-count "next" argv :test #'equal)))
        (should (equal (cl-subseq (member "check" argv) 0 2) '("check" "a")))
        (should (< (cl-position "next" argv :test #'equal)
                   (cl-position "check" argv :test #'equal)))
        (running review)
        (verdict review root "CHANGES" ["Fix"])
        (finish review)
        (notified)
        (let ((fix (plist-get (json (pichat-tool/pichat_plan_restart
                                     (list :reviewer_run_id review :reason "Finding is in scope")))
                              :run_id)))
          (should fix)
          (should (member (format "Chat-driven correction round 2 of One after review run %s: Finding is in scope"
                                  review)
                          (pichat-plan-loop-test--argv))))
        ;; Refused steps and chain inspection write nothing.
        (refused (lambda () (to-worker review)) "not the latest\\|already")
        (chain review)
        (should-not (member "next" (pichat-plan-loop-test--argv)))))))

(ert-deftest pichat-plan-loop-chat-history-failure-stops-the-step ()
  (dolist (case '(multi-line write check claimed))
    (ert-info ((format "Case: %s" case))
      (my/with-chat-chain
        (let ((root (prog1 (chat-start) (facts "DONE")))
              (step (symbol-function 'my/plan--step)))
          (pichat-test-chain-end executor root "completed")
          (notified)
          (pichat-plan-loop-test--argv)
          (pcase case
            ('multi-line
             (refused (lambda () (pichat-tool/pichat_plan_start_review
                                  (list :worker_run_id root :reason "One\nTwo")))
                      "one-line reason"))
            ('write
             (pichat-plan-loop-test--write "next.exit" 1)
             (refused (lambda () (to-review root)) "next"))
            ('check
             (pichat-plan-loop-test--write "check.exit" 1)
             (refused (lambda () (to-review root)) "check"))
            ('claimed
             ;; A worker claims the plan after the step's checks passed.
             (cl-letf (((symbol-function 'my/plan--step)
                        (lambda (&rest args)
                          (prog1 (apply step args)
                            (facts "DONE" nil (bound :state "claimed"
                                                     :claim '(:owner "pid:9" :owner_alive t)))))))
               (refused (lambda () (to-review root)) "still claimed"))))
          ;; Nothing dispatched; the worker still waits for its review.
          (should (= 1 (length (pichat-job-records store 'runs))))
          (should (equal "deferred" (plist-get (plist-get (pichat-job-record store 'runs root) :dispatch)
                                               :state)))
          (let ((argv (pichat-plan-loop-test--argv)))
            (if (eq case 'check)
                (progn
                  ;; The line was written: never again for this run.
                  (should (member "next" argv))
                  (delete-file "check.exit")
                  (refused (lambda () (to-review root)) "failed next step")
                  (should-not (member "next" (pichat-plan-loop-test--argv))))
              (should (eq (eq case 'write) (and (member "next" argv) t)))
              (should (= 0 (hash-table-count my/plan--reservations)))
              (when (file-exists-p "next.exit") (delete-file "next.exit"))
              (facts "DONE")
              (should (to-review root)))))))))

(ert-deftest pichat-plan-loop-chat-stop-keeps-the-review-and-cancel-ends-it ()
  (my/with-chat-chain
    (let ((root (prog1 (chat-start) (facts "DONE"))))
      ;; Stop after this task revokes later scopes only.
      (pichat-tool/pichat_plan_continue (list :action "stop" :run_id root))
      (should (eq :false (plist-get (chain root) :automatic)))
      (pichat-test-chain-end executor root "completed")
      (notified)
      (should (to-review root))))
  (my/with-chat-chain
    ;; A cancelled worker run starts no review and ends the scope's steps.
    (let ((root (prog1 (chat-start) (facts "DONE"))))
      (pichat-job-executor-cancel executor root)
      (pichat-job-executor-notify-changed executor)
      (when sent (pichat-test-chain-answer (car sent)))
      (refused (lambda () (to-review root)) "cancelled\\|not notified")
      (should (= 1 (length (pichat-job-records store 'runs)))))))

(provide 'pichat-plan-control-test)
;;; pichat-plan-control-test.el ends here
