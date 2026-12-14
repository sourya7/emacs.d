;;; pichat-plan-loop-test.el --- Plan-loop task adapter tests -*- lexical-binding: t; -*-

;; emacs -Q --batch -L pichat -L pichat/test -l user/pichat-plan-loop.el \
;;   -l user/test/pichat-plan-loop-test.el \
;;   --eval '(ert-run-tests-batch-and-exit "^pichat-plan-loop-")'
;;
;; A fake plans helper answers from JSON files; nothing touches real plans,
;; workspaces or jobs.

(require 'ert)
(require 'pichat-plan-loop)
(require 'pichat-test-job-core)

(defun pichat-plan-loop-test--write (name value)
  "Write VALUE as the fake helper's answer to operation NAME."
  (with-temp-file name
    (insert (json-serialize value :null-object :null :false-object :false))))

(defun pichat-plan-loop-test--plan (&rest changes)
  "Return a plan record for \"my-plan\" with CHANGES applied."
  (let ((record (list :id "my-plan" :title "My plan" :status "active" :archived :false
                      :next_action "Phase 2: Tidy the parser"
                      :tasks (vector (list :depth 2 :state "DONE" :title "Phase 1: Read the parser")
                                     (list :depth 2 :state "TODO" :title "Phase 2: Tidy the parser")
                                     (list :depth 3 :state "TODO" :title "Rename helpers")
                                     (list :depth 2 :state "TODO" :title "Decide the next format")
                                     (list :depth 2 :state "BLOCKED" :title "Phase 3: Ship it")))))
    (while changes
      (setq record (plist-put record (pop changes) (pop changes))))
    record))

(defun pichat-plan-loop-test--workspace (&rest changes)
  "Return a bound `workspace show' answer for \"my-plan\" with CHANGES applied."
  (let ((value (list :project "my-project" :plan_id "my-plan" :state "bound"
                     :binding (list :binding_id "binding-1")
                     :local (list :workspace_path "/work/my-plan/")
                     :claim :null :issues [] :next_action "run workspace claim")))
    (while changes
      (setq value (plist-put value (pop changes) (pop changes))))
    value))

(defmacro pichat-plan-loop-test--with-helper (&rest body)
  "Run BODY in a directory whose fake plans helper answers from files.
The helper logs its arguments, one per line, to the file \"argv\"."
  (declare (indent 0))
  `(let* ((directory (file-name-as-directory (make-temp-file "plan-loop-test-" t)))
          (default-directory directory)
          (my/plan-loop-python "sh")
          (my/plan-loop-helper (expand-file-name "fake-plans" directory)))
     (unwind-protect
         (progn
           (with-temp-file my/plan-loop-helper
             (insert "printf '%s\\n' \"$@\" >> argv\n"
                     "[ \"$1\" = --json ] && shift\n"
                     "case \"$1\" in workspace) op=\"workspace-$2\";; *) op=\"$1\";; esac\n"
                     "[ ! -f \"$op.err\" ] || cat \"$op.err\" >&2\n"
                     "[ ! -f \"$op.exit\" ] || exit \"$(cat \"$op.exit\")\"\n"
                     "cat \"$op.json\"\n"))
           (pichat-plan-loop-test--write "show.json" (pichat-plan-loop-test--plan))
           (pichat-plan-loop-test--write "workspace-show.json" (pichat-plan-loop-test--workspace))
           ,@body)
       (delete-directory directory t))))

(defun pichat-plan-loop-test--argv ()
  "Return the fake helper's logged arguments and forget them."
  (prog1 (with-temp-buffer
           (when (file-exists-p "argv") (insert-file-contents "argv"))
           (split-string (buffer-string) "\n" t))
    (when (file-exists-p "argv") (delete-file "argv"))))

(defun pichat-plan-loop-test--refused (input pattern)
  "Assert that resolving INPUT is refused with a message matching PATTERN."
  (let ((err (should-error (my/plan-loop-resolve default-directory input) :type 'user-error)))
    (ert-info ((cadr err))
      (should (string-match-p pattern (cadr err))))))

(ert-deftest pichat-plan-loop-resolves-a-task-of-a-bound-plan-with-the-helper ()
  (pichat-plan-loop-test--with-helper
    (should (equal (my/plan-loop-resolve default-directory
                                         "plan: my-plan; scope: Phase 2: Tidy the parser")
                   '(:key "my-project/my-plan/Phase 2: Tidy the parser"
                     :workspace "/work/my-plan/"
                     :label "my-plan · Phase 2"
                     :data (:project "my-project" :plan "my-plan"
                            :task "Phase 2: Tidy the parser" :binding "binding-1"
                            :path "/work/my-plan/"))))
    ;; Read only: show and workspace show, never create or claim.
    (should (equal (pichat-plan-loop-test--argv)
                   '("--json" "show" "my-plan" "--json" "workspace" "show" "my-plan")))
    ;; A sub-task and the reviewer's canonical input with findings.
    (should (equal "my-plan · Rename helpers"
                   (plist-get (my/plan-loop-resolve default-directory
                                                    "plan: my-plan; scope: Rename helpers")
                              :label)))
    (pichat-plan-loop-test--write
     "show.json" (pichat-plan-loop-test--plan
                  :tasks (vector (list :depth 2 :state "DONE" :title "Phase 2: Tidy the parser"))))
    (pichat-plan-loop-test--refused
     "plan: my-plan; scope: Phase 2: Tidy the parser\nfindings (round 1):\n1. Fix it"
     "already DONE")))

(ert-deftest pichat-plan-loop-jobs-checks-duplicates-corrections-and-retries ()
  (let ((adapters pichat-job-task-adapters))
    (pichat-test-job--with-tasks
      (pichat-plan-loop-test--with-helper
        (let* ((pichat-job-task-adapters adapters)
               (default-directory repo)
               (input "plan: my-plan; scope: Phase 2: Tidy the parser")
               (fix (concat input "\nfindings (round 1):\n1. Fix it"))
               (job (pichat-job-record store 'jobs worker))
               (bound (pichat-plan-loop-test--workspace :local (list :workspace_path w1)))
               (changed (list (pichat-plan-loop-test--workspace :state "unbound")
                              (plist-put (copy-tree bound) :binding '(:binding_id "new"))))
               (done '(:state "DONE" :title "Phase 2: Tidy the parser")))
          (cl-flet ((resolve (text &optional caller origin)
                      (pichat-job-resolve-task store job text origin caller)))
            (pichat-plan-loop-test--write "workspace-show.json" bound)
            (pichat-plan-loop-test--write "show.json" (pichat-plan-loop-test--plan))
            (let* ((first (pichat-test-job--on-task store worker input (resolve input)))
                   (run (pichat-job-record store 'runs first)))
              (dolist (tasks (list (vector done)
                                   [(:state "TODO" :title "Phase 2: Tidy the parser")
                                    (:state "TODO" :title "Phase 2: Tidy the parser")]
                                   [(:state "BLOCKED" :title "Phase 2: Tidy the parser")]))
                (pichat-plan-loop-test--write "show.json" (pichat-plan-loop-test--plan :tasks tasks))
                (should (pichat-job-task-recheck run)))
              (pichat-plan-loop-test--write "show.json" (pichat-plan-loop-test--plan))
              (should-not (pichat-job-task-recheck run))
              (pichat-job-claim store first 9)
              (pichat-plan-loop-test--write "show.json" (pichat-plan-loop-test--plan :tasks (vector done)))
              (pichat-test-job--stop store first)
              (let ((review (pichat-test-job--after-run store first)))
                (pichat-job-claim store review 9)
                (should (equal review (nth 2 (should-error (resolve input) :type 'pichat-job-duplicate))))
                (dolist (ws changed)
                  (pichat-plan-loop-test--write "workspace-show.json" ws)
                  (should-error (resolve fix review) :type 'user-error))
                (pichat-plan-loop-test--write "workspace-show.json" bound)
                (let ((id (pichat-test-job--on-task store worker fix (resolve fix review)
                                                    :requested-by review)))
                  (pichat-test-job--stop store review "cancelled")
                  (should-not (pichat-job-task-recheck (pichat-job-record store 'runs id)))
                  (pichat-job-claim store id 9)
                  (pichat-test-job--stop store id)
                  (let ((last (pichat-test-job--after-run store id)))
                    (pichat-job-claim store last 9)
                    (pichat-test-job--stop store last "cancelled"))
                  (should-error (resolve fix) :type 'user-error)
                  (should-error (resolve fix review) :type 'pichat-job-error)
                  (let ((origin (pichat-job-record store 'runs id)))
                    (should (resolve fix nil origin))
                    (dolist (ws changed)
                      (pichat-plan-loop-test--write "workspace-show.json" ws)
                      (should-error (resolve fix nil origin) :type 'user-error)))
                  (should-not (member "create" (pichat-plan-loop-test--argv))))))))))))

(ert-deftest pichat-plan-loop-prepares-an-unbound-plan-before-it-is-reserved ()
  (pichat-plan-loop-test--with-helper
    (pichat-plan-loop-test--write "workspace-show.json"
                                  (pichat-plan-loop-test--workspace :state "unbound" :binding :null
                                                                    :local :null))
    (pichat-plan-loop-test--write "workspace-create.json"
                                  (pichat-plan-loop-test--workspace :binding '(:binding_id "new")))
    (should (equal "new" (plist-get (plist-get (my/plan-loop-resolve
                                                default-directory
                                                "plan: my-plan; scope: Phase 2: Tidy the parser; from: dev")
                                               :data)
                                    :binding)))
    (should (equal (pichat-plan-loop-test--argv)
                   '("--json" "show" "my-plan" "--json" "workspace" "show" "my-plan"
                     "--json" "workspace" "create" "my-plan" "--scope" "Phase 2: Tidy the parser"
                     "--from" "dev")))))

(ert-deftest pichat-plan-loop-refuses-what-cannot-run-with-the-next-safe-action ()
  (pichat-plan-loop-test--with-helper
    ;; Free text is the worker's business; a task needs exact names.
    (pichat-plan-loop-test--refused "my-plan phase 2" "plan: <plan-id>; scope:")
    (pichat-plan-loop-test--refused "plan: My Plan; scope: Phase 2" "plan: <plan-id>; scope:")
    (pichat-plan-loop-test--refused "plan: my-plan; scope: Phase 9" "no task \"Phase 9\"")
    (pichat-plan-loop-test--refused "plan: my-plan; scope: Phase 1: Read the parser"
                                    "already DONE; choose the next task")
    (pichat-plan-loop-test--refused "plan: my-plan; scope: Decide the next format"
                                    "decision or blocked; it goes back to you")
    (pichat-plan-loop-test--refused "plan: my-plan; scope: Phase 3: Ship it"
                                    "decision or blocked")
    (dolist (case '(("draft" . "promote it to ready") ("paused" . "resume it first")
                    ("done" . "it goes back to you")))
      (pichat-plan-loop-test--write "show.json" (pichat-plan-loop-test--plan :status (car case)))
      (pichat-plan-loop-test--refused "plan: my-plan; scope: Phase 2: Tidy the parser"
                                      (concat "is " (car case) "; " (cdr case))))
    (pichat-plan-loop-test--write "show.json" (pichat-plan-loop-test--plan))
    (pichat-plan-loop-test--write
     "workspace-show.json"
     (pichat-plan-loop-test--workspace
      :state "needs-attention"
      :issues (vector '(:code "change-divergent" :severity "error" :message "Change abc is divergent"))
      :next_action "ask the user to resolve the divergence"))
    (pichat-plan-loop-test--refused "plan: my-plan; scope: Phase 2: Tidy the parser"
                                    "needs attention (Change abc is divergent); ask the user")
    ;; Nothing was created for a refused task.
    (should-not (member "create" (pichat-plan-loop-test--argv)))
    ;; Helper failures say what failed.
    (with-temp-file "show.exit" (insert "1"))
    (with-temp-file "show.err" (insert "Traceback\nUnknown plan: my-plan\n"))
    (pichat-plan-loop-test--refused "plan: my-plan; scope: Phase 2: Tidy the parser"
                                    "show my-plan failed: Unknown plan: my-plan")))

(ert-deftest pichat-plan-loop-recheck-refuses-a-changed-binding-claim-or-plan ()
  (pichat-plan-loop-test--with-helper
    (let ((data '(:project "my-project" :plan "my-plan" :task "Phase 2: Tidy the parser"
                  :binding "binding-1" :path "/work/my-plan/")))
      (should-not (my/plan-loop-recheck default-directory data))
      ;; A dead worker's claim is the next worker's to take over.
      (pichat-plan-loop-test--write
       "workspace-show.json"
       (pichat-plan-loop-test--workspace :state "claimed"
                                         :claim '(:owner "pid:1" :owner_alive :false)))
      (should-not (my/plan-loop-recheck default-directory data))
      (dolist (alive '(t "unknown"))
        (pichat-plan-loop-test--write
         "workspace-show.json"
         (pichat-plan-loop-test--workspace :state "claimed"
                                           :claim (list :owner "pid:2" :owner_alive alive)))
        (should (string-match-p "claimed by pid:2" (my/plan-loop-recheck default-directory data))))
      ;; Rebound meanwhile, also at the same path (A, then B, then A again).
      (pichat-plan-loop-test--write "workspace-show.json"
                                    (pichat-plan-loop-test--workspace :binding '(:binding_id "binding-2")))
      (should (string-match-p "binding changed" (my/plan-loop-recheck default-directory data)))
      (pichat-plan-loop-test--write "workspace-show.json"
                                    (pichat-plan-loop-test--workspace :state "unbound" :local :null))
      (should (string-match-p "no workspace binding" (my/plan-loop-recheck default-directory data)))
      (pichat-plan-loop-test--write "workspace-show.json" (pichat-plan-loop-test--workspace))
      (pichat-plan-loop-test--write "show.json" (pichat-plan-loop-test--plan :status "paused"))
      (should (string-match-p "is paused" (my/plan-loop-recheck default-directory data)))
      (pichat-plan-loop-test--write "show.json" (pichat-plan-loop-test--plan :tasks []))
      (should (string-match-p "has no task" (my/plan-loop-recheck default-directory data))))))

(ert-deftest pichat-plan-loop-reads-a-plan-and-task-by-completion ()
  (pichat-plan-loop-test--with-helper
    (pichat-plan-loop-test--write
     "list.json" (vector '(:id "old-plan" :title "Old" :status "done")
                         '(:id "my-plan" :title "My plan" :status "active"
                           :next_action "Phase 2: Tidy the parser")))
    (let (prompts collections)
      ;; Accepting the default task takes the plan's next task.
      (cl-letf (((symbol-function 'completing-read)
                 (lambda (prompt collection &optional _p _r _i _h default)
                   (push prompt prompts)
                   (push collection collections)
                   (if (string-prefix-p "Plan" prompt) "my-plan" default))))
        (should (equal "plan: my-plan; scope: Phase 2: Tidy the parser"
                       (my/plan-loop-read default-directory))))
      ;; Active plans first; open tasks before done ones.
      (should (equal '("my-plan" "old-plan") (cadr collections)))
      (should (equal "Phase 1: Read the parser" (car (last (car collections)))))
      (should (string-match-p "Phase 2: Tidy the parser" (car prompts))))))

(ert-deftest pichat-plan-loop-configures-worker-and-reviewer-together ()
  (require 'pichat-job-task)
  (let ((adapter (cdr (assoc "plan-loop" pichat-job-task-adapters))))
    (should (equal '("plan-worker" "plan-worker-chat") (plist-get adapter :jobs)))
    (should (equal '("plan-reviewer" "plan-reviewer-chat") (plist-get adapter :after-run)))
    (should (eq #'my/plan-loop-validate (plist-get adapter :validate)))
    (should (eq #'my/plan-loop-resolve (plist-get adapter :resolve)))
    (should (eq #'my/plan-loop-recheck (plist-get adapter :recheck)))
    (should (eq #'my/plan-loop-read (plist-get adapter :read))))
  (should (equal (my/plan-loop--label "a-very-long-plan-identifier-for-testing"
                                      "A heading without any phase prefix that goes on")
                 (truncate-string-to-width
                  "a-very-long-plan-identifier-for-testing · A heading without any phase prefix that goes on"
                  60 nil nil "…")))
  (should (<= (length (my/plan-loop--label (make-string 70 ?a) "Phase 1: x")) 60)))

(ert-deftest pichat-plan-loop-validates-each-pair-in-its-own-mode ()
  (cl-labels ((job (name) (list :source (list :identity (vector "global" "/agent/" name))))
              (reviewer (name &rest changes)
                (let ((config (list :portable t :preset '(:name "plan-reviewer")
                                    :tools (list :builtins ["read"] :mcp [] :extensions []
                                                 :emacs ["pichat_plan_review" "pichat_job_report_verdict"]))))
                  (while changes (setq config (plist-put config (pop changes) (pop changes))))
                  (append (job name) (list :spec (list :configuration config)))))
              (refused (worker after mode pattern)
                (let* ((my/plan-loop-mode mode)
                       (err (should-error (my/plan-loop-validate worker after) :type 'user-error)))
                  (ert-info ((cadr err))
                    (should (string-match-p pattern (cadr err)))))))
    (let ((my/plan-loop-mode nil))
      (should-not (my/plan-loop-validate (job "plan-worker") (reviewer "plan-reviewer"))))
    (let ((my/plan-loop-mode "chat"))
      (should-not (my/plan-loop-validate (job "plan-worker-chat") (reviewer "plan-reviewer-chat"))))
    (should (equal "chat" (my/plan-loop-job-mode (job "plan-worker-chat"))))
    (should-not (my/plan-loop-job-mode (job "other")))
    ;; Crossed or outdated pairs: reimport, naming the pair.
    (refused (job "plan-worker-chat") (reviewer "plan-reviewer") "chat"
             "Reimport the global plan-reviewer-chat and then plan-worker-chat")
    (refused (job "plan-worker") (reviewer "plan-reviewer-chat") nil
             "Reimport the global plan-reviewer and then plan-worker")
    (refused (job "plan-worker-chat") (reviewer "plan-reviewer-chat" :tools '(:builtins ["read" "bash"]))
             "chat" "Reimport")
    (refused (job "plan-worker-chat") nil "chat" "Reimport")
    (refused (list :source (list :identity ["project" "/repo/" "plan-worker"]))
             (reviewer "plan-reviewer") nil "Reimport")
    ;; The right pair in the wrong mode.
    (refused (job "plan-worker-chat") (reviewer "plan-reviewer-chat") nil "runs only in chat mode")
    (refused (job "plan-worker-chat") (reviewer "plan-reviewer-chat") "unattended" "runs only in chat mode")
    (refused (job "plan-worker") (reviewer "plan-reviewer") "chat" "needs the global plan-worker-chat")))

(provide 'pichat-plan-loop-test)
;;; pichat-plan-loop-test.el ends here
