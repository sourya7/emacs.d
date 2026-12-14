;;; pichat-plan-control.el --- Reviewed plan continuation -*- lexical-binding: t; -*-

;;; Commentary:
;; Only an individually approved start grants continuation.  The grant lives
;; on the executor's starting-chat entry, never in a prompt or on disk.
;; A successful advance consumes it and hands it to the next chain.

;;; Code:

(require 'cl-lib)
(require 'seq)
(defvar my/plan-loop-advance)
(defvar pichat-tools-calling-session)

;; The personal modules can load before Elpaca puts PiChat on load-path.
(eval-when-compile
  (when (bound-and-true-p byte-compile-current-file)
    (require 'pichat-job-tools)
    (require 'pichat-jobs)))

(defun my/plan-data (run)
  "Return RUN's plan-loop task data, if any."
  (let ((task (plist-get run :task)))
    (and (equal (plist-get task :adapter) "plan-loop") (plist-get task :data))))

(defun my/plan-verdict (params)
  "Report the calling reviewer's verdict from PARAMS."
  (let ((keys '(:worker_run_id :plan_id :scope :round :verdict)))
    (pichat-tools-check-params params keys keys))
  (let* ((owner (pichat-jobs-executor t))
         (store (pichat-job-executor-store owner))
         (id (pichat-job-executor-session-run owner pichat-tools-calling-session))
         (data (and id (my/plan-data (pichat-job-record store 'runs id)))))
    (unless (and data (equal (plist-get data :plan) (plist-get params :plan_id))
                 (equal (plist-get data :task) (plist-get params :scope)))
      (user-error "Not reviewing this plan and task"))
    (when (equal (plist-get params :verdict) "ACCEPT")
      (my/plan-review-accept (plist-get params :worker_run_id)))
    (pichat-job-report-verdict store id (plist-get params :worker_run_id)
                               (plist-get params :round) (plist-get params :verdict))
    (pichat-job-executor-notify-changed owner)
    (pichat-tools-json (list :reviewer_run_id id :reported t))))

(defun my/plan-same-p (a b)
  "Return non-nil for data A and B of the same project and plan."
  (and a b (equal (plist-get a :project) (plist-get b :project))
       (equal (plist-get a :plan) (plist-get b :plan))))

(defun my/plan-valid-history-p (members data)
  "Check MEMBERS for a single uninterrupted review loop on DATA.
Allow a pending final step but never infer a verdict from a restart."
  (let (previous)
    (cl-loop for (run . more) on members for i from 0
             for work = (cl-evenp i)
             for current = (my/plan-data run)
             for trigger = (plist-get run :trigger)
             always
             (and (equal (plist-get run :workspace) (plist-get (car members) :workspace))
                  (my/plan-same-p data current)
                  (equal (plist-get data :binding) (plist-get current :binding))
                  (equal (plist-get data :task) (plist-get current :task))
                  (equal (plist-get (plist-get run :task) :role) (if work "work" "after-run"))
                  (or (not previous)
                      (equal (plist-get previous :id)
                             (plist-get trigger (if work :requested-by :origin-run))))
                  (if (equal (plist-get run :state) "finished")
                      (and (equal (plist-get run :result) "completed")
                           (if work more
                             (equal (my/plan-verdict-of run) (if more "CHANGES" "ACCEPT"))))
                    (and (not (equal (plist-get run :state) "uncertain"))
                         (or (not more) (and (not work) (not (cddr more))
                                             (equal (plist-get (car more) :state) "queued")))))
                  (setq previous run)))))

(defun my/plan-verdict-of (run)
  "Read RUN's settled verdict, excluding historical copies."
  (and (plist-get (plist-get run :trigger) :origin-run) (pichat-job-verdict run)))

(defun my/plan-status (owner chain)
  "Describe CHAIN in OWNER for both the chat and the chain report."
  (let* ((root (plist-get chain :root))
         (entry (pichat-job-executor-chain-entry owner root))
         (address (plist-get entry :chat))
         (members (append (plist-get chain :members) nil))
         (ids (mapcar (lambda (run) (plist-get run :id)) members))
         (data (my/plan-data (car members)))
         (last (car (last members)))
         (review (seq-find (lambda (run) (equal "after-run" (plist-get (plist-get run :task) :role)))
                           (reverse members)))
         (delivery (plist-get entry :delivery))
         (finished (equal "finished" (plist-get last :state)))
         (auto (and (plist-get entry :plan-auto) address
                    (not (pichat-job-conversation-address-lost address))
                    (my/plan-valid-history-p members data)
                    (not (equal (plist-get delivery :state) "not-notified"))
                    (not (seq-some
                          (lambda (run)
                            (and (my/plan-same-p data (my/plan-data run))
                                 (not (member (plist-get run :id) ids))))
                          (cdr (seq-drop-while
                                (lambda (run) (not (equal root (plist-get run :id))))
                                (append (pichat-job-records (pichat-job-executor-store owner) 'runs) nil))))))))
    (unless data (user-error "Not a plan-loop chain"))
    (list :chain_root root :plan_id (plist-get data :plan) :scope (plist-get data :task)
          :workspace (plist-get data :path) :latest_run (plist-get last :id)
          :state (plist-get last :state) :result (or (plist-get last :result) :null)
          :reviewer_run_id (or (plist-get review :id) :null)
          :verdict (or (my/plan-verdict-of review) :null)
          :notification (or (pichat-job-executor-chain-delivery-text entry) :null)
          :automatic (if auto t :false)
          :can_advance (if (and auto finished (eq last review)
                                (equal ids (plist-get delivery :finish))
                                (member (plist-get delivery :state) '("sent" "queued"))
                                (eq pichat-tools-calling-session (plist-get address :session)))
                           t :false))))

(defun my/plan-stop (owner root)
  "Revoke continuation of ROOT in OWNER without cancelling any run."
  (let ((entry (pichat-job-executor-chain-entry owner root)))
    (unless (plist-get entry :plan-auto)
      (user-error "No continuation here; check the current chain"))
    (setf (plist-get entry :plan-auto) nil)
    (pichat-job-executor-notify-changed owner)
    (message "Stopped automatic continuation; this task and its review can finish")))

(defun my/plan-report (owner chain)
  "Insert plan details and controls for OWNER's CHAIN."
  (when-let* ((run (aref (plist-get chain :members) 0))
              (data (my/plan-data run))
              (status (my/plan-status owner chain))
              (root (plist-get status :chain_root))
              (plan (plist-get data :plan))
              (directory (plist-get (plist-get run :spec) :directory)))
    (insert "Task: ")
    (insert-text-button plan 'follow-link t 'action
                        (lambda (_)
                          (find-file (plist-get (my/plan-loop--helper directory "show" plan) :path))))
    (insert " · " (plist-get data :task) "\n")
    (insert-text-button "Workspace" 'follow-link t 'action (lambda (_) (dired (plist-get data :path))))
    (insert " · Review: " (if (eq :null (plist-get status :verdict))
                             "not reported" (plist-get status :verdict)))
    (when (stringp (plist-get status :reviewer_run_id))
      (insert " · " (plist-get status :reviewer_run_id)))
    (insert "\n")
    (if (eq t (plist-get status :automatic))
        (progn (insert "Next task: automatic after ACCEPT and checks\n")
               (insert-text-button "Stop after this task" 'follow-link t 'action
                                   (lambda (_) (my/plan-stop owner root))))
      (insert "Next task: manual. Check the review before continuing."))
    (insert "\n\n")))

(defun my/plan-submit (owner job input auto &optional guard)
  "Start JOB with INPUT in OWNER, granting AUTO only after GUARD."
  (let ((chat pichat-tools-calling-session))
    (unless (and chat (not (pichat-job-executor-session-run owner chat))
                 (equal "plan-loop" (pichat-job-task-adapter
                                     (pichat-job-record (pichat-job-executor-store owner) 'jobs job) "work")))
      (user-error "Start a plan worker from a chat"))
    (pichat-job-tools-run-now
     (list :job_id job :input input)
     (lambda (options)
       (unless (my/plan-data options) (user-error "Missing plan adapter"))
       (when guard (funcall guard (my/plan-data options))))
     (lambda (entry)
       (nconc entry (list :plan-auto auto))
       (when my/plan-loop-advance
         (let ((prior (pichat-job-executor-chain-entry owner (car my/plan-loop-advance))))
           (nconc prior (list :plan-successor (plist-get entry :root)))))))))

(defun my/plan-next (record data)
  "Return the open phase after DATA in RECORD, or signal a stop."
  (let* ((tasks (plist-get record :tasks))
         (depth (apply #'min (mapcar (lambda (task) (plist-get task :depth)) tasks)))
         (phases (seq-filter (lambda (task) (eql depth (plist-get task :depth))) tasks))
         (done (seq-take-while (lambda (task) (equal "DONE" (plist-get task :state))) phases))
         (next (nth (length done) phases))
         (heading (plist-get next :title)))
    (unless (and (equal (plist-get (car (last done)) :title) (plist-get data :task))
                 (equal "TODO" (plist-get next :state))
                 (not (seq-some (lambda (task) (equal "IN-PROGRESS" (plist-get task :state))) tasks)))
      (user-error "No unstarted next phase after this review; check the plan"))
    (my/plan-loop--check-plan record (plist-get data :plan) heading nil)
    (dolist (child (seq-take-while (lambda (task) (> (plist-get task :depth) depth))
                                  (cdr (memq next tasks))))
      (unless (equal "DONE" (plist-get child :state))
        (my/plan-loop--check-plan record (plist-get data :plan) (plist-get child :title) nil)))
    heading))

(defun my/plan-advance-recheck (record data)
  "Recheck the chat and next task in RECORD for queued automatic DATA."
  (let* ((owner (pichat-jobs-executor))
         (root (plist-get data :advance-from))
         (prior (pichat-job-executor-chain-entry owner root))
         (next (plist-get prior :plan-successor))
         (address (plist-get prior :chat))
         (store (pichat-job-executor-store owner)))
    (unless (and next address (not (pichat-job-conversation-address-lost address))
                 (equal data (my/plan-data (pichat-job-record store 'runs next)))
                 (equal (plist-get data :task)
                        (my/plan-next record (my/plan-data (pichat-job-record store 'runs root)))))
      "Starting chat or next task changed; inspect the plan and start manually")))

(defun my/plan-advance (owner id)
  "Advance OWNER's accepted chain containing ID at most once."
  (let* ((store (pichat-job-executor-store owner))
         (chain (pichat-job-chain store id))
         (first (aref (plist-get chain :members) 0))
         (entry (pichat-job-executor-chain-entry owner (plist-get chain :root)))
         (data (my/plan-data first))
         (plan (plist-get data :plan))
         (directory (plist-get (plist-get first :spec) :directory))
         (status (my/plan-status owner chain)))
    (unless (eq t (plist-get status :can_advance))
      (user-error "No automatic continuation for this chat and chain"))
    (unwind-protect
        (let* ((record (my/plan-loop--helper directory "show" plan))
               (heading (my/plan-next record data))
               (my/plan-loop-advance (cons (plist-get chain :root) (plist-get data :binding)))
               (candidate (list :project (plist-get data :project) :plan plan :task heading
                                :path (plist-get data :path) :binding (plist-get data :binding))))
          (when-let* ((reason (my/plan-loop-recheck directory candidate)))
            (user-error "%s" reason))
          (my/plan-submit
           owner (plist-get first :job-id) (format "plan: %s; scope: %s" plan heading) t
           (lambda (resolved)
             (unless (and (my/plan-same-p data resolved)
                          (equal heading (plist-get resolved :task))
                          (equal (plist-get data :path) (plist-get resolved :path))
                          (equal (plist-get data :binding) (plist-get resolved :binding))
                          (equal status (my/plan-status owner (pichat-job-chain store id))))
               (user-error "Plan or continuation changed; check the chain"))
             (my/plan-loop--helper
              directory "next" plan heading "--note"
              (format "Accepted %s (reviewer run %s)" (plist-get data :task)
                      (plist-get status :reviewer_run_id)))
             (my/plan-loop--helper directory "check" plan)
             (unless (equal status (my/plan-status owner (pichat-job-chain store id)))
               (user-error "Continuation stopped before enqueue"))
             (setf (plist-get entry :plan-auto) nil))))
      (setf (plist-get entry :plan-auto) nil)
      (pichat-job-executor-notify-changed owner))))

(with-eval-after-load 'pichat-jobs
  (add-hook 'pichat-jobs-chain-report-functions #'my/plan-report))

(with-eval-after-load 'pichat-job-tools
  (pichat-define-tool pichat_job_report_verdict
      (:group "Plans" :mutating t :description "Report this plan review's verdict once before answering."
       :parameters (:type "object" :additionalProperties :json-false
                    :properties (:worker_run_id (:type "string") :plan_id (:type "string")
                                 :scope (:type "string") :round (:type "integer")
                                 :verdict (:type "string" :enum ["ACCEPT" "CHANGES" "STOP"]))
                    :required ["worker_run_id" "plan_id" "scope" "round" "verdict"]))
    (require 'pichat-jobs)
    (my/plan-verdict params))
  (pichat-define-tool pichat_plan_start
      (:group "Plans" :mutating once :description "Ask to start a plan task, optionally continuing after ACCEPT."
       :approval-summary (lambda (params)
                           (concat (if (eq t (plist-get params :automatic))
                                       "Continue after each ACCEPT · " "One task only · ")
                                   (pichat-job-tools-run-now-summary
                                    (list :job_id (plist-get params :job_id)
                                          :input (plist-get params :input)))))
       :parameters (:type "object" :additionalProperties :json-false
                    :properties (:job_id (:type "string") :input (:type "string") :automatic (:type "boolean"))
                    :required ["job_id" "input" "automatic"]))
    (require 'pichat-jobs)
    (pichat-tools-check-params params '(:job_id :input :automatic) '(:job_id :input :automatic))
    (my/plan-submit (pichat-jobs-executor t) (plist-get params :job_id) (plist-get params :input)
                    (eq t (pichat-tools-boolean-param params :automatic))))
  (pichat-define-tool pichat_plan_chain
      (:group "Plans" :description "Inspect the whole plan chain of a run, including continuation and verdict."
       :parameters (:type "object" :properties (:run_id (:type "string")) :required ["run_id"]))
    (require 'pichat-jobs)
    (let ((owner (pichat-jobs-executor t)))
      (pichat-tools-json (my/plan-status owner (pichat-job-chain (pichat-job-executor-store owner)
                                                                 (plist-get params :run_id))))))
  (pichat-define-tool pichat_plan_continue
      (:group "Plans" :mutating t :description "Stop after this task or advance an approved chain after ACCEPT."
       :parameters (:type "object" :additionalProperties :json-false
                    :properties (:run_id (:type "string") :action (:type "string" :enum ["stop" "advance"]))
                    :required ["run_id" "action"]))
    (require 'pichat-jobs)
    (pichat-tools-check-params params '(:run_id :action) '(:run_id :action))
    (let* ((owner (pichat-jobs-executor t))
           (id (pichat-tools-id-param params :run_id "a job run ID"))
           (root (plist-get (pichat-job-chain (pichat-job-executor-store owner) id) :root))
           (chat (plist-get (pichat-job-executor-chain-entry owner root) :chat)))
      (unless (and chat (eq pichat-tools-calling-session (plist-get chat :session))
                   (not (pichat-job-conversation-address-lost chat)))
        (user-error "Only the starting chat can control this chain"))
      (pcase (plist-get params :action)
        ("advance" (my/plan-advance owner id))
        ("stop" (my/plan-stop owner root)
         "Automatic continuation stopped")
        (_ (user-error "Choose stop or advance"))))))

(provide 'pichat-plan-control)
;;; pichat-plan-control.el ends here
