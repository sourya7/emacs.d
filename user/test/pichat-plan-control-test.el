;;; pichat-plan-control-test.el --- Plan review tests -*- lexical-binding: t; -*-

;; Load after pichat-plan-loop-test.el and pichat-plan-control.el.
(require 'pichat-test-job-tools)
(require 'pichat-plan-control)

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
              (reviewer (pichat-job-save store (pichat-test-job--workspace-spec repo 'default "Review")
                                         nil (pichat-test-job--authored repo "plan-reviewer")))
              (worker (pichat-job-save store (append (list :after-job-id reviewer :input "Task")
                                                     (pichat-test-job--workspace-spec repo 'default))
                                       nil (pichat-test-job--authored repo "plan-worker")))
              (pichat-tools-calling-session session)
              (pichat-jobs-max-notified-runs 10)
              (pichat-jobs-max-concurrency 9))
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
                (cl-letf (((symbol-function 'pichat-job-executor-session-run)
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
         executor (list :job-id worker :requested-by rb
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

(provide 'pichat-plan-control-test)
