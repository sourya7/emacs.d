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
Each value is a plist.  :checks lists required worker check names.
:independent requires an independent pass.  :test is an explicitly
approved function of the bound workspace directory returning t on success.
Configure only in personal Emacs settings, never from project files.")
(put 'my/plan-review-policy 'risky-local-variable t)

(defconst my/plan-review-jj-seconds 10
  "Seconds a review may wait for one jj command.")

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
  "Reviewer run ID to plist: pinned :commit, diff :length and :next, :time.")

(defun my/plan-review--diagnostic (text)
  "Return the first nonblank line of TEXT, bounded and printable."
  (let ((line (seq-find (lambda (line) (not (string-blank-p line)))
                        (split-string (or text "") "\n"))))
    (if line
        (truncate-string-to-width
         (string-trim (replace-regexp-in-string "[[:cntrl:]]" " " line)) 200 nil nil "…")
      "no diagnostic")))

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
    (when (plist-get context :reviewer)
      (my/plan-review--pin (plist-get context :reviewer) (plist-get context :commit)))
    (when (plist-get policy :independent)
      (unless (and (functionp test)
                   (let ((default-directory (file-name-as-directory (plist-get context :path))))
                     (eq t (funcall test default-directory))))
        (user-error "STOP: required independent verification unavailable or failed")))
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
  "Read the assigned review section requested by PARAMS.
The diff section returns one page at PARAMS' offset; other sections
refuse an offset.  Every section stops when the assigned change differs
from the commit this reviewer run read first."
  (pichat-tools-check-params params '(:section :offset) '(:section))
  (let* ((context (my/plan-review-context)) (commit (plist-get context :commit))
         (path (plist-get context :path))
         (section (plist-get params :section)))
    (when (and (plist-member params :offset) (not (equal section "diff")))
      (user-error "Only the diff section takes an offset"))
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
             ("verification" (my/plan-review-verification context))
             (_ (user-error "Unknown review section"))))))))

(with-eval-after-load 'pichat-job-tools
  (pichat-define-tool pichat_plan_review
      (:group "Plans" :description "Read only the assigned plan, workspace, log, diff or recorded worker verification."
       :instructions "The diff comes in pages: content holds the text from offset, length the whole diff and next_offset the next page (null on the last). Pass next_offset as offset with section diff until it is null, and read every page before judging. Every response must show the same commit; a changed commit, an incomplete read or any other refusal means STOP."
       :parameters (:type "object" :additionalProperties :json-false
                    :properties (:section (:type "string" :enum ["plan" "workspace" "log" "diff" "verification"])
                                 :offset (:type "integer" :minimum 0
                                          :description "Diff only: the next_offset of the last diff page."))
                    :required ["section"]))
    (my/plan-review-read params)))

(provide 'pichat-plan-review)
;;; pichat-plan-review.el ends here
