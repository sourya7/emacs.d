;;; pichat-plan-control-test.el --- Plan review tests -*- lexical-binding: t; -*-

;; Load after pichat-plan-loop-test.el and pichat-plan-control.el.
(require 'pichat-test-job-tools)
(require 'pichat-test-jobs)
(require 'pichat-plan-control)
(require 'pichat-plan-review)

(defconst my/test-review-tools
  (mapcar (lambda (name) (cons name (gethash name pichat-tools-registry)))
          '("pichat_plan_review" "pichat_job_report_verdict")))

(defconst my/test-start-tool (gethash "pichat_plan_start" pichat-tools-registry))

(defmacro my/with-plan-chat (&rest body)
  "Run BODY with an inert chat and fake plans helper."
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
                         store (pichat-test-job--define "global" agent-dir "plan-reviewer"
                                                        :preset "plan-reviewer")))
              (worker (pichat-test-job--import
                       store (pichat-test-job--define "global" agent-dir "plan-worker" :input "Task"
                                                      :after_job '(:scope "global" :id "plan-reviewer"))))
              (pichat-tools-calling-session session)
              (pichat-jobs-max-notified-runs 10)
              (pichat-jobs-max-concurrency 9))
         (dolist (tool my/test-review-tools)
           (puthash (car tool) (cdr tool) pichat-tools-registry))
         (setf (pichat-session-owner-directory session) repo
               (pichat-session-owner-scope-key session) (concat "project|local|" repo))
         (cl-labels
             ((prepare (plan path)
                (pichat-plan-loop-test--write "workspace-show.json"
                  (pichat-plan-loop-test--workspace :plan_id plan :local (list :workspace_path path)))
                (pichat-plan-loop-test--write "show.json"
                  (pichat-plan-loop-test--plan :id plan :tasks [(:title "One" :state "TODO" :depth 2)])))
              (start (plan auto)
                (plist-get (json-parse-string
                            (pichat-tool/pichat_plan_start
                             (list :job_id worker :input (format "plan: %s; scope: One" plan)
                                   :automatic auto)) :object-type 'plist) :run_id))
              (review (root)
                (pichat-test-chain-end executor root "completed")
                (let* ((id (pichat-test-job--after-run store root))
                       (attempt (plist-get (pichat-job-claim store id 9) :attempt)))
                  (pichat-job-advance store id attempt "running") id))
              (report (id root verdict &optional plan)
                ;; Chain policy tests assume the revision check passed.
                (cl-letf (((symbol-function 'my/plan-review-accept) #'ignore)
                          ((symbol-function 'pichat-job-executor-session-run)
                           (lambda (_owner _session) id)))
                  (pichat-tool/pichat_job_report_verdict
                   (list :worker_run_id root :plan_id (or plan "a") :scope "One" :round 1 :verdict verdict))))
              (finish (id)
                (pichat-test-job-tools-finish store id)
                (pichat-job-executor-notify-changed executor))
              (status (id) (my/plan-status executor (pichat-job-chain store id))))
           (prepare "a" w1)
           (pichat-plan-loop-test--write "next.json" (pichat-plan-loop-test--plan))
           (pichat-plan-loop-test--write "check.json" [])
           ,@body)))))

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
        (pichat-job-executor-submit-options
         executor (list :job-id worker :requested-by rb :project (pichat-job-project repo)
                        :input "plan: b; scope: One\nfindings (round 1):\n1. Fix"))
        (report rb b "CHANGES" "b")
        (finish rb) (finish ra)
        (should (equal "ACCEPT" (plist-get (status a) :verdict)))
        (should (equal "CHANGES" (plist-get (status b) :verdict)))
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

(ert-deftest pichat-plan-loop-fresh-start-never-inherits-approval ()
  (let ((pichat-approval-policy-file (make-temp-file "plan-approval"))
        (pichat-approval-rules nil))
    (unwind-protect
        (progn
          (pichat-approval-set "pichat_plan_start" 'allow)
          (cl-letf (((symbol-function 'completing-read)
                     (lambda (_prompt choices &rest _)
                       (should-not (member "Always allow" choices)) "Deny")))
            (should-not (pichat-approval-approve-p
                         "pichat_plan_start" (pichat-tool-mutating-p my/test-start-tool)))))
      (delete-file pichat-approval-policy-file))))

(ert-deftest pichat-plan-loop-emergency-cancellation-does-not-release-or-advance ()
  (my/with-plan-chat
    (let ((a (start "a" t)))
      (prepare "b" w2)
      (let ((b (start "b" t)))
        (pichat-test-chain-end executor a "uncertain")
        (let* ((ra (pichat-test-job--after-run store a))
               (attempt (plist-get (pichat-job-claim store ra 9) :attempt)))
          (pichat-job-advance store ra attempt "running")
          (report ra a "STOP") (finish ra)
          (should (equal "uncertain" (plist-get (pichat-job-record store 'runs a) :state)))
          (should (eq :false (plist-get (status ra) :automatic)))
          (should-error (my/plan-advance executor a))
          (should (eq t (plist-get (status b) :automatic)))
          (should (pichat-job-claim store b 9)))))))

(ert-deftest pichat-plan-loop-review-reads-only-the-assigned-jj-change ()
  (pichat-test-with-job-executor ()
    (let* ((process-environment (cons (concat "HOME=" agent-dir) process-environment))
           (root (file-truename project-dir))
           (default-directory root)
           (_ (should (zerop (call-process "jj" nil nil nil "git" "init"))))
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
        (should-error (my/plan-review-read '(:section "log" :revision "all()")))
        (should-error (my/plan-review-read '(:section "diff" :path "/")))
        (setf (plist-get (plist-get review :event) :run-id) "foreign")
        (should-error (my/plan-review-context))
        (setf (plist-get (plist-get review :event) :run-id) "work")
        (setq change "@ | all()")
        (should-error (my/plan-review-context))))))

(ert-deftest pichat-plan-loop-review-requires-current-verification ()
  (let* ((context '(:commit "current" :worker (:id "work" :result "completed")))
         (answer "Verification: {\"commit\":\"current\",\"checks\":[{\"name\":\"ERT\",\"passed\":true,\"result\":\"2 passed\"}]}"))
    (cl-letf (((symbol-function 'my/plan-review-context) (lambda () context))
              ((symbol-function 'pichat-jobs-run-answer) (lambda (_) answer)))
      (my/plan-review-accept "work")
      (should-error (my/plan-review-accept "other"))
      (let ((context (plist-put (copy-sequence context) :commit "other")))
        (should-not (eq t (plist-get (my/plan-review-verification context) :passed))))
      (setq context (plist-put context :policy '(:independent t)))
      (should-error (my/plan-review-accept "work"))
      (setq context (plist-put context :policy '(:checks ("other"))))
      (should-error (my/plan-review-accept "work"))
      (setq context (plist-put context :policy nil))
      (setq answer (string-replace "true" "false" answer))
      (should-error (my/plan-review-accept "work"))
      (setq answer nil)
      (should-error (my/plan-review-accept "work")))))

;;; Chat-driven chains

(defmacro my/with-chat-chain (&rest body)
  "Run BODY in `my/with-plan-chat' with chat mode on and one job slot."
  (declare (indent 0))
  `(my/with-plan-chat
     (let* ((my/plan-chat-mode-enabled t)
            (my/plan--reservations (make-hash-table :test #'equal))
            (pichat-jobs-max-concurrency 1)
            (change (make-string 32 ?k))
            (chat-reviewer (pichat-test-job--import
                            store (pichat-test-job--define "global" agent-dir "plan-reviewer-chat"
                                                           :preset "plan-reviewer")))
            (chat-worker (pichat-test-job--import
                          store (pichat-test-job--define
                                 "global" agent-dir "plan-worker-chat" :input "Task"
                                 :after_job '(:scope "global" :id "plan-reviewer-chat")))))
       (ignore chat-reviewer)
       (cl-labels
           ((json (text) (json-parse-string text :object-type 'plist :array-type 'list
                                            :null-object :null :false-object :false))
            (bound (&rest changes)
              (apply #'pichat-plan-loop-test--workspace
                     :plan_id "a" :local (list :workspace_path w1)
                     :binding (list :binding_id "binding-1"
                                    :changes (vector (list :change_id change :scope "One")))
                     changes))
            (facts (state &optional next workspace)
              (pichat-plan-loop-test--write "show.json"
                (pichat-plan-loop-test--plan :id "a" :next_action (or next my/plan-review-ready)
                                             :tasks (vector (list :title "One" :state state :depth 2))))
              (pichat-plan-loop-test--write "workspace-show.json" (or workspace (bound))))
            (chat-start (&optional mode job)
              (plist-get (json (pichat-tool/pichat_plan_start
                                (list :job_id (or job (if (equal mode "unattended") worker chat-worker))
                                      :input "plan: a; scope: One" :automatic t
                                      :mode (or mode "chat"))))
                         :run_id))
            (chain (id) (json (pichat-tool/pichat_plan_chain (list :run_id id))))
            (to-review (id) (plist-get (json (pichat-tool/pichat_plan_start_review
                                              (list :worker_run_id id :reason "Record agrees")))
                                       :run_id))
            (to-worker (id) (plist-get (json (pichat-tool/pichat_plan_restart
                                              (list :reviewer_run_id id :reason "Findings are clear")))
                                       :run_id))
            (refused (thunk pattern)
              (let ((err (should-error (funcall thunk))))
                (ert-info ((format "%S" err))
                  (should (string-match-p pattern (error-message-string err))))))
            (notified () (pichat-test-chain-answer (car sent)))
            (running (id)
              (pichat-job-advance store id (plist-get (pichat-job-claim store id 1) :attempt) "running"))
            (verdict (id worker verdict &optional findings round)
              (cl-letf (((symbol-function 'my/plan-review-accept) #'ignore)
                        ((symbol-function 'pichat-job-executor-session-run)
                         (lambda (_owner _session) id)))
                (pichat-tool/pichat_job_report_verdict
                 (append (list :worker_run_id worker :plan_id "a" :scope "One"
                               :round (or round 1) :verdict verdict)
                         (and findings (list :findings findings)))))))
         ,@body))))

(ert-deftest pichat-plan-loop-chat-drives-review-and-corrections ()
  (my/with-chat-chain
    (let ((my/plan-chat-mode-enabled nil))
      (refused #'chat-start "not enabled"))
    (let* ((root (chat-start))
           (entry (pichat-job-executor-chain-entry executor root)))
      (should (equal "chat" (plist-get entry :plan-mode)))
      (should (equal "deferred" (plist-get (pichat-job-record store 'runs root) :followup)))
      (should (equal "chat" (plist-get (chain root) :mode)))
      (refused (lambda () (to-review root)) "is queued")
      (facts "DONE")
      (pichat-test-chain-end executor root "completed")
      ;; One bounded notice for the settled run, not the chain finish message.
      (should (= 1 (length sent)))
      (should (string-match-p "A run of a plan chain started from this chat settled"
                              (format "%S" (car sent))))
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
        (should-error (verdict review root "CHANGES"))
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
            (let ((status (chain second)))
              (should (equal "ACCEPT" (plist-get status :verdict)))
              (should (eq t (plist-get status :automatic)))
              (should (eq t (plist-get status :can_advance)))
              (should (eq :null (plist-get status :eligible_action)))
              (should (string-match-p "reported ACCEPT" (plist-get status :blocking_reason))))
            (should (= 4 (length (pichat-job-records store 'runs))))
            ;; One notice per settled run.
            (should (= 4 (length sent)))
            ;; The approved advance keeps the chain's mode and job.
            (pichat-plan-loop-test--write "show.json"
              (pichat-plan-loop-test--plan :id "a" :tasks [(:title "One" :state "DONE" :depth 2)
                                                           (:title "Two" :state "TODO" :depth 2)]))
            (let* ((next (plist-get (json (my/plan-advance executor second)) :run_id))
                   (run (pichat-job-record store 'runs next)))
              (should (equal chat-worker (plist-get run :job-id)))
              (should (equal "deferred" (plist-get run :followup)))
              (should (equal "chat" (plist-get (pichat-job-executor-chain-entry executor next)
                                               :plan-mode))))))))))

(ert-deftest pichat-plan-loop-chat-and-unattended-each-need-their-own-jobs ()
  (my/with-chat-chain
    (cl-labels ((runs () (length (pichat-job-records store 'runs))))
      ;; Chat mode refuses the unattended worker and the other way round.
      (refused (lambda () (chat-start "chat" worker)) "needs the global plan-worker-chat")
      (refused (lambda () (chat-start "unattended" chat-worker)) "runs only in chat mode")
      ;; A chat worker never starts outside a chat-driven chain (Jobs, Repeat).
      (refused (lambda ()
                 (pichat-job-executor-submit-options
                  executor (list :job-id chat-worker :input "plan: a; scope: One"
                                 :project (pichat-job-project repo))))
               "runs only in chat mode")
      (let ((my/plan-chat-mode-enabled nil))
        (refused (lambda () (chat-start nil chat-worker)) "not enabled"))
      (should (= 0 (runs)))
      ;; Without a mode the job decides; the approval names the mode.
      (let ((summary (lambda (job)
                       (pichat-tools-approval-summary
                        my/test-start-tool
                        (list :job_id job :input "plan: a; scope: One" :automatic :false)
                        session))))
        (should (string-prefix-p "Chat starts review" (funcall summary chat-worker)))
        (should (string-prefix-p "Unattended review" (funcall summary worker))))
      (let ((root (plist-get (json (pichat-tool/pichat_plan_start
                                    (list :job_id chat-worker :input "plan: a; scope: One"
                                          :automatic :false)))
                             :run_id)))
        (should (equal "chat" (plist-get (pichat-job-executor-chain-entry executor root) :plan-mode)))
        (should (equal "deferred" (plist-get (pichat-job-record store 'runs root) :followup)))))))

(ert-deftest pichat-plan-loop-chat-steps-refuse-what-the-chat-may-not-drive ()
  (dolist (case '(unattended missed rebound closed uncertain failed cancelled foreign rounds))
    (ert-info ((format "Case: %s" case))
      (my/with-chat-chain
        (let ((root (chat-start (and (eq case 'unattended) "unattended"))))
          (facts "DONE")
          (pcase case
            ('uncertain (pichat-test-chain-end executor root "uncertain"))
            ('failed (pichat-test-chain-end executor root "failed"))
            (_ (pichat-test-chain-end executor root "completed")))
          (unless (eq case 'unattended)
            (pichat-test-chain-answer (car sent) nil (and (eq case 'missed) "gone")))
          (pcase case
            ('rebound (cl-incf (pichat-session-process-generation session)))
            ('closed (kill-buffer buffer)))
          (pcase case
            ('unattended (refused (lambda () (to-review root)) "unattended"))
            ('missed (refused (lambda () (to-review root)) "not notified"))
            ((or 'rebound 'closed) (refused (lambda () (to-review root)) "starting chat"))
            ('uncertain (refused (lambda () (to-review root)) "uncertain"))
            ('failed (refused (lambda () (to-review root)) "ended as failed"))
            ('cancelled
             (let ((review (to-review root)))
               (pichat-job-executor-cancel executor review)
               (pichat-test-chain-answer (car sent))
               (refused (lambda () (to-worker review)) "ended as cancelled")
               (refused (lambda () (to-review root)) "not the latest")))
            ('foreign
             (let ((pichat-tools-calling-session nil))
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
            (should (= (if (eq case 'unattended) 2 1) (length (pichat-job-records store 'runs))))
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
