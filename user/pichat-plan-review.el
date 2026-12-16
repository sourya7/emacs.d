;;; pichat-plan-review.el --- Read the change assigned to a reviewer -*- lexical-binding: t; -*-

;;; Commentary:
;; The running reviewer identifies one worker and one workspace.  No tool
;; parameter selects a checkout, plan, executable or revision.  A worker
;; report is evidence from that worker, not an independent test result.
;;
;; The diff comes in pages.  Each page reruns jj on the same commit and
;; keeps only that page's characters, so memory and the response stay
;; bounded however large the diff is.  The first commit a reviewer run
;; reads is pinned for that run: a page of another revision, or an
;; offset other than 0 or the last page's next offset, stops the read.

;;; Code:

(require 'seq)
(require 'subr-x)
(defvar pichat-tools-calling-session)

(defvar my/plan-review-policy nil
  "Alist of trusted project roots and verification requirements.
Each value is a plist.  :checks lists required check names.
:runners is an alist of (NAME . SPEC) for named checks the reviewer
may run via `pichat_plan_review', where SPEC is either a function of
the bound workspace directory or a plist with :fn or :command (a list
of program and arguments, executed without a shell), plus optional
:timeout and :output-limit.  :independent requires an independent
pass.  :test is an explicitly approved function of the bound
workspace directory returning t on success (also exposed as the
\"independent\" check).
Configure only in personal Emacs settings, never from project files.")
(put 'my/plan-review-policy 'risky-local-variable t)

(defconst my/plan-review-jj-seconds 10
  "Seconds a review may wait for one jj command.")

(defconst my/plan-review-check-seconds 120
  "Default seconds a reviewer check may run.")

(defconst my/plan-review-check-output-limit 262144
  "Default maximum characters a reviewer command check may emit.")

(defconst my/plan-review-check-result-limit 2048
  "Maximum characters kept for a single check result summary.")

(defconst my/plan-review-jj-limit 131072
  "Most characters a review reads from each jj output stream.
The paged diff has its own limits.")

(defconst my/plan-review-page-limit 65536
  "Most characters of the diff in one review page.")

(defconst my/plan-review-diff-limit 4194304
  "Most characters of a diff a review reads in pages.")

(defconst my/plan-review-pin-seconds 86400
  "Seconds a reviewer run's pinned commit and diff position are kept.")

(defvar my/plan-review--pins (make-hash-table :test #'equal)
  "Reviewer run ID to plist: pinned :commit, diff :length and :next, :checks, :time.")

(defun my/plan-review--diagnostic (text &optional limit)
  "Return the first nonblank line of TEXT, bounded to LIMIT and printable."
  (let ((line (seq-find (lambda (line) (not (string-blank-p line)))
                        (split-string (or text "") "\n"))))
    (if line
        (truncate-string-to-width
         (string-trim (replace-regexp-in-string "[[:cntrl:]]" " " line))
         (or limit 200) nil nil "…")
      "no diagnostic")))

(defun my/plan-review--summary (text &optional limit)
  "Return a bounded single-line summary of TEXT, preferring its last lines."
  (let* ((lines (seq-filter (lambda (line) (not (string-blank-p line)))
                            (split-string (or text "") "\n")))
         (tail (last lines 3))
         (joined (mapconcat (lambda (line)
                              (string-trim (replace-regexp-in-string "[[:cntrl:]]" " " line)))
                            tail " | ")))
    (if (string-empty-p joined)
        "no diagnostic"
      (truncate-string-to-width joined (or limit my/plan-review-check-result-limit) nil nil "…"))))

(defun my/plan-review--jj-read (path args consume)
  "Run jj in PATH with ARGS, without snapshotting, passing output to CONSUME.
CONSUME gets each decoded chunk of standard output in order and returns
nil once the output exceeds what the caller accepts.  Wait until jj has
exited and both output streams are drained.  Standard error only
explains a failure.  A start failure, timeout, oversized output or
failed exit signals a STOP `user-error' that names the read failure."
  (let ((err (generate-new-buffer " *plan-review-jj-stderr*" t))
        (deadline (+ (float-time) my/plan-review-jj-seconds))
        exited closed process diagnostics overflow)
    (unwind-protect
        (let ((default-directory (file-name-as-directory path)))
          (setq diagnostics
                (make-pipe-process :name "plan-review-stderr" :buffer err
                                   :coding 'utf-8-unix :noquery t
                                   :sentinel (lambda (_process _event) (setq closed t))))
          (setq process
                (condition-case nil
                    (make-process :name "plan-review"
                                  :filter (lambda (_jj chunk)
                                            (unless (or overflow (funcall consume chunk))
                                              (setq overflow t)))
                                  :command (append '("jj" "--ignore-working-copy" "--color=never"
                                                     "--no-pager")
                                                   args)
                                  :stderr diagnostics :connection-type 'pipe
                                  :coding 'utf-8-unix :noquery t
                                  ;; Emacs reads the remaining output before this runs.
                                  :sentinel (lambda (jj _event)
                                              (unless (process-live-p jj)
                                                (setq exited t))))
                  (error (user-error "STOP: jj could not be started for the review"))))
          (while (and (not (and exited closed)) (< (float-time) deadline)
                      (not overflow) (<= (buffer-size err) my/plan-review-jj-limit))
            ;; Once jj is gone, wait on all processes so its sentinel runs.
            (accept-process-output (and (process-live-p process) process) 0.05))
          (cond
           ((or overflow (> (buffer-size err) my/plan-review-jj-limit))
            (user-error "STOP: jj output exceeded the review limit"))
           ((not (and exited closed))
            (user-error "STOP: jj did not finish within %s seconds" my/plan-review-jj-seconds))
           ((not (and (eq (process-status process) 'exit)
                      (zerop (process-exit-status process))))
            (user-error "STOP: jj failed (%s %s): %s" (process-status process)
                        (process-exit-status process)
                        (my/plan-review--diagnostic
                         (with-current-buffer err (buffer-string)))))))
      (dolist (live (list process diagnostics))
        (when (processp live) (delete-process live)))
      (kill-buffer err))))

(defun my/plan-review-jj (path &rest args)
  "Return the complete output of jj in PATH with ARGS, without snapshotting.
Standard error is never part of the result.  Output beyond
`my/plan-review-jj-limit' and every other read failure signal a STOP
`user-error' that names it; see `my/plan-review--jj-read'."
  (let ((out (generate-new-buffer " *plan-review-jj*" t)))
    (unwind-protect
        (progn
          (my/plan-review--jj-read
           path args (lambda (chunk)
                       (with-current-buffer out (insert chunk))
                       (<= (buffer-size out) my/plan-review-jj-limit)))
          (with-current-buffer out (string-trim-right (buffer-string))))
      (kill-buffer out))))

(defun my/plan-review-jj-page (path args offset)
  "Return one page of jj's output in PATH with ARGS from character OFFSET.
The output is the one `my/plan-review-jj' would return, without its
size limit: trailing whitespace is dropped.  The result is a plist with
:text (at most `my/plan-review-page-limit' characters), :offset, :length
of the whole output and :next_offset, `:null' on the last page.  Only the
page is kept.  An OFFSET past the end and output beyond
`my/plan-review-diff-limit' signal a `user-error'."
  (let* ((end (+ offset my/plan-review-page-limit))
         (seen 0) (blank 0) parts)
    (my/plan-review--jj-read
     path args
     (lambda (chunk)
       (let* ((size (length chunk))
              (from (max 0 (- offset seen)))
              (to (min size (- end seen)))
              (i size))
         (when (< from to) (push (substring chunk from to) parts))
         (while (and (> i 0) (memq (aref chunk (1- i)) '(?\s ?\t ?\n ?\r)))
           (setq i (1- i)))
         ;; Trailing whitespace may span chunks, as `string-trim-right' sees it.
         (setq blank (if (zerop i) (+ blank size) (- size i))
               seen (+ seen size))
         (<= seen my/plan-review-diff-limit))))
    (let ((length (- seen blank)))
      (when (> offset length)
        (user-error "Offset %d is past the end of the %d-character diff; start again at 0"
                    offset length))
      (list :text (substring (apply #'concat (nreverse parts)) 0 (- (min end length) offset))
            :offset offset :length length
            :next_offset (if (< end length) end :null)))))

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
        ;; A complete, successful read: no output means @ is another change.
        (cond ((string-empty-p commit)
               (user-error "STOP: assigned change is no longer current"))
              ((not (string-match-p "\\`[0-9a-f]\\{40\\}\\'" commit))
               (user-error "STOP: jj returned malformed output for the assigned change")))
        (list :root root :plan plan :workspace workspace :path path :commit commit
              :worker worker :reviewer id :policy (cdr (assoc root my/plan-review-policy)))))))

(defun my/plan-review--policy-runners (policy)
  "Return the alist of configured (NAME . SPEC) runners in POLICY."
  (let ((runners (copy-alist (plist-get policy :runners)))
        (test (plist-get policy :test)))
    (when (and (functionp test) (not (assoc "independent" runners)))
      (setq runners (append runners (list (cons "independent" test)))))
    runners))

(defun my/plan-review--recorded-checks (context)
  "Return reviewer-run check plists recorded for CONTEXT's pinned commit."
  (let* ((reviewer (plist-get context :reviewer))
         (pin (and reviewer (gethash reviewer my/plan-review--pins))))
    (when (and pin (equal (plist-get pin :commit) (plist-get context :commit)))
      (plist-get pin :checks))))

(defun my/plan-review--record-check (reviewer commit entry)
  "Append reviewer check ENTRY for REVIEWER on COMMIT."
  (when reviewer
    (let* ((pin (my/plan-review--pin reviewer commit))
           (checks (append (plist-get pin :checks) (list entry))))
      (puthash reviewer (plist-put (copy-sequence pin) :checks checks)
               my/plan-review--pins))))

(defun my/plan-review--parse-worker-verification (context)
  "Parse recorded worker verification for CONTEXT without failing open."
  (let* ((worker (plist-get context :worker))
         (commit (plist-get context :commit))
         (answer (pichat-jobs-run-answer (plist-get worker :id)))
         (lines (seq-filter (lambda (s) (string-prefix-p "Verification: " s))
                            (split-string (or answer "") "\n"))))
    (cond
     ((null lines)
      (list :status "missing" :checks nil))
     ((not (= 1 (length lines)))
      (list :status "malformed" :checks nil))
     (t
      (let ((report (ignore-errors (json-parse-string (substring (car lines) 14)
                                                      :object-type 'plist))))
        (cond
         ((not (and (listp report) (vectorp (plist-get report :checks))))
          (list :status "malformed" :checks nil))
         ((not (equal commit (plist-get report :commit)))
          (list :status "stale" :commit (plist-get report :commit) :checks nil))
         (t
          (let (normalized malformed)
            (seq-doseq (check (plist-get report :checks))
              (let* ((name (and (listp check) (plist-get check :name)))
                     (result (and (listp check) (plist-get check :result)))
                     (passed (and (listp check) (plist-get check :passed)))
                     (raw-status (and (listp check) (plist-get check :status)))
                     (valid (and (pichat-job-task-text-p name 200)
                                 (pichat-job-task-text-p result my/plan-review-check-result-limit)
                                 (memq passed '(t :false))
                                 (or (null raw-status)
                                     (member raw-status '("passed" "failed" "skipped" "unavailable")))
                                 (if (eq passed t)
                                     (or (null raw-status) (equal raw-status "passed"))
                                   (not (equal raw-status "passed"))))))
                (if valid
                    (push (list :name name
                                :source "worker"
                                :commit commit
                                :passed passed
                                :status (or raw-status (if (eq passed t) "passed" "failed"))
                                :result result)
                          normalized)
                  (setq malformed t))))
            (list :status (if malformed "malformed" "recorded")
                  :commit commit
                  :checks (nreverse normalized))))))))))

(defun my/plan-review--run-command (path command timeout limit)
  "Run COMMAND (program and args, no shell) in PATH with TIMEOUT and LIMIT."
  (unless (and (proper-list-p command) (consp command) (seq-every-p #'stringp command))
    (user-error "STOP: invalid check command configuration"))
  (let ((out (generate-new-buffer " *plan-review-check-out*" t))
        (err (generate-new-buffer " *plan-review-check-err*" t))
        (deadline (+ (float-time) timeout))
        exited closed process diagnostics overflow)
    (unwind-protect
        (let ((default-directory (file-name-as-directory path)))
          (setq diagnostics
                (make-pipe-process :name "plan-review-check-stderr" :buffer err
                                   :coding 'utf-8-unix :noquery t
                                   :sentinel (lambda (_process _event) (setq closed t))))
          (setq process
                (condition-case start-err
                    (make-process :name "plan-review-check"
                                  :filter (lambda (_proc chunk)
                                            (unless overflow
                                              (with-current-buffer out (insert chunk))
                                              (when (> (+ (buffer-size out) (buffer-size err)) limit)
                                                (setq overflow t))))
                                  :command command
                                  :stderr diagnostics :connection-type 'pipe
                                  :coding 'utf-8-unix :noquery t
                                  :sentinel (lambda (proc _event)
                                              (unless (process-live-p proc)
                                                (setq exited t))))
                  (error
                   (setq exited 'start-error)
                   (with-current-buffer err (insert (error-message-string start-err)))
                   nil)))
          (if (eq exited 'start-error)
              (list :passed nil :status "unavailable"
                    :result (format "Could not start %s: %s" (car command)
                                    (my/plan-review--diagnostic
                                     (with-current-buffer err (buffer-string)))))
            (while (and (not (and exited closed)) (< (float-time) deadline)
                        (not overflow) (<= (+ (buffer-size out) (buffer-size err)) limit))
              (accept-process-output (and (process-live-p process) process) 0.05))
            (let ((combined (concat (with-current-buffer out (buffer-string))
                                    "\n"
                                    (with-current-buffer err (buffer-string)))))
              (cond
               ((or overflow (> (+ (buffer-size out) (buffer-size err)) limit))
                (list :passed nil :status "failed"
                      :result (format "Check output exceeded %d characters: %s"
                                      limit (my/plan-review--summary combined))))
               ((not (and exited closed))
                (list :passed nil :status "failed"
                      :result (format "Check did not finish within %s seconds" timeout)))
               ((and (eq (process-status process) 'exit)
                     (zerop (process-exit-status process)))
                (list :passed t :status "passed"
                      :result (my/plan-review--summary combined)))
               (t
                (list :passed nil :status "failed"
                      :result (format "%s %s: %s" (process-status process)
                                      (process-exit-status process)
                                      (my/plan-review--summary combined))))))))
      (dolist (live (list process diagnostics))
        (when (processp live) (delete-process live)))
      (kill-buffer out)
      (kill-buffer err))))

(defun my/plan-review--normalize-fn-outcome (value)
  "Normalize function check return VALUE to a (:passed :status :result) plist."
  (cond
   ((eq value t)
    (list :passed t :status "passed" :result "passed"))
   ((null value)
    (list :passed nil :status "failed" :result "failed"))
   ((and (listp value) (keywordp (car value)))
    (let* ((passed (and (plist-get value :passed) (not (eq :false (plist-get value :passed))) t))
           (raw-status (plist-get value :status))
           (status (or raw-status (if passed "passed" "failed")))
           (result (plist-get value :result)))
      (cond
       ((not (member status '("passed" "failed" "skipped" "unavailable")))
        (list :passed nil :status "failed" :result "Check runner returned an invalid status"))
       ((and passed (not (equal status "passed")))
        (list :passed nil :status "failed" :result "Check runner returned conflicting passed and status"))
       ((and (not passed) (equal status "passed"))
        (list :passed nil :status "failed" :result "Check runner returned conflicting passed and status"))
       (t
        (list :passed passed :status status
              :result (if (stringp result)
                          (my/plan-review--summary result)
                        status))))))
   (t
    (list :passed nil :status "failed" :result "Check runner returned an invalid result"))))

(defun my/plan-review--run-function (path fn timeout)
  "Run check function FN in PATH with TIMEOUT, isolating editor state."
  (condition-case err
      (my/plan-review--normalize-fn-outcome
       (save-window-excursion
         (save-excursion
           (save-restriction
             (save-match-data
               (with-temp-buffer
                 (let ((default-directory (file-name-as-directory path)))
                   (with-timeout (timeout (list :passed nil :status "failed"
                                                :result (format "Check did not finish within %s seconds"
                                                                timeout)))
                     (funcall fn default-directory)))))))))
    (error
     (list :passed nil :status "failed"
           :result (my/plan-review--diagnostic (error-message-string err)
                                               my/plan-review-check-result-limit)))))

(defun my/plan-review--execute-runner (path spec)
  "Run configured check SPEC in PATH and return its normalized outcome plist."
  (cond
   ((functionp spec)
    (my/plan-review--run-function path spec my/plan-review-check-seconds))
   ((and (listp spec) (keywordp (car spec)))
    (let ((timeout (or (plist-get spec :timeout) my/plan-review-check-seconds))
          (limit (or (plist-get spec :output-limit) my/plan-review-check-output-limit)))
      (cond
       ((functionp (plist-get spec :fn))
        (my/plan-review--run-function path (plist-get spec :fn) timeout))
       ((plist-get spec :command)
        (my/plan-review--run-command path (plist-get spec :command) timeout limit))
       (t (user-error "STOP: invalid check runner configuration")))))
   (t (user-error "STOP: invalid check runner configuration"))))

(defun my/plan-review-run-check (context name)
  "Run configured named check NAME for CONTEXT, record it and return the entry.
Revalidate assignment and revision after execution; refuse unconfigured
check names."
  (unless (and (stringp name) (not (string-blank-p name)))
    (user-error "Give the name of a configured check"))
  (let* ((policy (plist-get context :policy))
         (runner (assoc name (my/plan-review--policy-runners policy)))
         (reviewer (plist-get context :reviewer))
         (commit (plist-get context :commit)))
    (unless runner
      (user-error "Check %s is not configured for this project" name))
    (when reviewer
      (my/plan-review--pin reviewer commit))
    (let ((outcome (my/plan-review--execute-runner (plist-get context :path) (cdr runner)))
          (after (my/plan-review-context)))
      (unless (equal context after)
        (user-error "STOP: revision or assignment changed during check %s" name))
      (when reviewer
        (my/plan-review--pin reviewer (plist-get after :commit)))
      (let ((entry (list :name name
                         :source "reviewer"
                         :commit commit
                         :passed (if (plist-get outcome :passed) t :false)
                         :status (plist-get outcome :status)
                         :result (plist-get outcome :result))))
        (my/plan-review--record-check reviewer commit entry)
        entry))))

(defun my/plan-review-verification (context)
  "Summarize combined worker and reviewer checks for CONTEXT, failing closed."
  (let* ((worker (plist-get context :worker))
         (policy (plist-get context :policy))
         (required (plist-get policy :checks))
         (runners (my/plan-review--policy-runners policy))
         (available (mapcar #'car runners))
         (worker-info (my/plan-review--parse-worker-verification context))
         (worker-checks (plist-get worker-info :checks))
         (reviewer-checks (my/plan-review--recorded-checks context))
         (all-checks (append worker-checks reviewer-checks))
         (failed-names nil)
         (passed-any nil)
         (reviewer-passed nil))
    (dolist (check all-checks)
      (let ((name (plist-get check :name))
            (status (plist-get check :status)))
        (cond
         ((equal status "failed")
          (unless (member name failed-names) (push name failed-names)))
         ((and (eq t (plist-get check :passed)) (equal status "passed"))
          (unless (member name passed-any) (push name passed-any))
          (when (and (equal (plist-get check :source) "reviewer")
                     (not (member name reviewer-passed)))
            (push name reviewer-passed))))))
    (setq failed-names (nreverse failed-names)
          passed-any (nreverse passed-any)
          reviewer-passed (nreverse reviewer-passed))
    (let* ((conflicts (seq-filter (lambda (name) (member name passed-any)) failed-names))
           (valid-passed (seq-remove (lambda (name) (member name failed-names)) passed-any))
           (missing (seq-remove (lambda (name) (member name valid-passed)) required))
           (independent-required (not (null (plist-get policy :independent))))
           (independent-available (not (null (or (assoc "independent" runners)
                                                 (and required
                                                      (seq-every-p (lambda (n) (assoc n runners))
                                                                   required))))))
           (independent-passed
            (and (null failed-names)
                 (cond
                  ((assoc "independent" runners)
                   (not (null (member "independent" reviewer-passed))))
                  (required
                   (seq-every-p (lambda (name) (member name reviewer-passed)) required))
                  (t (not (null reviewer-passed))))))
           (passed (and (equal (plist-get worker :result) "completed")
                        (null failed-names)
                        (null conflicts)
                        (null missing)
                        (not (null valid-passed))
                        (or (not independent-required) independent-passed))))
      (list :source (cond ((and worker-checks reviewer-checks)
                           "Combined worker and reviewer verification")
                          (reviewer-checks "Reviewer verification")
                          (t "Recorded worker verification, not independent"))
            :commit (plist-get context :commit)
            :worker_status (plist-get worker-info :status)
            :checks (vconcat all-checks)
            :worker_checks (vconcat worker-checks)
            :reviewer_checks (vconcat reviewer-checks)
            :required_checks (vconcat required)
            :available_checks (vconcat available)
            :missing_checks (vconcat missing)
            :failed_checks (vconcat failed-names)
            :conflicts (vconcat conflicts)
            :passed (if passed t :false)
            :independent_required (if independent-required t :false)
            :independent_available (if independent-available t :false)
            :independent_passed (if independent-passed t :false)))))

(defun my/plan-review-accept (worker)
  "Require current combined evidence for WORKER before accepting its change."
  (let* ((context (my/plan-review-context))
         (policy (plist-get context :policy))
         (reviewer (plist-get context :reviewer))
         (commit (plist-get context :commit)))
    (unless (equal worker (plist-get (plist-get context :worker) :id))
      (user-error "STOP: verdict worker %s does not match assigned worker" worker))
    (when reviewer
      (my/plan-review--pin reviewer commit))
    (let* ((verification (my/plan-review-verification context))
           (inline-independent nil))
      (when (and (plist-get policy :independent)
                 (not (eq t (plist-get verification :independent_passed)))
                 (functionp (plist-get policy :test)))
        (if reviewer
            (progn
              (my/plan-review-run-check context "independent")
              (setq verification (my/plan-review-verification context)))
          (let ((outcome (my/plan-review--execute-runner (plist-get context :path)
                                                         (plist-get policy :test))))
            (setq inline-independent (plist-get outcome :passed)))))
      (when (> (length (plist-get verification :conflicts)) 0)
        (user-error "STOP: conflicting check failures (%s)"
                    (mapconcat #'identity (plist-get verification :conflicts) ", ")))
      (when (> (length (plist-get verification :failed_checks)) 0)
        (user-error "STOP: failed checks (%s)"
                    (mapconcat #'identity (plist-get verification :failed_checks) ", ")))
      (when (> (length (plist-get verification :missing_checks)) 0)
        (user-error "STOP: missing required checks (%s)"
                    (mapconcat #'identity (plist-get verification :missing_checks) ", ")))
      (when (and (plist-get policy :independent)
                 (not (or inline-independent
                          (eq t (plist-get verification :independent_passed)))))
        (user-error "STOP: required independent verification unavailable or failed"))
      (unless (or (eq t (plist-get verification :passed))
                  (and inline-independent
                       (equal (plist-get (plist-get context :worker) :result) "completed")
                       (= 0 (length (plist-get verification :failed_checks)))
                       (= 0 (length (plist-get verification :conflicts)))
                       (= 0 (length (plist-get verification :missing_checks)))))
        (user-error "STOP: missing, failed or stale verification")))
    (unless (equal context (my/plan-review-context))
      (user-error "STOP: revision or assignment changed during verification"))))

(defun my/plan-review--pin (reviewer commit)
  "Return REVIEWER's pin, pinning COMMIT on its first read.
A different COMMIT than the pinned one signals a STOP `user-error'."
  (let ((now (float-time)))
    (maphash (lambda (id pin)
               (when (> (- now (plist-get pin :time)) my/plan-review-pin-seconds)
                 (remhash id my/plan-review--pins)))
             my/plan-review--pins)
    (let ((pin (or (gethash reviewer my/plan-review--pins) (list :commit commit))))
      (unless (equal commit (plist-get pin :commit))
        (user-error "STOP: the assigned change was rewritten from %s to %s during the review"
                    (plist-get pin :commit) commit))
      (puthash reviewer (plist-put pin :time now) my/plan-review--pins))))

(defun my/plan-review--diff (context params)
  "Return the diff page of CONTEXT that PARAMS' offset selects, as a plist.
Only offset 0 and the next offset of the reviewer's last page are read."
  (let* ((reviewer (plist-get context :reviewer))
         (commit (plist-get context :commit))
         (pin (gethash reviewer my/plan-review--pins))
         (offset (pichat-tools-count-param params :offset 0 my/plan-review-diff-limit))
         (expected (plist-get pin :next)))
    (unless (or (zerop offset) (eql offset expected))
      (user-error "Pass offset %s: the next_offset of the last diff page"
                  (if (integerp expected) expected 0)))
    (let ((page (my/plan-review-jj-page (plist-get context :path)
                                        (list "diff" "--git" "-r" commit) offset)))
      ;; Pages of one commit agree; anything else is an incomplete read.
      (unless (or (zerop offset) (eql (plist-get pin :length) (plist-get page :length)))
        (user-error "STOP: the diff of %s changed length between pages" commit))
      (let ((next (plist-get page :next_offset)))
        (puthash reviewer (plist-put (plist-put pin :length (plist-get page :length))
                                     :next (and (integerp next) next))
                 my/plan-review--pins)
        (append page
                (list :notice
                      (if (integerp next)
                          (format "Partial diff: read every page before judging. Call again with section diff and offset %d." next)
                        (if (zerop offset) "Complete diff."
                          "Last page of the diff. Judge only after reading every page from offset 0."))))))))

(defun my/plan-review-read (params)
  "Read the assigned review section or run a configured check for PARAMS.
The diff section returns one page at PARAMS' offset; run_check executes
the named check in PARAMS' check parameter.  Every section stops when
the assigned change differs from the commit this reviewer run read first."
  (pichat-tools-check-params params '(:section :offset :check) '(:section))
  (let* ((context (my/plan-review-context)) (commit (plist-get context :commit))
         (path (plist-get context :path))
         (section (plist-get params :section)))
    (when (and (plist-member params :offset) (not (equal section "diff")))
      (user-error "Only the diff section takes an offset"))
    (when (and (plist-member params :check) (not (equal section "run_check")))
      (user-error "Only the run_check section takes a check name"))
    (when (and (equal section "run_check") (not (plist-member params :check)))
      (user-error "Pass check with the name of a configured check"))
    (my/plan-review--pin (plist-get context :reviewer) commit)
    (if (equal section "diff")
        (pichat-tools-json
         (let ((page (my/plan-review--diff context params)))
           (list :commit commit :content (plist-get page :text)
                 :offset (plist-get page :offset) :length (plist-get page :length)
                 :next_offset (plist-get page :next_offset)
                 :notice (plist-get page :notice))))
      (pichat-tools-json
       (list :commit commit :content
             (pcase section
               ("workspace"
                (let* ((workspace (plist-get context :workspace))
                       (binding (plist-get workspace :binding)))
                  (list :project (plist-get workspace :project) :plan (plist-get context :plan)
                        :workspace_path path :binding_id (plist-get binding :binding_id)
                        :change (car (last (plist-get binding :changes))))))
               ("plan" (plist-get (my/plan-loop--helper (plist-get context :root) "show"
                                                        (plist-get context :plan)) :org))
               ("log" (my/plan-review-jj path "log" "--no-graph" "-r" commit))
               ("verification" (my/plan-review-verification context))
               ("run_check" (my/plan-review-run-check context (plist-get params :check)))
               (_ (user-error "Unknown review section"))))))))

(with-eval-after-load 'pichat-job-tools
  (pichat-define-tool pichat_plan_review
      (:group "Plans" :description "Read the assigned plan, workspace, log, diff or verification, or run a configured named check."
       :instructions "The diff comes in pages: content holds the text from offset, length the whole diff and next_offset the next page (null on the last). Pass next_offset as offset with section diff until it is null, and read every page before judging. Use section verification to inspect combined worker and reviewer evidence and available_checks, and section run_check with check set to an available check name when evidence is missing or confirmation is needed. Every response must show the same commit; a changed commit, an incomplete read or any other refusal means STOP."
       :parameters (:type "object" :additionalProperties :json-false
                    :properties (:section (:type "string" :enum ["plan" "workspace" "log" "diff" "verification" "run_check"])
                                 :offset (:type "integer" :minimum 0
                                          :description "Diff only: the next_offset of the last diff page.")
                                 :check (:type "string"
                                         :description "run_check only: exact name from verification.available_checks."))
                    :required ["section"]))
    (my/plan-review-read params)))

(provide 'pichat-plan-review)
;;; pichat-plan-review.el ends here
