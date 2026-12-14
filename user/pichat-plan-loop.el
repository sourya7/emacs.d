;;; pichat-plan-loop.el --- Plan tasks for the plan-loop jobs -*- lexical-binding: t; -*-

;;; Commentary:

;; A PiChat Jobs task adapter for the plan-loop jobs, in any project: the
;; unattended pair (job files "plan-worker" and its after-run job
;; "plan-reviewer") and the chat pair ("plan-worker-chat" and
;; "plan-reviewer-chat").  A chat worker runs only in a chat-driven chain
;; (see `pichat-plan-control'), an unattended worker only outside one.
;; Each worker run works on one plan task, named in its run input as
;; "plan: <plan-id>; scope: <exact task heading>", in the plan's own jj
;; workspace.  The adapter checks the plan, the task and the workspace
;; binding with the plans helper and returns the task to Jobs, which
;; reserves the workspace for the run chain: worker, reviewer and the
;; corrections the reviewer asks for.  Runs on different plans overlap; a
;; second request for a task that already has a run gets that run.
;;
;; The adapter prepares an unbound plan's workspace with the helper's
;; `workspace create' (which reuses an existing binding) and never claims,
;; takes over, lands or removes anything: the worker claims and releases
;; the plan itself, following the plan-loop skill.  The run itself keeps
;; the job's directory, the repository checkout.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'seq)
(require 'subr-x)

(declare-function pichat-job-task-define "pichat-job-task" (name &rest properties))

(defgroup my/plan-loop nil
  "Plan tasks for the plan-loop jobs in PiChat Jobs."
  :group 'pichat)

(defcustom my/plan-loop-helper "~/.pi/agent/skills/plans/scripts/plans.py"
  "The plans helper script."
  :type 'file)

(defcustom my/plan-loop-python "python3"
  "Python interpreter that runs `my/plan-loop-helper'."
  :type 'string)

(defconst my/plan-loop--input-regexp
  (concat "\\`plan: *\\([a-z0-9]+\\(?:-[a-z0-9]+\\)*\\) *; *scope: *\\(.*?[^ ]\\)"
          "\\(?: *; *from: *\\([^ ;]+\\)\\)? *\\'")
  "First line of a plan-loop run input: plan, task heading and optional base.")

(defun my/plan-loop--helper (directory &rest arguments)
  "Run the plans helper with --json and ARGUMENTS in DIRECTORY.
Return its JSON output as a plist; JSON false and null are nil.
Signal `user-error' with the helper's message when it fails."
  (when (file-remote-p directory)
    (user-error "Plan tasks run only in local repositories, not %s" directory))
  (let ((default-directory (file-name-as-directory directory))
        (errors (make-temp-file "plan-loop-")))
    (unwind-protect
        (with-temp-buffer
          (let ((status (apply #'call-process my/plan-loop-python nil (list t errors) nil
                               (expand-file-name my/plan-loop-helper) "--json"
                               (delq nil arguments))))
            (unless (eql status 0)
              (user-error "Plans helper %s failed: %s" (string-join (delq nil arguments) " ")
                          (with-temp-buffer
                            (insert-file-contents errors)
                            (let ((text (string-trim (buffer-string))))
                              (if (string-empty-p text) (format "exit status %s" status)
                                (car (last (split-string text "\n" t))))))))
            (goto-char (point-min))
            (json-parse-buffer :object-type 'plist :array-type 'list
                               :null-object nil :false-object nil)))
      (delete-file errors))))

(defun my/plan-loop--parse (input)
  "Return (PLAN HEADING FROM CORRECTION) from run INPUT.
CORRECTION is non-nil when INPUT lists a reviewer's findings."
  (let ((line (car (split-string (or input "") "\n"))))
    (unless (string-match my/plan-loop--input-regexp (string-trim line))
      (user-error "Name the task as \"plan: <plan-id>; scope: <exact task heading>\""))
    (list (match-string 1 (string-trim line)) (match-string 2 (string-trim line))
          (match-string 3 (string-trim line))
          (string-match-p "^findings (round [0-9]+):" input))))

(defun my/plan-loop--label (plan heading)
  "Return a short label for HEADING of PLAN, at most 60 characters."
  (let ((short (if (string-match "\\`\\([^:]\\{1,24\\}\\):" heading)
                   (match-string 1 heading)
                 heading)))
    (truncate-string-to-width (concat plan " · " short) 60 nil nil "…")))

