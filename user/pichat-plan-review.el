;;; pichat-plan-review.el --- Read the change assigned to a reviewer -*- lexical-binding: t; -*-

;;; Commentary:
;; The running reviewer identifies one worker and one workspace.  No tool
;; parameter selects a checkout, plan, executable or revision.  A worker
;; report is evidence from that worker, not an independent test result.

;;; Code:

(require 'seq)
(require 'subr-x)
(defvar pichat-tools-calling-session)

(defvar my/plan-review-policy nil
  "Alist of trusted project roots and verification requirements.
Each value is a plist.  :checks lists required worker check names.
:independent requires an independent pass.  :test is an explicitly
approved function of the bound workspace directory returning t on success.
Configure only in personal Emacs settings, never from project files.")
(put 'my/plan-review-policy 'risky-local-variable t)

(defun my/plan-review-jj (path &rest args)
  "Read a bounded jj result in PATH with fixed ARGS, without snapshotting."
  (with-temp-buffer
    (let* ((default-directory (file-name-as-directory path))
           (deadline (+ (float-time) 10))
           (process (make-process :name "plan-review" :buffer (current-buffer)
                                  :command (append '("jj" "--ignore-working-copy" "--color=never"
                                                     "--no-pager") args)
                                  :connection-type 'pipe :coding 'utf-8-unix :noquery t
                                  :sentinel #'ignore)))
      (unwind-protect
          (progn
            (while (and (process-live-p process) (< (float-time) deadline)
                        (< (buffer-size) 131072))
              (accept-process-output process 0.05))
            (unless (and (eq (process-status process) 'exit)
                         (zerop (process-exit-status process)) (< (buffer-size) 131072))
              (user-error "STOP: jj failed or exceeded review limits"))
            (string-trim-right (buffer-string)))
        (when (process-live-p process) (delete-process process))))))

(defun my/plan-review-context ()
  "Check the calling reviewer against its worker and live workspace."
  (let* ((owner (pichat-jobs-executor t))
         (store (pichat-job-executor-store owner))
         (id (pichat-job-executor-session-run owner pichat-tools-calling-session))
         (run (and id (pichat-job-record store 'runs id)))
         (origin (plist-get (plist-get run :trigger) :origin-run))
         (worker (and origin (pichat-job-record store 'runs origin)))
         (data (my/plan-data run))
         (spec (plist-get run :spec))
         (project (plist-get spec :project))
         (root (plist-get project :root))
         (plan (plist-get data :plan))
         (path (plist-get data :path)))
    (unless (and data project (equal (plist-get run :state) "running")
                 (equal (plist-get (plist-get run :task) :role) "after-run")
                 (equal (plist-get (plist-get worker :task) :role) "work")
                 (equal data (my/plan-data worker))
                 (equal id (plist-get (plist-get worker :dispatch) :run-id))
                 (equal origin (plist-get (plist-get run :event) :run-id))
                 (equal project (plist-get (plist-get worker :spec) :project))
                 (equal root (plist-get spec :directory))
                 (equal project (pichat-job-project root))
                 (string-match-p "\\`[a-z0-9][a-z0-9-]*\\'" plan)
                 (equal (plist-get run :workspace) (plist-get worker :workspace))
                 (equal (plist-get run :workspace)
                        (pichat-job-workspace-key (pichat-job-workspace-identity path))))
      (user-error "Not the assigned plan reviewer; reimport the global jobs"))
    (let* ((workspace (my/plan-loop--helper root "workspace" "show" plan))
           (binding (plist-get workspace :binding))
           (last (car (last (plist-get binding :changes))))
           (change (plist-get last :change_id)))
      (unless (and (equal "bound" (plist-get workspace :state))
                   (equal (plist-get workspace :project) (plist-get data :project))
                   (equal (plist-get workspace :plan_id) plan)
                   (equal (plist-get binding :binding_id) (plist-get data :binding))
                   (equal (plist-get (plist-get workspace :local) :workspace_path) path)
                   (equal (plist-get last :scope) (plist-get data :task))
                   (string-match-p "\\`[k-z]\\{32\\}\\'" change))
        (user-error "STOP: workspace binding or reviewed task changed"))
      (let ((commit (my/plan-review-jj path "log" "--no-graph" "-r"
                                       (format "@ & change_id(%s)" change) "-T" "commit_id")))
        (unless (string-match-p "\\`[0-9a-f]\\{40\\}\\'" commit)
          (user-error "STOP: assigned change is no longer current"))
        (list :root root :plan plan :workspace workspace :path path :commit commit
              :worker worker :reviewer id :policy (cdr (assoc root my/plan-review-policy)))))))

(defun my/plan-review-verification (context)
  "Summarize recorded worker checks for CONTEXT, failing closed."
  (let* ((worker (plist-get context :worker))
         (answer (pichat-jobs-run-answer (plist-get worker :id)))
         (lines (seq-filter (lambda (s) (string-prefix-p "Verification: " s))
                            (split-string (or answer "") "\n")))
         (report (and (= 1 (length lines))
                      (ignore-errors (json-parse-string (substring (car lines) 14)
                                                       :object-type 'plist))))
         (checks (plist-get report :checks))
         (policy (plist-get context :policy))
         (passed (and (equal (plist-get worker :result) "completed")
                      (equal (plist-get context :commit) (plist-get report :commit))
                      (vectorp checks) (> (length checks) 0)
                      (seq-every-p (lambda (check)
                                     (and (eq t (plist-get check :passed))
                                          (pichat-job-task-text-p (plist-get check :name) 200)
                                          (pichat-job-task-text-p (plist-get check :result) 2048))) checks)
                      (seq-every-p (lambda (name)
                                     (seq-some (lambda (c) (equal name (plist-get c :name))) checks))
                                   (plist-get policy :checks)))))
    (list :source "Recorded worker verification, not independent"
          :commit (plist-get context :commit) :checks checks :passed (if passed t :false)
          :independent_required (if (plist-get policy :independent) t :false)
          :independent_available (if (functionp (plist-get policy :test)) t :false))))

(defun my/plan-review-accept (worker)
  "Require current evidence for WORKER before accepting its change."
  (let* ((context (my/plan-review-context))
         (policy (plist-get context :policy))
         (test (plist-get policy :test)))
    (unless (and (equal worker (plist-get (plist-get context :worker) :id))
                 (eq t (plist-get (my/plan-review-verification context) :passed)))
      (user-error "STOP: missing, failed or stale worker verification"))
    (when (plist-get policy :independent)
      (unless (and (functionp test)
                   (let ((default-directory (file-name-as-directory (plist-get context :path))))
                     (eq t (funcall test default-directory))))
        (user-error "STOP: required independent verification unavailable or failed")))
    (unless (equal context (my/plan-review-context))
      (user-error "STOP: revision or assignment changed during verification"))))

(defun my/plan-review-read (params)
  "Read the assigned review section requested by PARAMS."
  (pichat-tools-check-params params '(:section) '(:section))
  (let* ((context (my/plan-review-context)) (commit (plist-get context :commit))
         (path (plist-get context :path)))
    (pichat-tools-json
     (list :commit commit :content
           (pcase (plist-get params :section)
             ("workspace"
              (let* ((workspace (plist-get context :workspace))
                     (binding (plist-get workspace :binding)))
                (list :project (plist-get workspace :project) :plan (plist-get context :plan)
                      :workspace_path path :binding_id (plist-get binding :binding_id)
                      :change (car (last (plist-get binding :changes))))))
             ("plan" (plist-get (my/plan-loop--helper (plist-get context :root) "show"
                                                      (plist-get context :plan)) :org))
             ("log" (my/plan-review-jj path "log" "--no-graph" "-r" commit))
             ("diff" (my/plan-review-jj path "diff" "--git" "-r" commit))
             ("verification" (my/plan-review-verification context))
             (_ (user-error "Unknown review section")))))))

(with-eval-after-load 'pichat-job-tools
  (pichat-define-tool pichat_plan_review
      (:group "Plans" :description "Read only the assigned plan, workspace, log, diff or recorded worker verification."
       :parameters (:type "object" :additionalProperties :json-false
                    :properties (:section (:type "string" :enum ["plan" "workspace" "log" "diff" "verification"]))
                    :required ["section"]))
    (my/plan-review-read params)))

(provide 'pichat-plan-review)
;;; pichat-plan-review.el ends here