(defun my/plan-loop--status-hint (status)
  "Return the next safe action for a plan with STATUS that cannot run."
  (pcase status
    ("draft" "promote it to ready when it is actionable, then start it again")
    ("paused" "resume it first if you want it to run")
    (_ "it goes back to you")))

(defun my/plan-loop--check-plan (record plan heading correction)
  "Return the task HEADING of plan RECORD (PLAN), or signal why it cannot run.
CORRECTION allows a task that is already DONE: the worker marks it so
before its review asks for corrections."
  (let* ((status (plist-get record :status))
         (matches (seq-filter (lambda (task) (equal heading (plist-get task :title)))
                              (plist-get record :tasks)))
         (task (car matches)))
    (when (plist-get record :archived)
      (user-error "Plan %s is archived; it goes back to you" plan))
    (unless (member status '("active" "ready"))
      (user-error "Plan %s is %s; %s" plan status (my/plan-loop--status-hint status)))
    (when (cdr matches)
      (user-error "Plan %s has several tasks named %s; give them unique headings" plan heading))
    (unless task
      (user-error "Plan %s has no task \"%s\"; give its exact heading" plan heading))
    (when (or (string-prefix-p "Decide" heading) (equal (plist-get task :state) "BLOCKED"))
      (user-error "Task \"%s\" of plan %s is a decision or blocked; it goes back to you"
                  heading plan))
    (when (and (equal (plist-get task :state) "DONE") (not correction))
      (user-error "Task \"%s\" of plan %s is already DONE; choose the next task" heading plan))
    task))

(defun my/plan-loop--binding-problem (plan workspace)
  "Return why plan PLAN's WORKSPACE (from `workspace show') blocks work, or nil."
  (cond
   ((equal (plist-get workspace :state) "needs-attention")
    (format "Plan %s's workspace needs attention (%s); %s" plan
            (mapconcat (lambda (issue) (or (plist-get issue :message) (plist-get issue :code)))
                       (plist-get workspace :issues) "; ")
            (or (plist-get workspace :next_action) "check it with the plans skill")))
   ((not (member (plist-get workspace :state) '("bound" "claimed")))
    (format "Plan %s has no workspace binding; start the task again" plan))
   ((not (plist-get (plist-get workspace :local) :workspace_path))
    (format "Plan %s's workspace is not on this machine; check it with the plans skill" plan))))

(defvar my/plan-loop-advance nil
  "Root and binding of the reviewed chain during automatic submission.")

(declare-function my/plan-advance-recheck "pichat-plan-control" (record data))

(defun my/plan-loop-resolve (directory input &optional lookup)
  "Return the task of a plan-worker run in DIRECTORY with run INPUT.
LOOKUP checks the task key for duplicates and returns a linked run, if any.
INPUT starts with \"plan: <plan-id>; scope: <exact task heading>\" and an
optional \"; from: <revision>\" for a plan without workspace.  Check the
plan and the task with the plans helper, prepare the plan's workspace
when it has none, and return the task for PiChat Jobs."
  (pcase-let* ((`(,plan ,heading ,from ,findings) (my/plan-loop--parse input))
               (record (my/plan-loop--helper directory "show" plan))
               (workspace (my/plan-loop--helper directory "workspace" "show" plan))
               (project (plist-get workspace :project))
               (key (format "%s/%s/%s" project plan heading))
               (previous (and lookup (funcall lookup key)))
               (task (plist-get previous :task))
               (data (plist-get task :data))
               (correction (and findings (or (equal (plist-get task :role) "after-run")
                                             (plist-get data :correction)))))
    (my/plan-loop--check-plan record plan heading correction)
    (when (and findings (not correction))
      (user-error "Only a linked review can submit findings; start the task without them"))
    (when (and my/plan-loop-advance
               (not (equal (cdr my/plan-loop-advance)
                           (plist-get (plist-get workspace :binding) :binding_id))))
      (user-error "Workspace changed; inspect the plan before continuing"))
    (when (and (not previous) (equal (plist-get workspace :state) "unbound"))
      (setq workspace (apply #'my/plan-loop--helper directory "workspace" "create" plan
                             "--scope" heading (and from (list "--from" from)))))
    (when-let* ((problem (my/plan-loop--binding-problem plan workspace)))
      (user-error "%s" problem))
    (let ((binding (plist-get (plist-get workspace :binding) :binding_id))
          (path (plist-get (plist-get workspace :local) :workspace_path)))
      (when (and previous
                 (not (and (equal binding (plist-get data :binding))
                           (equal (file-name-as-directory path)
                                  (plist-get (plist-get previous :workspace) :root)))))
        (user-error "Workspace binding changed; check plan %s before starting again" plan))
      (list :key key :workspace path :label (my/plan-loop--label plan heading)
            :data (append (list :project project :plan plan :task heading :binding binding
                                :path path)
                          (and my/plan-loop-advance (list :advance-from (car my/plan-loop-advance)))
                          (and correction '(:correction "yes")))))))

(defun my/plan-loop-recheck (directory data)
  "Return why a queued plan-worker run in DIRECTORY must not start, or nil.
DATA is the task data from `my/plan-loop-resolve'.  The run starts only
with the same workspace binding (not one replaced meanwhile, even at the
same path), no attention issues, no live or unknown claim, and a plan
and task that can still run."
  (let* ((plan (plist-get data :plan))
         (workspace (my/plan-loop--helper directory "workspace" "show" plan))
         (claim (plist-get workspace :claim))
         (record (my/plan-loop--helper directory "show" plan)))
    (cond
     ((my/plan-loop--binding-problem plan workspace))
     ((not (and (equal (plist-get workspace :project) (plist-get data :project))
                (equal (plist-get (plist-get workspace :local) :workspace_path) (plist-get data :path))
                (equal (plist-get (plist-get workspace :binding) :binding_id) (plist-get data :binding))))
      (format "Plan %s's workspace binding changed after the run was queued; check it with the plans skill and start the task again"
              plan))
     ((and claim (plist-get claim :owner_alive))
      (format "Plan %s is claimed by %s (owner alive: %s); wait for it or check it with the plans skill"
              plan (plist-get claim :owner) (plist-get claim :owner_alive)))
     (t (condition-case err
            (progn (my/plan-loop--check-plan record plan (plist-get data :task)
                                            (plist-get data :correction))
                   (when (plist-get data :advance-from)
                     (my/plan-advance-recheck record data)))
          (user-error (error-message-string err)))))))

(defun my/plan-loop--next-task (summary tasks)
  "Return the heading plan SUMMARY's next action names, else the first open one.
TASKS are the plan's task headings; the first open one is the first
heading of the shallowest depth that is not DONE."
  (let ((next (plist-get summary :next_action))
        (depth (and tasks (apply #'min (mapcar (lambda (task) (plist-get task :depth)) tasks)))))
    (or (and next (plist-get (seq-find (lambda (task) (equal next (plist-get task :title))) tasks)
                             :title))
        (plist-get (seq-find (lambda (task) (and (eql depth (plist-get task :depth))
                                                 (not (equal "DONE" (plist-get task :state)))))
                             tasks)
                   :title))))

(defun my/plan-loop-read (directory)
  "Ask for a plan and one of its tasks in DIRECTORY's repository.
Return the run input \"plan: <plan-id>; scope: <task heading>\"."
  (let* ((plans (seq-sort-by (lambda (plan) (if (member (plist-get plan :status) '("active" "ready")) 0 1))
                             #'< (my/plan-loop--helper directory "list")))
         (plan (let ((completion-extra-properties
                      (list :annotation-function
                            (lambda (id)
                              (when-let* ((summary (seq-find (lambda (plan) (equal id (plist-get plan :id)))
                                                             plans)))
                                (format "  %s · %s" (plist-get summary :status)
                                        (plist-get summary :title)))))))
                 (completing-read "Plan: " (mapcar (lambda (plan) (plist-get plan :id)) plans)
                                  nil t)))
         (summary (seq-find (lambda (item) (equal plan (plist-get item :id))) plans))
         (tasks (plist-get (my/plan-loop--helper directory "show" plan) :tasks))
         (default (my/plan-loop--next-task summary tasks))
         (heading (let ((completion-extra-properties
                         (list :annotation-function
                               (lambda (title)
                                 (when-let* ((task (seq-find (lambda (task) (equal title (plist-get task :title)))
                                                             tasks)))
                                   (concat "  " (plist-get task :state)))))))
                    (completing-read (format-prompt "Task" default)
                                     (mapcar (lambda (task) (plist-get task :title))
                                             (append (seq-remove (lambda (task) (equal "DONE" (plist-get task :state))) tasks)
                                                     (seq-filter (lambda (task) (equal "DONE" (plist-get task :state))) tasks)))
                                     nil t nil nil default))))
    (format "plan: %s; scope: %s" plan heading)))

(defconst my/plan-loop-pairs
  '(("plan-worker" "plan-reviewer" "unattended")
    ("plan-worker-chat" "plan-reviewer-chat" "chat"))
  "Plan-loop job file IDs: (WORKER REVIEWER MODE).")

(defvar my/plan-loop-mode nil
  "Mode of the plan-loop start being submitted: \"chat\" or \"unattended\".
Bound by `pichat-plan-control' around `pichat_plan_start', automatic
advances and chat-driven corrections.  Any other start (Jobs, Repeat,
Continue work, a reviewer's correction request) is unattended.")

(defun my/plan-loop-job-mode (job)
  "Return the mode of saved plan-loop worker JOB, or nil for another job."
  (let ((identity (plist-get (plist-get job :source) :identity)))
    (and (vectorp identity) (= (length identity) 3)
         (nth 2 (assoc (aref identity 2) my/plan-loop-pairs)))))

(defun my/plan-loop-validate (worker reviewer)
  "Reject an incompatible WORKER and REVIEWER before preparing a workspace.
The worker must be one of `my/plan-loop-pairs', imported globally, with
its own reviewer as after-run job, and run in its mode (see
`my/plan-loop-mode')."
  (let* ((identity (plist-get (plist-get worker :source) :identity))
         (pair (and (vectorp identity) (= (length identity) 3)
                    (assoc (aref identity 2) my/plan-loop-pairs)))
         (mode (or my/plan-loop-mode "unattended"))
         (config (plist-get (plist-get reviewer :spec) :configuration))
         (tools (plist-get config :tools)))
    (unless (and pair (equal "global" (aref identity 0))
                 (equal (plist-get (plist-get reviewer :source) :identity)
                        (vector "global" (aref identity 1) (nth 1 pair)))
                 (plist-get config :portable)
                 (equal (plist-get (plist-get config :preset) :name) "plan-reviewer")
                 (equal (plist-get tools :builtins) ["read"])
                 (seq-empty-p (plist-get tools :mcp))
                 (seq-empty-p (plist-get tools :extensions))
                 (seq-contains-p (plist-get tools :emacs) "pichat_plan_review" #'equal)
                 (seq-contains-p (plist-get tools :emacs) "pichat_job_report_verdict" #'equal))
      (user-error "Reimport the global %s and then %s with current settings (plan-loop skill, references/install.md)"
                  (or (nth 1 pair) "plan-reviewer") (or (car pair) "plan-worker")))
    (unless (equal mode (nth 2 pair))
      (if (equal mode "chat")
          (user-error "Chat mode needs the global plan-worker-chat job, not %s; import plan-reviewer-chat and plan-worker-chat (plan-loop skill, references/install.md) and start that"
                      (car pair))
        (user-error "%s runs only in chat mode: start it from the orchestrator chat with pichat_plan_start and mode chat, or use plan-worker"
                    (car pair))))))

(with-eval-after-load 'pichat-job-task
  (pichat-job-task-define
   "plan-loop" :jobs (mapcar #'car my/plan-loop-pairs)
   :after-run (mapcar #'cadr my/plan-loop-pairs)
   :validate #'my/plan-loop-validate
   :lookup t :resolve #'my/plan-loop-resolve :recheck #'my/plan-loop-recheck :read #'my/plan-loop-read))

(provide 'pichat-plan-loop)
;;; pichat-plan-loop.el ends here
