;;; pichat-jobs.el --- Job composition and inspection -*- lexical-binding: t; -*-

;;; Commentary:
;; Present saved jobs and job runs, with a composer for job definitions.
;; The Jobs view delegates execution and timing to the job executor.
;; Saving, running, inspecting and manual uncertainty resolution are distinct.

;;; Code:
(require 'pichat-job-executor)
(require 'pichat-job-schedule-ui)
(require 'pichat-transient)
(require 'pichat-view)
(require 'pichat-buffer-name)
(require 'pichat-completion)
(require 'pichat-display)
(require 'pichat-disclosure)
(require 'pichat-response-view)
(require 'pichat-transcript-view)
(require 'tabulated-list)
(require 'button)
(require 'pp)

(defcustom pichat-jobs-file (locate-user-emacs-file "pichat/jobs.json")
  "Local, private metadata file for saved jobs and captured run settings.
May contain instructions, resolved prompts and process arguments.  Do not put
credentials in job instructions/arguments.  Environment and installed extensions
are not frozen.  Use only one owning Emacs per file."
  :type 'file :group 'pichat-jobs)

(defcustom pichat-jobs-initial-view 'runs
  "View that Jobs shows when its list opens for the first time.
`runs' lists every job run, those that need you first; `jobs' lists
saved jobs.  A saved value of `current' means `runs'.  After you switch
views, Jobs reopens in the view you chose last."
  :type '(choice (const :tag "Runs" runs)
                 (const :tag "Saved jobs" jobs))
  :group 'pichat-jobs)

(defcustom pichat-jobs-recent-days 7
  "Days for which a finished job run counts as recent.
A failed or review-needing run older than this no longer needs
attention.  So does one that a Repeat or a Continue work of it replaced;
a later run of the same job does not."
  :type 'natnum :group 'pichat-jobs)

(defvar pichat-jobs--last-view nil
  "View the Jobs list showed last in this Emacs: `runs' or `jobs'.")
(defvar pichat-jobs--superseded nil
  "Table of replaced run IDs while a list renders, else nil.")
(defvar pichat-jobs--executor nil)
(defvar pichat-jobs--owned-store nil
  "Store retained before explicit executor initialization (for definition import).")
(defvar-local pichat-jobs--kind 'jobs)
(defvar-local pichat-jobs--filter nil)
(defvar-local pichat-jobs--owner nil)
(defvar-local pichat-jobs--detail nil)
(defvar-local pichat-jobs--section nil)
(defvar-local pichat-jobs--selection nil)
(defvar-local pichat-jobs--attention-only nil)
(defvar-local pichat-jobs--shown nil
  "View and attention filter this list buffer rendered last, or nil.
The value is (VIEW . ATTENTION-ONLY); it is nil before the first refresh.")
(defvar-local pichat-jobs--chain nil
  "Run ID whose run chain filters Runs, or nil.
The chain is derived again on every refresh, so later members appear.")
(defvar-local pichat-jobs--chain-known nil
  "Member run IDs this run chain report showed last, oldest first.
If the chain's first run is deleted, the report follows a surviving one.")
(defvar-local pichat-jobs--overview nil
  "Overview of this list for its tab line, cached by `pichat-jobs-refresh'.
A plist: :view is the view shown, :filter the filter's text or nil, and
:totals a list of (TEXT . COMPACT), the most important first.  COMPACT
is a shorter TEXT or nil.  Redisplay only lays these out in each window;
see `pichat-jobs--overview-text'.")
(defvar-local pichat-jobs--load nil
  "Run counts of this list's mode line, cached by `pichat-jobs-refresh'.
The value is (ACTIVE . QUEUED): runs holding a run slot and runs waiting
in the queue.  Scheduled occurrences are not queued yet.")
(defvar-local pichat-jobs--flags nil
  "Run IDs flagged for deletion in this list; always whole run chains.
Kept across refreshes and filters, pruned of deleted runs and cleared
when the view changes.")
(defvar pichat-jobs--selected nil
  "IDs of the selected job runs, in the order they were selected.
One selection serves every Jobs list, report and command while Emacs runs;
see `pichat-jobs-selected-runs'.")
(defvar pichat-job--draft nil
  "Dynamically bound private draft for capture and synchronous field adapters.
Persistent draft ownership belongs to an explicit composer scope, not a buffer.")
(defvar-local pichat-job--instructions nil
  "Exact owner and draft snapshot of this multiline instructions editor.")
(defvar-local pichat-job--settings nil
  "Identity of this origin's most recent detached composer context.")
(defvar-local pichat-jobs--expanded nil)
(defvar-local pichat-jobs--response-source nil)
(defvar-local pichat-jobs--actions nil
  "Exact owning context of this buffer's most recent Actions menu.")

(defun pichat-jobs-id-at-point ()
  "Return the ID of the saved job or job run on the Jobs row at point.
The row is a saved job in Jobs and a job run in Runs.  Signal a
`user-error' when point is on no row."
  (or (tabulated-list-get-id)
      (user-error (if (eq pichat-jobs--kind 'runs) "No run selected"
                    "No job selected"))))

(defun pichat-jobs-store ()
  "Return the job store of `pichat-jobs-file', without starting Jobs.
Opening the store neither reconciles job runs nor starts timers.  The
store is kept, and Jobs uses the same one when it starts, so changes
made through it are never overwritten by a second copy."
  (let ((store (or (and pichat-jobs--executor
                        (pichat-job-executor-store pichat-jobs--executor))
                   pichat-jobs--owned-store)))
    (unless store
      (setq store (pichat-job-store-open pichat-jobs-file)
            pichat-jobs--owned-store store))
    (unless (equal (expand-file-name pichat-jobs-file) (pichat-job-store-file store))
      (user-error "Jobs already owns another metadata file. Restart before changing it"))
    store))

(defun pichat-jobs--engine ()
  "Return the owning executor, initializing/reconciling once on explicit entry."
  (let ((store (pichat-jobs-store)))
    (unless pichat-jobs--executor
      (setq pichat-jobs--executor (pichat-job-executor-open store))))
  pichat-jobs--executor)

(defun pichat-jobs-executor (&optional start)
  "Return the job executor of Jobs, or nil if Jobs has not started.
With START non-nil, start Jobs first if needed, as `pichat-jobs' does:
that reconciles job runs left by an earlier Emacs and arms timing."
  (if start (pichat-jobs--engine) pichat-jobs--executor))

(defun pichat-jobs-session-file-names ()
  "Return a hash table of saved-session file names recorded by job runs.
Keys are file names without directories.  Scheduled continuations borrow an
existing chat's Pi session and are excluded.  Deleted runs' file names, kept
in the store, stay included.  Use the executor's store when
Jobs is running; otherwise read `pichat-jobs-file' without retaining it, so
browsing never initializes, reconciles or executes Jobs.  Unreadable job
metadata yields an empty table rather than blocking saved-session browsing."
  (let ((table (make-hash-table :test #'equal)))
    (condition-case nil
        (let ((store (or (and pichat-jobs--executor
                              (pichat-job-executor-store pichat-jobs--executor))
                         pichat-jobs--owned-store
                         (pichat-job-store-open pichat-jobs-file))))
          (seq-doseq (run (plist-get (pichat-job-store-data store) :runs))
            (let ((file (plist-get run :session-file)))
              (when (and (stringp file) (not (string-empty-p file))
                         (not (pichat-job-conversation-p run)))
                (puthash (file-name-nondirectory file) t table))))
          (dolist (name (pichat-job-deleted-session-files store))
            (puthash name t table)))
      (error nil))
    table))

(defun pichat-jobs--store ()
  "Return current buffer's owning store without initialization or execution."
  (pichat-job-executor-store (or pichat-jobs--owner
                               (user-error "No owning job store"))))

(defvar pichat-jobs--disclosure-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map button-map)
    (define-key map (kbd "TAB") #'pichat-jobs-detail-tab)
    (define-key map (kbd "<tab>") #'pichat-jobs-detail-tab)
    (define-key map (kbd "<backtab>") #'backward-button)
    (define-key map (kbd "S-TAB") #'backward-button)
    (define-key map (kbd "S-<tab>") #'backward-button)
    map)
  "Button map for local folding, never execution actions.")

(defun pichat-jobs--display (text)
  "Return single-line bounded display TEXT, without interpreting properties."
  (truncate-string-to-width
   (replace-regexp-in-string "[\n\r\t]+" " " (or text "—")) 80 nil nil "…"))

(defun pichat-jobs--state (owner run)
  "Return plain-language state for RUN owned by OWNER."
  (let* ((execution (gethash (plist-get run :id) (pichat-job-executor-contexts owner)))
         (session (and execution (pichat-job-execution-session execution)))
         (state (plist-get run :state)))
    (cond ((equal state "scheduled")
           (format-time-string "Due %m-%d %H:%M" (seconds-to-time (plist-get (plist-get run :trigger) :due))))
          ((equal state "queued") "Waiting")
          ((equal state "uncertain") "Needs inspection")
          ((equal state "finished") "Finished")
          ((and execution (pichat-job-execution-cleanup execution)) "Finishing")
          ((and execution (pichat-job-execution-cancelling execution)) "Cancelling")
          ((equal state "starting") "Starting")
          ((equal state "settling") "Finishing")
          ((and session (> (pichat-chat-pending-user-input-count session) 0)) "Needs input")
          (t "Running"))))

(defun pichat-jobs--result (run)
  "Return RUN's human-readable result, separate from its execution state."
  (pcase (plist-get run :result)
    ("completed" "Completed") ("needs-review" "Needs review")
    ("failed" "Failed") ("cancelled" "Cancelled") (_ "—")))

(defun pichat-jobs--latest (store job-id &optional runs)
  "Return the latest cached job run for JOB-ID in STORE, or nil.
Use already detached RUNS during list rendering to avoid copying history for
every definition row."
  (car (last (seq-filter (lambda (run) (equal job-id (plist-get run :job-id)))
                         (append (or runs (pichat-job-records store 'runs)) nil)))))

(defun pichat-jobs--superseded-table (runs)
  "Return a table of the IDs of RUNS that a later run replaced.
Only an explicit Repeat or Continue work replaces the run it names.  The
same saved job, workspace, run chain or label, or a later time, does not:
independent runs of one job each keep their own unresolved result."
  (let ((table (make-hash-table :test #'equal)))
    (seq-doseq (run runs)
      (let ((trigger (plist-get run :trigger)))
        (dolist (key '(:repeat-of :continue-of))
          (when-let* ((origin (plist-get trigger key))) (puthash origin t table)))))
    table))

(defun pichat-jobs--superseded-p (owner run)
  "Return non-nil if a later run in OWNER replaced RUN.
See `pichat-jobs--superseded-table'."
  (gethash (plist-get run :id)
           (or pichat-jobs--superseded
               (pichat-jobs--superseded-table
                (pichat-job-records (pichat-job-executor-store owner) 'runs)))))

(defun pichat-jobs--recent-p (run)
  "Return non-nil if RUN finished, or was queued, within `pichat-jobs-recent-days'."
  (let ((time (or (plist-get run :finished-at) (plist-get run :created-at))))
    (and time
         (not (time-less-p (date-to-time time)
                           (- (float-time) (* pichat-jobs-recent-days 86400)))))))

(defun pichat-jobs--problem-p (run)
  "Return non-nil if RUN failed, needs review or could not start its follow-up."
  (or (member (plist-get run :result) '("failed" "needs-review"))
      (member (plist-get (plist-get run :dispatch) :state) '("not-dispatched" "interrupted"))))

(defun pichat-jobs--attention-p (owner run)
  "Return non-nil if cached RUN in OWNER needs human attention now.
An uncertain run and a run waiting for input always do.  A failed or
review-needing run, or one whose follow-up was not dispatched, does while it
is recent and no Repeat or Continue work of it exists; otherwise it is an
old failure.  Later runs of the same job do not change this."
  (or (equal (plist-get run :state) "uncertain")
      (equal (pichat-jobs--state owner run) "Needs input")
      (and (pichat-jobs--problem-p run)
           (pichat-jobs--recent-p run)
           (not (pichat-jobs--superseded-p owner run)))))

(defun pichat-jobs--blocking (owner run)
  "Return (REASON . BLOCKING-RUN-ID) for queued RUN in OWNER, else nil.
REASON is `same-job' when an earlier run of the same saved job goes first,
`workspace' when another run holds or waits earlier for its workspace,
`limit' when every run slot is taken and `ready' otherwise."
  (when (equal (plist-get run :state) "queued")
    (let ((admission (pichat-job-admission (pichat-job-executor-store owner)
                                           (plist-get run :id)
                                           pichat-jobs-max-concurrency)))
      (cond ((plist-get admission :blocking-run)
             (cons (if (equal (plist-get admission :wait) "workspace") 'workspace 'same-job)
                   (plist-get admission :blocking-run)))
            ((eq (plist-get admission :ready) t) (list 'ready))
            (t (list 'limit))))))

(defun pichat-jobs--waiting-text (owner run)
  "Return what queued RUN in OWNER waits for, as a status."
  (pcase (car (pichat-jobs--blocking owner run))
    ('same-job "Waiting: same job")
    ('workspace "Waiting: workspace busy")
    ('limit "Waiting: run limit")
    (_ "Waiting")))

(defconst pichat-jobs--concurrency-choices
  '(("job" "One per job" "one run of this job at a time (default)")
    ("workspace" "One per workspace"
     "one run at a time in each jj workspace, shared by jobs with this setting")
    ("parallel" "Independent" "runs overlap, for example read-only research (not a sandbox)"))
  "Concurrency settings as (VALUE NAME DESCRIPTION).")

(defun pichat-jobs-concurrency-text (value)
  "Return the short name of concurrency VALUE.
See `pichat-job-concurrency' for the values."
  (or (nth 1 (assoc value pichat-jobs--concurrency-choices))
      ;; Set by a task adapter, never saved with the job.
      (and (equal value "task") "One per task workspace")
      value))

(defun pichat-jobs--label (run)
  "Return RUN's task label, or its job name when it has none, for one line."
  (pichat-jobs--display (or (plist-get run :label) (plist-get (plist-get run :spec) :title))))

(defun pichat-jobs--context (spec)
  "Return a compact workspace/target label from captured SPEC."
  (let* ((directory (or (plist-get spec :directory) "Selected project"))
         (transport (plist-get (plist-get spec :configuration) :transport))
         (label (plist-get transport :label)))
    (propertize
     (pichat-jobs--display
      (concat (file-name-nondirectory (directory-file-name directory))
              (unless (equal (plist-get transport :kind) "local")
                (concat " · " label))))
     'help-echo directory)))

(defun pichat-jobs--select (id)
  "Restore exact row ID when present; never match visible titles."
  (when id
    (goto-char (point-min))
    (while (and (not (eobp)) (not (equal id (tabulated-list-get-id))))
      (forward-line 1))
    (when (eobp) (goto-char (point-min)))))

(defun pichat-jobs--local-time (timestamp &optional format)
  "Format UTC TIMESTAMP in Emacs's local timezone using optional FORMAT."
  (condition-case nil
      (format-time-string (or format "%Y-%m-%d %H:%M:%S %Z") (date-to-time timestamp))
    (error timestamp)))

(defun pichat-jobs--queued-less-p (a b)
  "Compare run rows A and B by stored instants, not local clock strings."
  (let ((left (get-text-property 0 'pichat-job-queued-at (aref (cadr a) 1)))
        (right (get-text-property 0 'pichat-job-queued-at (aref (cadr b) 1))))
    (cond ((null left) (and right t)) ((null right) nil)
          (t (time-less-p (date-to-time left) (date-to-time right))))))

(defun pichat-jobs--view ()
  "Return the current list's view: `runs' or `jobs'."
  (if (eq pichat-jobs--kind 'jobs) 'jobs 'runs))

(defconst pichat-jobs--views
  '((runs . "Runs") (jobs . "Jobs"))
  "List views in the order TAB cycles through them, with their names.")

(defun pichat-jobs--normalize-view (view)
  "Return the list view that VIEW names: `jobs' for `jobs', else `runs'.
A saved `current' and unknown values mean Runs."
  (if (eq view 'jobs) 'jobs 'runs))

(defun pichat-jobs--set-view (view)
  "Show VIEW in this list without filters or deletion flags.
See `pichat-jobs--views'.  The selection stays.  Leaving Jobs remembers
its row; returning to Jobs restores it."
  (setq view (pichat-jobs--normalize-view view))
  (when (eq pichat-jobs--kind 'jobs)
    (setq pichat-jobs--selection (tabulated-list-get-id)))
  (setq pichat-jobs--kind view
        pichat-jobs--filter nil pichat-jobs--attention-only nil pichat-jobs--chain nil
        pichat-jobs--flags nil)
  ;; Runs opens ordered by what needs you first, not by a column.
  (when (eq view 'runs) (setq tabulated-list-sort-key nil))
  (pichat-jobs-refresh)
  (when (eq view 'jobs) (pichat-jobs--select pichat-jobs--selection)))

(defun pichat-jobs--next-view (&optional backward)
  "Return the view after the current one, or before it with BACKWARD."
  (let* ((views (mapcar #'car pichat-jobs--views))
         (position (seq-position views (pichat-jobs--view))))
    (nth (mod (+ position (if backward -1 1)) (length views)) views)))

(defun pichat-jobs--ordered-runs (owner runs)
  "Return OWNER's RUNS, given newest first, in the default Runs order.
First runs that need attention now, then active runs, then waiting and
scheduled runs in queue order, then every other run, newest first.
Sorting by a column replaces this order."
  (let (attention active waiting others)
    (seq-doseq (run runs)
      (let ((state (plist-get run :state)))
        (cond ((pichat-jobs--attention-p owner run) (push run attention))
              ((member state pichat-job--active-states) (push run active))
              ((member state '("queued" "scheduled")) (push run waiting))
              (t (push run others)))))
    ;; RUNS are newest first, so pushing made each group oldest first.
    (append (nreverse attention) (nreverse active) waiting (nreverse others))))

(defun pichat-jobs--run-entry (run time-format)
  "Return the Runs list entry of RUN, formatting its time with TIME-FORMAT."
  (let ((label (plist-get run :label))
        (title (plist-get (plist-get run :spec) :title))
        (queued (if (pichat-job-conversation-p run)
                    (plist-get run :queued-at) (plist-get run :created-at))))
    (list (plist-get run :id)
          (vector (concat (propertize (pichat-jobs--label run)
                                      'help-echo (and label (concat "Job: " title)))
                          (unless (plist-get run :job-id)
                            (propertize " ·" 'face 'shadow 'help-echo "No saved job")))
                  (propertize
                   (if queued (pichat-jobs--local-time queued time-format) "—")
                   'pichat-job-queued-at queued
                   'help-echo (if queued (pichat-jobs--local-time queued) "Not queued"))
                  (pichat-jobs--status pichat-jobs--owner run)
                  (pichat-jobs--context (plist-get run :spec))))))

(defun pichat-jobs--empty-text ()
  "Return the line explaining an empty list in the current view."
  (substitute-command-keys
   (pcase (pichat-jobs--view)
     ('jobs "No saved jobs.  \\<pichat-jobs-mode-map>\\[pichat-job-new] writes one. \\[pichat-job-definitions] lists job files.")
     (_ (if (or pichat-jobs--filter pichat-jobs--attention-only pichat-jobs--chain)
            "No runs match this filter.  \\<pichat-jobs-mode-map>\\[pichat-jobs-toggle] changes the view."
          "No runs yet.  \\<pichat-jobs-mode-map>\\[pichat-jobs-toggle] shows saved jobs.")))))

(defun pichat-jobs--count (count noun)
  "Return COUNT and NOUN, with a plural s unless COUNT is 1."
  (format "%d %s%s" count noun (if (= count 1) "" "s")))

(defun pichat-jobs--overview-data (store view runs jobs attention chain)
  "Return the overview of this list for `pichat-jobs--overview'.
STORE holds RUNS and JOBS, the records of every run and saved job.
VIEW is the view shown, ATTENTION the number of runs that need attention
among those the job or run chain filter covers (all runs without one)
and CHAIN the members of the run chain filter.  Call this after the
list's entries are set: filtered totals count the rows shown."
  (let* ((shown (length tabulated-list-entries))
         ;; Runs counts runs already; Jobs says that these are runs.
         (needs (lambda (count)
                  (when (> attention 0)
                    (list (cons (propertize
                                 (format "%s %s attention" count
                                         (if (= attention 1) "needs" "need"))
                                 'face 'warning)
                                (propertize (format "! %d" attention)
                                            'face 'warning))))))
         (filter
          (and (eq view 'runs)
               (cond (pichat-jobs--attention-only "Needs attention")
                     (chain
                      (concat "Chain: "
                              (pichat-jobs--label
                               (pichat-job-record store 'runs (car chain)))))
                     (pichat-jobs--filter
                      (concat "Job: "
                              (pichat-jobs--display
                               (plist-get
                                (plist-get
                                 (or (seq-find (lambda (job)
                                                 (equal (plist-get job :id)
                                                        pichat-jobs--filter))
                                               jobs)
                                     (pichat-jobs--latest store pichat-jobs--filter runs))
                                 :spec)
                                :title))))))))
    (list
     :view view
     :filter (and filter (propertize filter 'help-echo filter))
     :totals
     (if (eq view 'jobs)
         (let ((scheduled (seq-count (lambda (job)
                                       (eq (plist-get (plist-get job :schedule) :enabled) t))
                                     jobs)))
           (append (list (list (pichat-jobs--count (length jobs) "job")))
                   (when (> scheduled 0) (list (list (format "%d scheduled" scheduled))))
                   (funcall needs (pichat-jobs--count attention "run"))))
       (cond (pichat-jobs--attention-only
              (list (cons (format "%d of %s" shown
                                  (pichat-jobs--count (length runs) "run"))
                          (format "%d/%d" shown (length runs)))))
             (chain (cons (list (pichat-jobs--count shown "run"))
                          (funcall needs attention)))
             (pichat-jobs--filter
              (cons (cons (format "%d of %s" shown
                                  (pichat-jobs--count (length runs) "run"))
                          (format "%d/%d" shown (length runs)))
                    (funcall needs attention)))
             (t (cons (list (pichat-jobs--count (length runs) "run"))
                      (funcall needs attention))))))))

(defconst pichat-jobs--overview-filter-width 12
  "Cells a long filter keeps in the tab line before totals give way.")

(defun pichat-jobs--overview-choices (totals)
  "Return the texts TOTALS can show, widest first.
See `pichat-jobs--overview' for TOTALS.  Later totals give way first,
each after trying the compact form of the totals that remain."
  (let (choices)
    (dotimes (dropped (length totals))
      (let ((kept (seq-take totals (- (length totals) dropped))))
        (push (mapconcat #'car kept " · ") choices)
        (push (mapconcat (lambda (total) (or (cdr total) (car total))) kept " · ")
              choices)))
    (nreverse choices)))

(defun pichat-jobs--overview-text (overview width)
  "Lay out OVERVIEW in WIDTH display cells, as the tab line shows it.
The views come first, the active one in brackets, then the filter, then
the totals on the right as far as they fit.  A long filter is shortened
to make room for the compact totals, but not below
`pichat-jobs--overview-filter-width' cells.  See `pichat-jobs--overview'."
  (let* ((view (plist-get overview :view))
         (tabs (mapconcat
                (lambda (entry)
                  (if (eq (car entry) view)
                      (propertize (concat "[" (cdr entry) "]") 'face 'bold)
                    (propertize (cdr entry) 'face 'shadow)))
                pichat-jobs--views "  "))
         (filter (plist-get overview :filter))
         (fixed (+ (string-width tabs) (if filter 2 0)))
         (filter-width (if filter (string-width filter) 0))
         (totals (plist-get overview :totals))
         (right-width (lambda (right)
                        (if (string-empty-p right) 0 (+ 2 (string-width right)))))
         (fit (lambda (budget totals)
                (seq-find (lambda (right)
                            (<= (+ fixed (funcall right-width right)) budget))
                          (pichat-jobs--overview-choices totals))))
         ;; The whole filter with totals; else a shortened filter with
         ;; compact totals, which leave it the most room; else the filter.
         (right (or (funcall fit (- width filter-width) totals)
                    (and filter
                         (funcall fit (- width (min filter-width
                                                    pichat-jobs--overview-filter-width))
                                  (mapcar (lambda (total)
                                            (list (or (cdr total) (car total))))
                                          totals)))
                    "")))
    (when filter
      (let ((room (- width fixed (funcall right-width right))))
        (setq filter (and (> room 0)
                          (truncate-string-to-width filter room nil nil "…")))))
    (let ((left (concat tabs (when filter (concat "  " filter)))))
      (truncate-string-to-width
       (if (string-empty-p right) left
         (concat left
                 (make-string (max 2 (- width (string-width left) (string-width right))) ?\s)
                 right))
       width))))

(defun pichat-jobs--tab-line ()
  "Return the tab-line construct of the Jobs list for the window redisplayed."
  ;; Emacs selects each window temporarily while evaluating its tab line.
  ;; Escape literal percent signs because :eval results are mode-line constructs.
  (if pichat-jobs--overview
      (let* ((text (pichat-jobs--overview-text
                    pichat-jobs--overview (window-body-width (selected-window))))
             (line (replace-regexp-in-string "%" "%%" text t t)))
        ;; Style after escaping so the replacement characters get faces too.
        ;; Match the column headings, but fall back to `default' when
        ;; `header-line' leaves the invisible `tab-line' foreground intact.
        (add-face-text-property 0 (length line) 'header-line t line)
        (add-face-text-property 0 (length line) 'default t line)
        line)
    ""))

(defconst pichat-jobs--mode-line-compact-width 60
  "Windows narrower than this many columns show the compact mode line.")

(defun pichat-jobs--mode-line-status ()
  "Return the Jobs list's mode-line status for the window redisplayed.
Show Idle or the active runs and the run limit, then the queued runs,
selected runs and runs flagged for deletion when there are any.  The
selection counts runs this list does not show.  Use only cached
values; see `pichat-jobs--load'."
  ;; Emacs selects each window temporarily while evaluating its mode line.
  (let* ((compact (< (window-total-width) pichat-jobs--mode-line-compact-width))
         (active (or (car pichat-jobs--load) 0))
         (queued (or (cdr pichat-jobs--load) 0))
         (selected (length pichat-jobs--selected))
         (flagged (length pichat-jobs--flags))
         (item (lambda (count full short help)
                 (unless (zerop count)
                   (propertize (format (if compact short full) count)
                               'help-echo (format help count))))))
    (string-join
     (delq nil
           (list (if (zerop active)
                     (propertize "Idle" 'help-echo
                                 (format "No job run active (%d run slots)"
                                         pichat-jobs-max-concurrency))
                   (propertize (format (if compact "%d/%d" "%d/%d active")
                                       active pichat-jobs-max-concurrency)
                               'face 'mode-line-emphasis
                               'help-echo (format "%d of %d run slots in use"
                                                  active pichat-jobs-max-concurrency)))
                 (funcall item queued "%d queued" "Q:%d" "Queued job runs: %d")
                 (funcall item selected "%d selected" "*:%d"
                          "Selected job runs, also those not shown: %d")
                 (funcall item flagged "%d flagged" "D:%d"
                          "Job runs flagged for deletion: %d")))
     "  ")))

(defconst pichat-jobs--work-max-width 40
  "Widest Work column in the run list, in display cells.")

(defconst pichat-jobs--project-allowance 12
  "Cells kept for Project before Work grows into spare room.")

(defun pichat-jobs--work-width (width floor when-width result-width)
  "Return the Work column width for a run list WIDTH cells wide.
Work is at least FLOOR cells.  It grows, up to `pichat-jobs--work-max-width'
cells, into the room that remains after the mark column, When (WHEN-WIDTH
cells), Result (RESULT-WIDTH cells), the gaps between columns and
`pichat-jobs--project-allowance'."
  (let ((spare (- width tabulated-list-padding (1+ floor) (1+ when-width)
                  (1+ result-width) pichat-jobs--project-allowance)))
    (max floor (min pichat-jobs--work-max-width (+ floor (max 0 spare))))))

(defun pichat-jobs-refresh ()
  "Redraw Jobs/Runs using cached records; never dispatch or contact Pi."
  (interactive)
  (let* ((store (pichat-jobs--store))
         (runs (pichat-job-records store 'runs))
         (pichat-jobs--superseded (pichat-jobs--superseded-table runs))
         (view (pichat-jobs--view))
         (windows (get-buffer-window-list (current-buffer) nil t))
         (positions (mapcar
                     (lambda (window)
                       (save-excursion
                         (goto-char (window-point window))
                         (list window (tabulated-list-get-id) (current-column))))
                     windows))
         ;; Rows at point in this view (in any window), and shown rows that
         ;; are selected or flagged, survive the refresh, even when the
         ;; attention filter would now leave them out.  Marks on rows
         ;; this view did not show stay recorded but do not bring the rows
         ;; in.  Choosing a view or filter starts without them.
         (shown (cons view pichat-jobs--attention-only))
         (keep (and (equal shown pichat-jobs--shown)
                    (delq nil (append (list (tabulated-list-get-id))
                                      (mapcar #'cadr positions)
                                      (seq-filter
                                       (lambda (id) (assoc id tabulated-list-entries))
                                       (append pichat-jobs--flags
                                               pichat-jobs--selected))))))
         (width (if windows (apply #'min (mapcar #'window-body-width windows))
                  (window-body-width)))
         (narrow (< width 110))
         (compact (< width 70))
         ;; Below 50 columns only the clock time fits beside the status.
         (tiny (< width 50))
         (title-width (if narrow (max 10 (min 20 (/ width 4))) 24))
         (when-width (cond (tiny 5) (compact 11) (narrow 16) (t 20)))
         (result-width (if compact 18 20))
         (work-width (pichat-jobs--work-width
                      width title-width when-width result-width))
         (jobs (pichat-job-records store 'jobs))
         (scheduled (seq-some (lambda (job) (plist-get job :schedule)) jobs))
         (active (seq-count (lambda (run) (member (plist-get run :state)
                                                 pichat-job--active-states)) runs))
         (attention (seq-count (lambda (run) (pichat-jobs--attention-p pichat-jobs--owner run)) runs))
         (chain (pichat-jobs--chain-members store))
         (in-scope (lambda (run)
                     (and (or (null pichat-jobs--filter)
                              (equal pichat-jobs--filter (plist-get run :job-id)))
                          (or (null chain) (member (plist-get run :id) chain)))))
         ;; The overview counts attention within the job or chain shown.
         (scoped-attention
          (if (and (eq view 'runs) (or pichat-jobs--filter chain))
              (seq-count (lambda (run)
                           (and (funcall in-scope run)
                                (pichat-jobs--attention-p pichat-jobs--owner run)))
                         runs)
            attention)))
    (setq pichat-jobs--last-view view pichat-jobs--shown shown)
    (let ((exists (lambda (id) (seq-find (lambda (run) (equal id (plist-get run :id))) runs))))
      (setq pichat-jobs--flags (and (eq pichat-jobs--kind 'runs)
                                    (seq-filter exists pichat-jobs--flags))
            pichat-jobs--selected (seq-filter exists pichat-jobs--selected)))
    (setq tabulated-list-format
          (if (eq pichat-jobs--kind 'jobs)
              (vconcat (list (list "Job" title-width t))
                       (when scheduled (list '("Schedule" 26 nil)))
                       (list '("Latest run" 20 nil) '("Project" 0 t)))
            (vector (list "Work" work-width t)
                    (list "When" when-width #'pichat-jobs--queued-less-p)
                    (list "Result" result-width nil) '("Project" 0 t))))
    ;; A sort column can disappear when changing tabs or narrowing the view.
    (unless (assoc (car tabulated-list-sort-key) (append tabulated-list-format nil))
      (setq tabulated-list-sort-key nil))
    (setq tabulated-list-entries
          (if (eq pichat-jobs--kind 'jobs)
              (mapcar
               (lambda (job)
                 (let* ((id (plist-get job :id)) (spec (plist-get job :spec))
                        (latest (pichat-jobs--latest store id runs)))
                   (list id (vconcat
                             (list (pichat-jobs--display (plist-get spec :title)))
                             (when scheduled
                               (list (pichat-job-schedule-ui-status (plist-get job :schedule))))
                             (list (if latest (pichat-jobs--status pichat-jobs--owner latest) "Never run")
                                   (pichat-jobs--context spec))))))
               (append jobs nil))
            (let ((format (cond (tiny "%H:%M") (compact "%m-%d %H:%M") (narrow "%Y-%m-%d %H:%M")
                                (t "%Y-%m-%d %H:%M:%S"))))
              (mapcar
               (lambda (run) (pichat-jobs--run-entry run format))
               (pichat-jobs--ordered-runs
                pichat-jobs--owner
                (cl-loop for run in (reverse (append runs nil))
                         when (and (funcall in-scope run)
                                   (or (not pichat-jobs--attention-only)
                                       (pichat-jobs--attention-p pichat-jobs--owner run)
                                       (member (plist-get run :id) keep)))
                         collect run))))))
    (tabulated-list-init-header)
    (setq pichat-jobs--overview
          (pichat-jobs--overview-data store view runs jobs scoped-attention chain))
    (setq pichat-jobs--load
          (cons active (seq-count (lambda (run) (equal (plist-get run :state) "queued"))
                                  runs)))
    (tabulated-list-print t)
    (pichat-jobs--show-marks)
    (unless tabulated-list-entries
      (let ((inhibit-read-only t))
        (save-excursion
          (goto-char (point-max))
          (insert (propertize (pichat-jobs--empty-text) 'face 'shadow) "\n"))))
    ;; Printing remembers buffer point, but erasing the table also moves every
    ;; nonselected window's point marker.  In particular, M-x can trigger a
    ;; resize while the minibuffer is selected, before a row command runs.
    (dolist (position positions)
      (when (cadr position)
        (save-excursion
          (pichat-jobs--select (cadr position))
          (move-to-column (caddr position))
          (set-window-point (car position) (point)))))
    (force-mode-line-update)))

(defun pichat-jobs--chain-members (store)
  "Return the run IDs of the current Runs chain filter in STORE, root first.
Return nil when no chain filters the list.  A chain whose run was deleted
ends the filter instead of showing an empty list."
  (when (and pichat-jobs--chain (eq pichat-jobs--kind 'runs))
    (or (condition-case nil
            (mapcar (lambda (run) (plist-get run :id))
                    (plist-get (pichat-job-chain store pichat-jobs--chain) :members))
          (pichat-job-error nil))
        (setq pichat-jobs--chain nil))))

(defun pichat-jobs--status (owner run)
  "Return the relevant cached execution/result summary of RUN in OWNER.
A run that needs attention now starts with \"! \", and a waiting run says
what it waits for."
  (let ((attention (pichat-jobs--attention-p owner run)))
    (propertize
     (concat
      (when attention "! ")
      (cond ((equal (plist-get run :state) "finished") (pichat-jobs--result run))
            ((equal (plist-get run :state) "queued") (pichat-jobs--waiting-text owner run))
            (t (pichat-jobs--state owner run))))
     'face (cond ((equal (plist-get run :result) "failed") 'error)
                 ((or attention (pichat-jobs--problem-p run)) 'warning)
                 ((equal (plist-get run :result) "completed") 'success)
                 ((equal (plist-get run :result) "cancelled") 'shadow)
                 (t 'default)))))

(defun pichat-jobs-toggle ()
  "Switch between Runs and saved Jobs.
Switching drops filters and deletion flags and keeps the selection;
returning to Jobs restores its row, and Runs returns to its default order."
  (interactive)
  (pichat-jobs--set-view (pichat-jobs--next-view)))

(defun pichat-jobs-toggle-back ()
  "Switch between saved Jobs and Runs, like `pichat-jobs-toggle'."
  (interactive)
  (pichat-jobs--set-view (pichat-jobs--next-view t)))

(defun pichat-jobs-attention (&optional target)
  "Toggle the Runs attention filter for TARGET or the current list.
While the filter stays on, a refresh keeps runs at point, selected runs
and flagged runs that no longer need attention."
  (interactive (list (pichat-jobs--menu-target)))
  (if target (pichat-jobs--action target 'attention)
    (when (eq pichat-jobs--kind 'jobs)
      (setq pichat-jobs--selection (tabulated-list-get-id)))
    (setq pichat-jobs--kind 'runs pichat-jobs--filter nil pichat-jobs--chain nil
          pichat-jobs--attention-only (not pichat-jobs--attention-only))
    (pichat-jobs-refresh)))

(defun pichat-jobs-clear-filters ()
  "Show every run again, dropping the job, run chain and attention filters."
  (interactive)
  (setq pichat-jobs--filter nil pichat-jobs--attention-only nil pichat-jobs--chain nil)
  (pichat-jobs-refresh))

(defun pichat-jobs--job-run (store job-id)
  "Return saved JOB-ID's unfinished run in STORE, else its latest run, or nil.
When the job has several unfinished runs (for example on different
tasks), signal a user error instead of choosing one."
  (let* ((runs (pichat-job-records store 'runs))
         (unfinished (seq-filter (lambda (run)
                                   (and (equal job-id (plist-get run :job-id))
                                        (not (equal (plist-get run :state) "finished"))))
                                 runs)))
    (when (cdr unfinished)
      (user-error "This job has %d unfinished runs. Choose one in Runs"
                  (length unfinished)))
    (or (car unfinished) (pichat-jobs--latest store job-id runs))))

(defun pichat-jobs-goto-blocker ()
  "Go to what the run at point waits for, or to where it needs you.
On a saved job, use its unfinished run, else its latest run; a job with
several unfinished runs asks you to choose one in Runs.  A
run waiting for input opens its chat, where the question is.  A run
waiting for an earlier run of its job, or for the run that holds its
workspace, selects that run's row, or opens its report.  A run waiting
for a free slot selects the first active run, or opens the report of the
longest-running one when the list does not show it.  An uncertain or
failed run, or one whose follow-up did not start, opens its report.  The
echo area says why."
  (interactive nil pichat-jobs-mode)
  (let* ((owner pichat-jobs--owner) (store (pichat-jobs--store))
         (id (pichat-jobs-id-at-point))
         (run (if (eq pichat-jobs--kind 'jobs) (pichat-jobs--job-run store id)
                (pichat-job-record store 'runs id)))
         (state (plist-get run :state))
         (blocking (pichat-jobs--blocking owner run)))
    (unless run (user-error "This job has never run"))
    (cond
     ((equal (pichat-jobs--state owner run) "Needs input")
      (pichat-jobs--open-chat owner (plist-get run :id))
      (message "Answer in this chat"))
     ((memq (car blocking) '(same-job workspace))
      (let ((other (pichat-job-record store 'runs (cdr blocking))))
        (if (and (eq pichat-jobs--kind 'runs)
                 (assoc (cdr blocking) tabulated-list-entries))
            (pichat-jobs--select (cdr blocking))
          (pichat-jobs--show-detail owner 'runs (cdr blocking)))
        (if (eq (car blocking) 'workspace)
            (message "Waiting for %s in workspace %s: %s"
                     (pichat-jobs--label other)
                     (abbreviate-file-name (plist-get (plist-get run :workspace) :root))
                     (pichat-jobs--status owner other))
          (message "Waiting for an earlier run of this job: %s"
                   (pichat-jobs--status owner other)))))
     ((eq (car blocking) 'limit)
      (let* ((active-p (lambda (other) (member (plist-get other :state)
                                               pichat-job--active-states)))
             (row (and (eq pichat-jobs--kind 'runs)
                       (car (seq-find (lambda (entry)
                                        (funcall active-p
                                                 (pichat-job-record store 'runs (car entry))))
                                      tabulated-list-entries))))
             ;; The list may hide every active run (Jobs, or a filtered
             ;; Runs list): then open the longest-running one's report.
             (other (unless row (seq-find active-p (pichat-job-records store 'runs)))))
        (cond (row (pichat-jobs--select row))
              (other (pichat-jobs--show-detail owner 'runs (plist-get other :id))))
        (message "Waiting for a free run slot: %d of %d in use%s"
                 (seq-count active-p (pichat-job-records store 'runs))
                 pichat-jobs-max-concurrency
                 (cond (row ". Point is on the first active run")
                       (other ". Showing an active run")
                       (t "")))))
     ((eq (car blocking) 'ready) (message "Nothing blocks this run"))
     ((equal state "uncertain")
      (pichat-jobs--show-detail owner 'runs (plist-get run :id))
      (message "Inspect what the run did, then use Actions → Release reservation…"))
     ((and (equal state "finished") (pichat-jobs--problem-p run))
      (pichat-jobs--show-detail owner 'runs (plist-get run :id))
      (message "%s" (if (pichat-jobs--attention-p owner run)
                        "Read the result. Actions offers Continue work and Repeat"
                      "An old result: a Repeat or Continue work replaced it, or it is no longer recent")))
     ((equal state "scheduled") (message "Scheduled"))
     ((equal state "finished") (message "Finished"))
     (t (message "%s" (pichat-jobs--state owner run))))))

(defun pichat-jobs-delete ()
  "Confirm deletion of the selected job definition, preserving run history."
  (interactive nil pichat-jobs-mode)
  (unless (and (derived-mode-p 'pichat-jobs-mode) (eq pichat-jobs--kind 'jobs))
    (user-error "Select a job in Jobs first"))
  (pichat-jobs--delete-job pichat-jobs--owner
                           (pichat-jobs-id-at-point)))

(defun pichat-jobs--delete-job (owner id)
  "Confirm deletion of exact saved job ID in OWNER, preserving run history."
  (let* ((store (pichat-job-executor-store owner))
         (job (pichat-job-record store 'jobs id))
         (title (pichat-jobs--display (plist-get (plist-get job :spec) :title))))
    (when (y-or-n-p (format "Delete job ‘%s’? " title))
      (unless (equal job (pichat-job-record store 'jobs id))
        (user-error "Job changed. Review it again before deleting"))
      (pichat-job-delete store id)
      (pichat-job-executor-schedule-refresh owner)
      (pichat-jobs--changed owner)
      (message "Job deleted. Run history preserved"))))

(defun pichat-jobs-delete-run ()
  "Confirm deletion of the exact run at point or in the current run report.
Only finished, unreferenced runs may be deleted.  Evidence and saved session
files are retained."
  (interactive)
  (let ((id (cond
             ((and (derived-mode-p 'pichat-jobs-mode) (eq pichat-jobs--kind 'runs))
              (pichat-jobs-id-at-point))
             ((and (derived-mode-p 'pichat-jobs-detail-mode)
                   (eq (car pichat-jobs--detail) 'runs) (null pichat-jobs--section))
              (cdr pichat-jobs--detail))
             (t (user-error "Select a run in Runs or open its report first")))))
    (pichat-jobs--delete-run pichat-jobs--owner id)))

(defun pichat-jobs--delete-run (owner id)
  "Confirm and delete exact run ID belonging to OWNER."
  (let ((run (pichat-job-record (pichat-job-executor-store owner) 'runs id)))
    (unless (equal (plist-get run :state) "finished")
      (user-error "Only finished runs can be deleted"))
    (when (y-or-n-p
           (format "Delete run ‘%s’? "
                   (pichat-jobs--display (plist-get (plist-get run :spec) :title))))
      (pichat-job-executor-delete-run owner id)
      (message "Run deleted. Evidence and saved session retained"))))

(defun pichat-jobs--delete-chain (owner id)
  "Confirm and delete the whole run chain of run ID belonging to OWNER."
  (let* ((members (append (plist-get (pichat-job-chain (pichat-job-executor-store owner) id)
                                     :members)
                          nil))
         (open (seq-count (lambda (run) (not (equal (plist-get run :state) "finished")))
                          members)))
    (unless (zerop open)
      (user-error "%d run%s in this chain %s not finished. Wait or cancel first"
                  open (if (= open 1) "" "s") (if (= open 1) "is" "are")))
    (when (y-or-n-p
           (format "Delete %d runs? " (length members)))
      (pichat-job-executor-delete-chain owner id (mapcar (lambda (run) (plist-get run :id)) members))
      (message "%d runs deleted. Evidence and saved sessions retained" (length members)))))

;;; Selection

(defun pichat-jobs--run-ids (store)
  "Return a hash table whose keys are the IDs of the job runs in STORE."
  (let ((table (make-hash-table :test #'equal)))
    (seq-doseq (run (pichat-job-records store 'runs))
      (puthash (plist-get run :id) t table))
    table))

(defun pichat-jobs-selected-runs ()
  "Return the IDs of the selected job runs, in the order they were selected.
`pichat-jobs-mark' selects a run, `pichat-jobs-unmark' deselects it.  The
selection is kept while Emacs runs and shared by every Jobs list, report
and command; runs deleted since are left out.  Selecting never starts,
changes or deletes work."
  (when pichat-jobs--selected
    (let ((ids (pichat-jobs--run-ids (pichat-jobs-store))))
      (setq pichat-jobs--selected
            (seq-filter (lambda (id) (gethash id ids)) pichat-jobs--selected)))))

(defun pichat-jobs--run-at-point ()
  "Return the job run ID of this Jobs row, run report or run chain line.
Return nil elsewhere.  Signal a `user-error' in the saved Jobs view,
whose rows are jobs."
  (cond ((derived-mode-p 'pichat-jobs-mode)
         (when (eq pichat-jobs--kind 'jobs)
           (user-error "These rows are saved jobs. TAB shows job runs"))
         (tabulated-list-get-id))
        ((eq (car pichat-jobs--detail) 'chain)
         (get-text-property (point) 'pichat-job-run-id))
        ((and (derived-mode-p 'pichat-jobs-detail-mode)
              (eq (car pichat-jobs--detail) 'runs) (null pichat-jobs--section))
         (cdr pichat-jobs--detail))))

(defun pichat-jobs--run-for-command (prompt &optional predicate)
  "Return the job run at point or of this report, else read one.
Read it with PROMPT among the runs whose record satisfies PREDICATE."
  (or (pichat-jobs--run-at-point) (pichat-jobs-read-run prompt predicate)))

(defun pichat-jobs-target-runs (&optional prompt)
  "Return the IDs of the job runs a command acts on.
These are the selected runs (see `pichat-jobs-selected-runs'), else the
run at point in Jobs or in this report, else one run read with PROMPT."
  (or (pichat-jobs-selected-runs)
      (list (pichat-jobs--run-for-command (or prompt "Job run: ")))))

(defun pichat-jobs--existing-run (id)
  "Return job run ID's record, or signal a `user-error' when it is gone."
  (condition-case nil (pichat-job-record (pichat-jobs-store) 'runs id)
    (pichat-job-error (user-error "Job run deleted. Refresh the list"))))

(defun pichat-jobs--marks-changed ()
  "Redraw the selection and deletion tags of every Jobs list."
  (dolist (buffer (buffer-list))
    (with-current-buffer buffer
      (when (derived-mode-p 'pichat-jobs-mode) (pichat-jobs--show-marks)))))

(defun pichat-jobs--advance (id)
  "Move to the next row when point is on the row of job run ID in a list."
  (when (and (derived-mode-p 'pichat-jobs-mode) (equal id (tabulated-list-get-id)))
    (forward-line 1)))

;;;###autoload
(defun pichat-jobs-mark (id)
  "Select job run ID: the run at point or in this report, else one you choose.
Selecting marks one run, not its run chain, and starts, changes or
deletes nothing; Jobs lists show it with \"*\".  Commands such as
`pichat-jobs-copy-answers' act on the selected runs.  To delete runs,
flag them with `pichat-jobs-flag'."
  (interactive (list (pichat-jobs--run-for-command "Select run: ")))
  (pichat-jobs--existing-run id)
  (unless (member id pichat-jobs--selected)
    (setq pichat-jobs--selected (append pichat-jobs--selected (list id))))
  (pichat-jobs--marks-changed)
  (pichat-jobs--advance id)
  (message "%s selected" (pichat-jobs--runs-count (length (pichat-jobs-selected-runs)))))

;;;###autoload
(defun pichat-jobs-unmark (id)
  "Deselect job run ID: the run at point or in this report, else one you choose.
In a Jobs list, also remove the deletion flag of ID's run chain."
  (interactive
   (list (pichat-jobs--run-for-command
          "Deselect run: " (lambda (run) (member (plist-get run :id) pichat-jobs--selected)))))
  (setq pichat-jobs--selected (remove id pichat-jobs--selected))
  (when (and (derived-mode-p 'pichat-jobs-mode) pichat-jobs--flags)
    (setq pichat-jobs--flags
          (seq-difference pichat-jobs--flags
                          (or (car (condition-case nil
                                       (pichat-jobs--chain-deletable (pichat-jobs--store) id)
                                     (pichat-job-error nil)))
                              (list id)))))
  (pichat-jobs--marks-changed)
  (pichat-jobs--advance id))

(defun pichat-jobs-unmark-all (&optional target)
  "Deselect every job run and remove this list's deletion flags.
TARGET is an Actions target; see `pichat-jobs-actions-target'."
  (interactive (list (pichat-jobs--menu-target)))
  (if target (pichat-jobs--action target 'unmark-all)
    (setq pichat-jobs--selected nil)
    (when (derived-mode-p 'pichat-jobs-mode) (setq pichat-jobs--flags nil))
    (pichat-jobs--marks-changed)
    (message "Selection and deletion flags cleared")))

(defun pichat-jobs-run-answer (id)
  "Return the answer Markdown captured for job run ID, or nil.
Read it from the run's evidence, without starting Jobs or Pi.  A run
that is gone, has no evidence or a blank answer has none."
  (let* ((store (pichat-jobs-store))
         (run (condition-case nil (pichat-job-record store 'runs id) (pichat-job-error nil)))
         (digest (plist-get run :evidence))
         (answer (and digest
                      (condition-case nil
                          (plist-get (pichat-job-evidence-read store digest) :response)
                        (error nil)))))
    (and (stringp answer) (not (string-blank-p answer)) answer)))

;;;###autoload
(defun pichat-jobs-copy-answers (ids)
  "Copy the answers of the job runs IDS to the kill ring.
Each answer follows a heading with its run's label and ID, in the order
of IDS.  Interactively, IDS are the selected runs, else the run at point
or in this report, else one you choose.  Runs without a captured answer
are left out and counted in the echo area."
  (interactive (list (pichat-jobs-target-runs "Copy the answer of run: ")))
  (let ((store (pichat-jobs-store)) parts (missing 0))
    (dolist (id ids)
      (if-let* ((answer (pichat-jobs-run-answer id)))
          (push (format "# %s (%s)\n\n%s"
                        (pichat-jobs--label (pichat-job-record store 'runs id)) id
                        (string-trim answer))
                parts)
        (cl-incf missing)))
    (unless parts
      (user-error "No captured answer in %s" (pichat-jobs--runs-count (length ids))))
    (kill-new (mapconcat #'identity (reverse parts) "\n\n"))
    (message "Copied %d answer%s%s" (length parts) (if (cdr parts) "s" "")
             (if (zerop missing) ""
               (format ". %s without an answer left out" (pichat-jobs--runs-count missing))))))

(defun pichat-jobs--candidate (label id)
  "Return the completion candidate of a job or job run: \"LABEL (ID)\"."
  (format "%s (%s)" label id))

(defun pichat-jobs-candidate-id (candidate)
  "Return the job or job run ID that completion CANDIDATE names, or nil.
CANDIDATE comes from `pichat-jobs-read-run' or `pichat-jobs-read-job':
the ID is in its final parentheses."
  (and (string-match "(\\([^()]+\\))\\'" candidate)
       (match-string 1 candidate)))

(defun pichat-jobs--run-annotation (run superseded)
  "Return the completion annotation of job RUN: status, job and time.
SUPERSEDED is the table of `pichat-jobs--superseded-table'."
  (let ((owner pichat-jobs--executor) (pichat-jobs--superseded superseded))
    (pichat-completion-annotation
     (if owner (substring-no-properties (pichat-jobs--status owner run))
       (if (equal (plist-get run :state) "finished") (pichat-jobs--result run)
         (capitalize (plist-get run :state))))
     (when (plist-get run :label)
       (pichat-jobs--display (plist-get (plist-get run :spec) :title)))
     (pichat-jobs--short-time (or (plist-get run :finished-at) (plist-get run :created-at))))))

(defun pichat-jobs-read-run (prompt &optional predicate)
  "Read a job run with PROMPT and return its ID.
Offer the job runs of `pichat-jobs-file', newest first, or those whose
record satisfies PREDICATE.  A candidate is the run's label and ID,
annotated with its status, job and time.  The completion category is
`pichat-job-run'; the history is `pichat-job-run-history'."
  (let* ((runs (reverse (append (pichat-job-records (pichat-jobs-store) 'runs) nil)))
         (superseded (pichat-jobs--superseded-table runs))
         (choices (cl-loop for run in runs
                           when (or (null predicate) (funcall predicate run))
                           collect (cons (pichat-jobs--candidate (pichat-jobs--label run)
                                                                 (plist-get run :id))
                                         run))))
    (unless choices (user-error "No job runs to choose from"))
    (let ((choice (pichat-completing-read
                   prompt choices 'pichat-job-run
                   :annotation (lambda (candidate)
                                 (when-let* ((run (cdr (assoc candidate choices))))
                                   (pichat-jobs--run-annotation run superseded)))
                   :require-match t :history 'pichat-job-run-history)))
      (or (plist-get (cdr (assoc choice choices)) :id)
          (user-error "Choose a job run")))))

(defun pichat-jobs-read-job (prompt &optional predicate)
  "Read a saved job with PROMPT and return its ID.
Offer the saved jobs of `pichat-jobs-file', or those whose record
satisfies PREDICATE.  A candidate is the job's name and ID, annotated
with its workspace and model.  The completion category is `pichat-job';
the history is `pichat-job-history'."
  (let* ((jobs (seq-filter (lambda (job) (or (null predicate) (funcall predicate job)))
                           (append (pichat-job-records (pichat-jobs-store) 'jobs) nil)))
         (choices (mapcar (lambda (job)
                            (cons (pichat-jobs--candidate
                                   (pichat-jobs--display (plist-get (plist-get job :spec) :title))
                                   (plist-get job :id))
                                  (plist-get job :id)))
                          jobs)))
    (unless choices (user-error "No saved jobs to choose from"))
    (let ((choice (pichat-completing-read
                   prompt choices 'pichat-job
                   :annotation (lambda (candidate)
                                 (pichat-jobs--job-annotation (cdr (assoc candidate choices)) jobs))
                   :require-match t :history 'pichat-job-history)))
      (or (cdr (assoc choice choices)) (user-error "Choose a saved job")))))

;;;###autoload
(defun pichat-jobs-open-run (id)
  "Open the report of job run ID, chosen by completion.
Completion offers every job run, newest first, by its label and ID.
Opening a report starts Jobs if needed, but never starts work."
  (interactive (progn (pichat-jobs--engine) (list (pichat-jobs-read-run "Open run: "))))
  (pichat-jobs--existing-run id)
  (pichat-jobs--show-detail (pichat-jobs--engine) 'runs id))

;;;###autoload
(defun pichat-jobs-open-job (id)
  "Open the report of saved job ID, chosen by completion.
Opening a report starts Jobs if needed, but never starts work."
  (interactive (progn (pichat-jobs--engine) (list (pichat-jobs-read-job "Open job: "))))
  (pichat-jobs--show-detail (pichat-jobs--engine) 'jobs id))

;;;###autoload
(defun pichat-jobs-cancel (id)
  "Cancel job run ID after confirmation.
ID is the run at point or in this report, else one you choose among the
runs that can be cancelled.  Cancelling a run never cancels the run it
waits for or the runs of its run chain."
  (interactive
   (list (pichat-jobs--run-for-command
          "Cancel run: " (lambda (run) (pichat-jobs--cancellable-p (pichat-jobs--engine) run)))))
  (let ((owner (pichat-jobs--engine)))
    (unless (pichat-jobs--cancellable-p owner (pichat-jobs--existing-run id))
      (user-error "This run is not queued or running. Nothing to cancel"))
    (pichat-jobs--cancel owner id)))

;;; Deletion flags

(defun pichat-jobs--show-marks ()
  "Show selection and deletion tags on the printed job run rows.
A flagged row shows \"D\", a selected one \"*\".  Update the counts in
the mode line, which include runs not shown."
  (when (eq pichat-jobs--kind 'runs)
    (save-excursion
      (goto-char (point-min))
      (while (not (eobp))
        (when-let* ((id (tabulated-list-get-id)))
          (tabulated-list-put-tag (cond ((member id pichat-jobs--flags) "D")
                                        ((member id pichat-jobs--selected) "*")
                                        (t " "))))
        (forward-line 1))))
  ;; The mode line counts selected and flagged runs, also those not shown.
  (force-mode-line-update))

(defun pichat-jobs--chain-deletable (store id)
  "Return (IDS . BLOCKER) for the run chain of run ID in STORE.
BLOCKER is nil when the whole chain can be deleted, `unfinished' when a
member is not finished and `scheduled' when a schedule's last occurrence is
a member."
  (let* ((members (append (plist-get (pichat-job-chain store id) :members) nil))
         (ids (mapcar (lambda (run) (plist-get run :id)) members)))
    (cons ids
          (cond ((seq-some (lambda (run) (not (equal (plist-get run :state) "finished"))) members)
                 'unfinished)
                ((seq-some (lambda (job)
                             (member (plist-get (plist-get (plist-get job :schedule) :last) :run-id)
                                     ids))
                           (pichat-job-records store 'jobs))
                 'scheduled)))))

(defun pichat-jobs--flags-buffer ()
  "Signal unless the current buffer is a Jobs list of job runs."
  (unless (and (derived-mode-p 'pichat-jobs-mode) (eq pichat-jobs--kind 'runs))
    (user-error "Deletion flags apply to job runs. Press TAB to list them")))

(defun pichat-jobs-flag ()
  "Flag the run at point, with its whole run chain, for deletion.
\\<pichat-jobs-mode-map>\\[pichat-jobs-delete-flagged] deletes the flagged runs after confirmation.
A chain with an unfinished run, or with a schedule's last occurrence,
cannot be flagged.  Flags belong to this list and end when its view
changes; they leave the selection alone."
  (interactive nil pichat-jobs-mode)
  (pichat-jobs--flags-buffer)
  (let* ((id (pichat-jobs-id-at-point))
         (chain (pichat-jobs--chain-deletable (pichat-jobs--store) id)))
    (pcase (cdr chain)
      ('unfinished (user-error "Run chain has unfinished runs. Cannot flag it"))
      ('scheduled (user-error "A schedule's last occurrence is in this run chain. Cannot flag it")))
    (setq pichat-jobs--flags (seq-union pichat-jobs--flags (car chain)))
    (pichat-jobs--show-marks)
    (forward-line 1)
    (message "Flagged %s for deletion" (pichat-jobs--runs-count (length (car chain)) t))))

(defun pichat-jobs--runs-count (count &optional chain)
  "Return \"COUNT run(s)\", noting a run chain when CHAIN and COUNT > 1."
  (format "%d run%s%s" count (if (= count 1) "" "s")
          (if (and chain (> count 1)) " (run chain)" "")))

(defun pichat-jobs-flag-old-runs (days &optional all)
  "Flag Completed runs finished more than DAYS days ago among the shown rows.
With prefix argument ALL, flag runs with any finished result.  A run chain
is flagged only when every member qualifies; chains with an unfinished run,
a schedule's last occurrence, or a newer or non-matching run are skipped.
Nothing is deleted until you delete the flagged runs."
  (interactive (list (read-number "Flag runs older than (days): " 30
                                  'pichat-job-age-history)
                     current-prefix-arg))
  (pichat-jobs--flags-buffer)
  (when (< days 0) (user-error "Days must not be negative"))
  (let* ((store (pichat-jobs--store))
         (cutoff (- (float-time) (* days 86400)))
         (runs (make-hash-table :test #'equal))
         (seen (make-hash-table :test #'equal))
         (flagged 0) (chains 0) (blocked 0) (mixed 0))
    (seq-doseq (run (pichat-job-records store 'runs)) (puthash (plist-get run :id) run runs))
    (cl-flet ((old-p (id)
                (let ((run (gethash id runs)))
                  (and (equal (plist-get run :state) "finished")
                       (or all (equal (plist-get run :result) "completed"))
                       (time-less-p (date-to-time (or (plist-get run :finished-at)
                                                      (plist-get run :created-at)))
                                    cutoff)))))
      (dolist (entry tabulated-list-entries)
        (let ((id (car entry)))
          (when (and (not (gethash id seen)) (not (member id pichat-jobs--flags)) (old-p id))
            (let ((chain (pichat-jobs--chain-deletable store id)))
              (dolist (member (car chain)) (puthash member t seen))
              (cond ((cdr chain) (cl-incf blocked))
                    ((not (seq-every-p #'old-p (car chain))) (cl-incf mixed))
                    (t (setq pichat-jobs--flags (seq-union pichat-jobs--flags (car chain)))
                       (cl-incf chains)
                       (cl-incf flagged (length (car chain))))))))))
    (pichat-jobs--show-marks)
    (message "Flagged %s in %d chain%s%s" (pichat-jobs--runs-count flagged) chains
             (if (= chains 1) "" "s")
             (if (zerop (+ blocked mixed)) ""
               (format ". Skipped %d chain%s with unfinished, scheduled, newer or other runs"
                       (+ blocked mixed) (if (= (+ blocked mixed) 1) "" "s"))))))

(define-obsolete-function-alias 'pichat-jobs-mark-old-runs
  #'pichat-jobs-flag-old-runs "2026-12-13"
  "Old runs are flagged for deletion; marks only select runs.")

(defun pichat-jobs-delete-flagged (&optional target)
  "Delete the runs flagged for deletion in this list, after confirmation.
The question counts flagged runs that the list does not show.  Selected
runs that are not flagged stay.  Then offer to remove evidence files no
remaining run references.  TARGET is an Actions target; see
`pichat-jobs-actions-target'."
  (interactive (list (pichat-jobs--menu-target)))
  (if target (pichat-jobs--action target 'delete-flagged)
    (pichat-jobs--flags-buffer)
    (pichat-jobs--delete-flagged pichat-jobs--owner)))

(define-obsolete-function-alias 'pichat-jobs-delete-marked
  #'pichat-jobs-delete-flagged "2026-12-13"
  "Flag runs with `pichat-jobs-flag' (d); marks (m) only select runs.")

(defun pichat-jobs--delete-flagged (owner)
  "Delete the current Jobs list's flagged runs belonging to OWNER."
  (let* ((store (pichat-job-executor-store owner))
         (ids pichat-jobs--flags)
         (hidden (seq-count (lambda (id) (not (assoc id tabulated-list-entries))) ids))
         (buffer (current-buffer)))
    (unless ids
      (user-error "%s"
                  (substitute-command-keys
                   (if (pichat-jobs-selected-runs)
                       "No runs flagged for deletion. \\<pichat-jobs-mode-map>\\[pichat-jobs-mark] only selects, \\[pichat-jobs-flag] flags"
                     "No runs flagged for deletion. \\<pichat-jobs-mode-map>\\[pichat-jobs-flag] flags one"))))
    ;; A chain can grow after flagging; deleting part of it is refused anyway.
    (dolist (id ids)
      (let ((chain (condition-case nil (pichat-jobs--chain-deletable store id)
                     (pichat-job-error (user-error "A flagged run was deleted. Flag again")))))
        (unless (and (null (cdr chain)) (null (seq-difference (car chain) ids)))
          (user-error "A flagged run chain changed. Unflag it and flag it again"))))
    (when (y-or-n-p (format "Delete %s%s? " (pichat-jobs--runs-count (length ids))
                            (if (zerop hidden) "" (format " (%d not shown)" hidden))))
      (let ((digests (delete-dups
                      (delq nil (mapcar (lambda (id)
                                          (plist-get (pichat-job-record store 'runs id) :evidence))
                                        ids)))))
        (pichat-job-executor-delete-runs owner ids)
        (when (buffer-live-p buffer)
          (with-current-buffer buffer
            (setq pichat-jobs--flags nil)
            (pichat-jobs--show-marks)))
        (message "Deleted %s" (pichat-jobs--runs-count (length ids)))
        (when digests
          (pichat-jobs--remove-evidence store digests))))))

(defun pichat-jobs--remove-evidence (store &optional digests)
  "Offer to remove STORE's unreferenced evidence; return the files removed.
With DIGESTS, consider only those files.  Files referenced by a remaining
run, not named by a digest or modified in the last hour are kept."
  (let* ((files (pichat-job-evidence-unreferenced store digests))
         (bytes (apply #'+ (mapcar #'cdr files))))
    (when (and files
               (y-or-n-p (format "Remove %s of evidence? "
                                 (file-size-human-readable bytes 'si " " "B"))))
      (let ((removed (pichat-job-evidence-remove store (mapcar #'car files))))
        (message "Removed %d evidence file%s" (length removed)
                 (if (= (length removed) 1) "" "s"))
        removed))))

;;;###autoload
(defun pichat-jobs-collect-evidence ()
  "Offer to remove run evidence files that no job run references.
Keeps files not named by a digest and files modified in the last hour."
  (interactive)
  (let ((store (pichat-job-executor-store (pichat-jobs--engine))))
    (unless (pichat-jobs--remove-evidence store)
      (unless (pichat-job-evidence-unreferenced store)
        (message "No unreferenced evidence")))))

(defun pichat-jobs-history (&optional target)
  "Show job runs for TARGET or the selected saved job."
  (interactive (list (pichat-jobs--menu-target)))
  (if target (pichat-jobs--action target 'history)
    (unless (eq pichat-jobs--kind 'jobs) (user-error "Select a job in Jobs first"))
    (setq pichat-jobs--selection (pichat-jobs-id-at-point)
          pichat-jobs--filter pichat-jobs--selection
          pichat-jobs--attention-only nil pichat-jobs--chain nil pichat-jobs--kind 'runs)
    (pichat-jobs-refresh)))

(defun pichat-jobs--resize (_window)
  "Adapt this list or report to its new window width, from cached state only.
The Jobs modes run this buffer-locally from `window-size-change-functions',
with the view's buffer current."
  (cond ((derived-mode-p 'pichat-jobs-mode) (pichat-jobs-refresh))
        ((and pichat-jobs--detail (derived-mode-p 'pichat-jobs-detail-mode))
         (pichat-jobs--render-detail))))

(defun pichat-jobs--changed (owner)
  "Refresh existing cached views belonging to OWNER, without selecting them.
The Jobs list and reports add this to `pichat-job-executor-changed-functions'
when they open."
  (dolist (buffer (buffer-list))
    (with-current-buffer buffer
      (when (eq pichat-jobs--owner owner)
        (cond ((derived-mode-p 'pichat-jobs-mode) (pichat-jobs-refresh))
              ((and pichat-jobs--detail (derived-mode-p 'pichat-view-mode))
               (pichat-jobs--render-detail)))))))

(defvar pichat-jobs-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map tabulated-list-mode-map)
    (define-key map (kbd "TAB") #'pichat-jobs-toggle)
    (define-key map (kbd "<tab>") #'pichat-jobs-toggle)
    (define-key map (kbd "<backtab>") #'pichat-jobs-toggle-back)
    (define-key map (kbd "S-TAB") #'pichat-jobs-toggle-back)
    (define-key map (kbd "S-<tab>") #'pichat-jobs-toggle-back)
    (define-key map (kbd "b") #'pichat-jobs-goto-blocker)
    (define-key map (kbd "l") #'pichat-jobs-chain)
    (define-key map (kbd "C-o") #'pichat-jobs-preview)
    (define-key map (kbd "+") #'pichat-job-new)
    (define-key map (kbd "i") #'pichat-job-definitions)
    (define-key map (kbd "RET") #'pichat-jobs-details)
    (define-key map (kbd "r") #'pichat-jobs-run)
    (define-key map (kbd "e") #'pichat-jobs-edit)
    (define-key map (kbd "R") #'pichat-jobs-release-reservation)
    (define-key map (kbd "h") #'pichat-jobs-history)
    (define-key map (kbd "a") #'pichat-jobs-actions)
    (define-key map (kbd "f") #'pichat-jobs-attention)
    (define-key map (kbd "m") #'pichat-jobs-mark)
    (define-key map (kbd "d") #'pichat-jobs-flag)
    (define-key map (kbd "u") #'pichat-jobs-unmark)
    (define-key map (kbd "U") #'pichat-jobs-unmark-all)
    (define-key map (kbd "x") #'pichat-jobs-delete-flagged)
    (define-key map (kbd "w") #'pichat-jobs-copy-answers)
    (define-key map (kbd "j") #'pichat-jobs-open-run)
    (define-key map (kbd "k") #'pichat-jobs-cancel)
    (define-key map (kbd "g") #'revert-buffer)
    map))
(defconst pichat-jobs--buffer-name (pichat-buffer-name "Jobs")
  "Name of the Jobs and Runs list buffer.")

(define-derived-mode pichat-jobs-mode tabulated-list-mode "PiChat Jobs"
  "Inspect saved jobs and job runs without starting work.

\\<pichat-jobs-mode-map>The list has two views.  Runs lists every job run: first those
that need you (marked \"!\"), then active runs, then waiting runs in queue
order, then all others, newest first.  Sorting by a column replaces that
order.  Jobs lists saved jobs.  \\[pichat-jobs-toggle] or \\[pichat-jobs-toggle-back] switches
between them, and Jobs reopens in the view you chose last.  The tab line
above the column headings names the view, any filter and the totals.
The mode line shows the active and queued runs and how many runs are
selected or flagged.

\\[pichat-jobs-details] opens the row at point.
\\[pichat-jobs-goto-blocker] goes to what the run waits for, or to its question.
\\[pichat-jobs-chain] opens the run chain the run belongs to.
\\[pichat-jobs-actions] opens Actions for it, and \\[pichat-jobs-attention]
filters job runs that need attention now.
\\[pichat-jobs-open-run] opens another run's report, chosen by completion.
\\[pichat-jobs-cancel] cancels a queued or running run after confirmation.

Marks select job runs, flags delete them, as in Dired.
\\[pichat-jobs-mark] selects one run (tag *), not its run chain, and
\\[pichat-jobs-copy-answers] copies the selected runs' answers.  The selection stays
while Emacs runs, also in other views and reports.  \\[pichat-jobs-flag] flags a run
with its run chain for deletion (tag D), and \\[pichat-jobs-delete-flagged] deletes only
flagged runs, after confirmation.  \\[pichat-jobs-unmark] removes both from the run at
point and \\[pichat-jobs-unmark-all] from all runs.
\\[pichat-jobs-release-reservation] releases an uncertain job run's slot
after you enter an inspection note.

\\{pichat-jobs-mode-map}"
  (setq-local revert-buffer-function
              (lambda (&rest _) (pichat-jobs-refresh)))
  (setq-local pichat-view-display-category 'pichat-jobs)
  (add-hook 'window-size-change-functions #'pichat-jobs--resize nil t)
  (add-hook 'pichat-job-executor-changed-functions #'pichat-jobs--changed)
  (setq tabulated-list-padding 1)
  ;; The tab line above the sortable column headings shows the view, filter
  ;; and totals.  It is this buffer's own: `global-tab-line-mode' leaves the
  ;; buffer alone, and other buffers keep the user's tab-line settings.
  (setq-local tab-line-exclude t)
  (setq-local tab-line-format '(:eval (pichat-jobs--tab-line)))
  ;; Keep native sortable column headings above the rows, with the compact
  ;; overview/filter always visible below rather than replacing those headings.
  ;; As in chats, the mode line names the buffer and shows the run state;
  ;; the tab line has the view, filter and attention.
  (setq-local mode-line-format
              '(" " mode-line-buffer-identification
                "  " (:eval (pichat-jobs--mode-line-status)))))

;;;###autoload
(defun pichat-jobs ()
  "Open the Jobs view; initialize the store once, without replaying old work.
Preserve the caller's directory for project-aware commands in the view."
  (interactive)
  (let ((directory default-directory)
        (owner (pichat-jobs--engine)))
    (pichat-view-pop-to-buffer (get-buffer-create pichat-jobs--buffer-name)
                               'pichat-jobs)
    (unless (derived-mode-p 'pichat-jobs-mode)
      (pichat-jobs-mode)
      (setq pichat-jobs--kind (pichat-jobs--normalize-view
                               (or pichat-jobs--last-view pichat-jobs-initial-view))))
    (setq-local default-directory directory)
    (setq pichat-jobs--owner owner)
    (pichat-jobs-refresh)))

(defun pichat-jobs-run (&optional target)
  "Run TARGET or the selected saved job without changing its schedule.
Choose a local project for a global job.  Ask for run input when the
job declares a prompt.  A job with one run
per workspace asks which jj workspace of its repository to use."
  (interactive (list (pichat-jobs--menu-target)))
  (if target (pichat-jobs--action target 'run)
    (unless (eq pichat-jobs--kind 'jobs) (user-error "Use Repeat this run from run details"))
    (let* ((id (pichat-jobs-id-at-point))
           (owner pichat-jobs--owner)
           (run-id (condition-case err (pichat-jobs--run-saved owner id)
                     ;; The task already has a run: show it, start nothing.
                     (pichat-job-duplicate
                      (pichat-jobs--show-detail owner 'runs (nth 2 err))
                      (message "%s" (cadr err))
                      nil))))
      (when run-id
        (let ((run (pichat-job-record (pichat-jobs--store) 'runs run-id)))
          (message "PiChat job queued%s%s. Your current chat is unchanged"
                   (if (plist-get run :task)
                       (concat " for " (pichat-jobs--label run))
                     "")
                   (if-let* ((workspace (plist-get run :workspace)))
                       (concat " in " (abbreviate-file-name (plist-get workspace :root)))
                     "")))))))

(defun pichat-jobs--read-input (spec &optional initial)
  "Read run input for SPEC when it declares a prompt, else return nil.
INITIAL prefills the minibuffer.  Blank or oversized input is refused here,
before anything is queued; the store checks it again."
  (when-let* ((prompt (plist-get spec :input)))
    (let ((input (read-string (format "%s: " prompt) initial
                              'pichat-job-input-history)))
      (when (string-blank-p input)
        (user-error "This job needs run input. Nothing queued"))
      (when (> (length input) pichat-job-input-max-length)
        (user-error "Run input exceeds %d characters. Nothing queued"
                    pichat-job-input-max-length))
      input)))

;;;###autoload
(defun pichat-jobs-run-in-project ()
  "Choose a saved global job to run in this buffer's local project."
  (interactive)
  (let* ((root (and (not (file-remote-p default-directory)) (pichat-project-root)))
         (project (pichat-job-project root))
         (owner (pichat-jobs-executor t))
         (id (pichat-jobs-read-job
              "Global job: "
              (lambda (job) (plist-get (plist-get (plist-get job :spec) :configuration) :portable)))))
    (pichat-jobs--run-saved owner id project)))

(defun pichat-jobs--run-saved (owner id &optional binding)
  "Queue saved job ID in OWNER with optional project BINDING and return its run ID.
Ask for run input only when the job declares a prompt, and for the
workspace when it allows one run per workspace.  A job with a task
adapter asks its adapter for the task instead, when it has a reader;
another unfinished run on that task signals `pichat-job-duplicate'."
  (let* ((store (pichat-job-executor-store owner))
         (saved (pichat-job-record store 'jobs id))
         (project (when (plist-get (plist-get (plist-get saved :spec) :configuration) :portable)
                    (or binding (pichat-job-project (project-prompt-project-dir)))))
         (job (pichat-job-bind saved project))
         (spec (plist-get job :spec))
         (task (pichat-job-task-adapter job "work"))
         ;; Refuse before asking anything when the job cannot run now.
         (_ (when-let* ((pending (pichat-job-conflicting-run store id nil task)))
              (user-error "This job already has an unfinished run (%s). Wait for it or cancel it"
                          (pichat-jobs--status owner pending))))
         (directory (when (and (not task) (not project) (equal (pichat-job-concurrency spec) "workspace"))
                      (pichat-jobs--read-workspace owner spec)))
         (input (or (and task (pichat-job-task-read job))
                    (pichat-jobs--read-input spec))))
    (pichat-job-executor-submit-options
     owner (append (list :job-id id :input input)
                   (when project (list :project project))
                   (when directory (list :directory directory))))))

(defun pichat-jobs--workspace-roots (identity)
  "Return the roots of the jj workspaces of IDENTITY's repository.
Ask jj without snapshotting any working copy, and keep only directories
whose own jj metadata names the same repository.  IDENTITY's root comes
first.  Without jj, return only that root."
  (let ((own (plist-get identity :root)) others)
    (when-let* ((jj (executable-find "jj")))
      (with-temp-buffer
        (let ((default-directory (plist-get identity :root)))
          (when (eql 0 (ignore-errors
                         (call-process jj nil '(t nil) nil "workspace" "list"
                                       "--ignore-working-copy" "--color=never"
                                       "-T" "self.root() ++ \"\\n\"")))
            (dolist (line (split-string (buffer-string) "\n" t))
              (when-let* ((other (ignore-errors (pichat-job-workspace-identity line))))
                (when (and (equal (plist-get other :repository) (plist-get identity :repository))
                           (not (equal (plist-get other :root) own)))
                  (cl-pushnew (plist-get other :root) others :test #'equal))))))))
    (cons own (nreverse others))))

(defun pichat-jobs--workspace-holder (owner root)
  "Return the unfinished run in OWNER that holds or waits for workspace ROOT.
Only runs with one run per workspace hold it."
  (seq-find (lambda (run)
              (and (not (equal (plist-get run :state) "finished"))
                   (equal root (plist-get (plist-get run :workspace) :root))))
            (pichat-job-records (pichat-job-executor-store owner) 'runs)))

(defun pichat-jobs--read-workspace (owner spec)
  "Read the workspace for one run of saved SPEC in OWNER; return its root.
Offer the jj workspaces of SPEC's repository, its own first and as the
default, annotated with the run that holds each.  The store runs it in
SPEC's subdirectory of the chosen workspace, verifies the choice again
when queuing and before the run starts, and refuses a subdirectory that
leads out of the chosen workspace."
  (let* ((own (condition-case err (pichat-job-workspace-identity (plist-get spec :directory))
                (pichat-job-workspace-error (user-error "%s" (cadr err)))))
         (roots (mapcar #'abbreviate-file-name (pichat-jobs--workspace-roots own)))
         (choice (pichat-completing-read
                  "Workspace for this run: " roots 'file
                  :annotation
                  (lambda (candidate)
                    (pichat-completion-annotation
                     (when (equal candidate (car roots)) "the job's workspace")
                     (when-let* ((run (pichat-jobs--workspace-holder
                                       owner (file-name-as-directory
                                              (expand-file-name candidate)))))
                       (concat "busy: " (pichat-jobs--label run)))))
                  :history 'pichat-job-workspace-history :default (car roots)))
         (chosen (condition-case err
                     (pichat-job-workspace-identity
                      (expand-file-name (if (string-blank-p choice) (car roots) choice)))
                   (pichat-job-workspace-error (user-error "%s" (cadr err))))))
    (plist-get chosen :root)))

(defun pichat-jobs-edit (&optional target)
  "Edit TARGET or the selected saved job without changing its history."
  (interactive (list (pichat-jobs--menu-target)))
  (if target (pichat-jobs--action target 'edit)
    (unless (eq pichat-jobs--kind 'jobs) (user-error "Select a saved job to edit"))
    (let ((job (pichat-job-record (pichat-jobs--store) 'jobs
                                 (pichat-jobs-id-at-point))))
      (pichat-job--edit-saved pichat-jobs--owner (plist-get job :id)))))

(defun pichat-jobs--open-chat (owner id)
  "Open the retained chat for job run ID in OWNER."
  (let* ((execution (gethash id (pichat-job-executor-contexts owner)))
         (session (and execution (pichat-job-execution-session execution))))
    (unless (and session (buffer-live-p (pichat-session-buffer session))
                 (or (not (pichat-job-execution-borrowed execution))
                     (pichat-job-conversation-source-p (pichat-job-execution-borrowed execution) t)))
      (user-error "Owning chat/source unavailable. This report cannot open another conversation"))
    (pichat-chat-open session)))

(defun pichat-jobs--cancel (owner id)
  "Confirm cancellation of exact OWNER/ID, not merely its visible row."
  (let ((run (pichat-job-record (pichat-job-executor-store owner) 'runs id)))
    (when (yes-or-no-p (format "Cancel ‘%s’? "
                               (pichat-jobs--display (plist-get (plist-get run :spec) :title))))
      (pichat-job-executor-cancel owner id))))

(defun pichat-jobs-release-reservation (&optional target)
  "Release the reservation for uncertain TARGET or the run at point."
  (interactive (list (pichat-jobs--menu-target)))
  (if target (pichat-jobs--action target 'release)
    (unless (eq pichat-jobs--kind 'runs)
      (user-error "Select a run in Runs first"))
    (pichat-jobs--resolve pichat-jobs--owner
                          (pichat-jobs-id-at-point))))

(defun pichat-jobs--resolve (owner id)
  "Explicitly acknowledge manual inspection of uncertain OWNER/ID.
A nonempty note releases capacity; queued jobs may start.  This does not
stop running tools or verify shutdown.  An empty note cancels."
  (unless (equal (plist-get (pichat-job-record (pichat-job-executor-store owner)
                                             'runs id) :state) "uncertain")
    (user-error "This run has no uncertain reservation to release"))
  (let ((ack (read-string "Inspection note: " nil 'pichat-job-note-history)))
    (when (not (string-blank-p ack))
      (pichat-job-executor-resolve owner id ack))))

(defun pichat-jobs--check-directory (run action)
  "Signal a `user-error' when RUN's local directory no longer exists.
ACTION names what needs the directory, such as \"Repeat\".  A directory
removed after the run, such as a question's jj workspace that PiChat
reclaimed, would make the new work start nowhere."
  (let ((directory (plist-get (plist-get run :spec) :directory)))
    (when (and directory (not (file-remote-p directory))
               (not (file-directory-p directory)))
      (user-error "%s needs the directory of this run, which no longer exists: %s"
                  action (abbreviate-file-name directory)))))

(defun pichat-jobs--repeat (owner id)
  "Review historical OWNER/ID settings without rerunning automatically."
  (let ((run (pichat-job-record (pichat-job-executor-store owner) 'runs id)))
    (when (pichat-job-conversation-p run)
      (user-error "Reschedule from the chat with a fresh conversation capture"))
    (unless (equal (plist-get run :state) "finished")
      (user-error "Previous run must stop and uncertainty must be resolved first"))
    (pichat-jobs--check-directory run "Repeat")
    (pichat-job--compose owner 'repeat (plist-get run :spec) run)))

(defun pichat-jobs--continue (owner id)
  "Review a fresh background continuation of stopped OWNER/ID, without running."
  (let ((run (pichat-job-record (pichat-job-executor-store owner) 'runs id)))
    (unless (pichat-job-continuable-p run)
      (user-error "Continue requires interrupted work with uncertainty resolved"))
    (pichat-jobs--check-directory run "Continue work")
    (pichat-job--compose owner 'continue (plist-get run :spec) run)))

(defun pichat-jobs--diagnostics (owner id)
  "Show exact OWNER/ID's cached runtime diagnostics."
  (let* ((execution (gethash id (pichat-job-executor-contexts owner)))
         (session (and execution (pichat-job-execution-session execution))))
    (if (and session
             (or (not (pichat-job-execution-borrowed execution))
                 (pichat-job-conversation-source-p (pichat-job-execution-borrowed execution) t)))
        (pichat-show-diagnostics session)
      (pichat-jobs--show-detail owner 'runs id 'diagnostics))))

(defun pichat-jobs--tools-summary (config)
  "Describe captured CONFIG's Tools without exposing internal Lisp."
  (let* ((preset (plist-get config :preset)) (tools (plist-get config :tools))
         (builtins (plist-get (or tools preset) (if tools :builtins :tools)))
         (extensions (plist-get (or tools preset) :extensions))
         (emacs (plist-get (or tools preset) (if tools :emacs :emacs-tools)))
         (mcp (plist-get tools :mcp)))
    (if (eq (plist-get preset :inherited) t) "Pi defaults"
      (format "%s%s%s%s%s"
              (if (or (null tools)
                      (and (equal builtins (plist-get preset :tools))
                           (equal extensions (plist-get preset :extensions))
                           (equal (append emacs nil)
                                  (append (plist-get preset :emacs-tools) nil))
                           (equal (append mcp nil)
                                  (append (plist-get preset :mcp) nil))))
                  "Preset defaults: " "")
              (if (seq-empty-p builtins) "no built-ins" (string-join (append builtins nil) ", "))
              (if (seq-empty-p extensions) "" (format " · %d extension tools" (length extensions)))
              (if (seq-empty-p mcp) "" (format " · %d MCP tools" (length mcp)))
              (if (seq-empty-p emacs) "" (format " · %d Emacs-defined tools" (length emacs)))))))

(defun pichat-jobs--insert-settings (spec &optional show-thinking)
  "Insert compact captured SPEC settings.
With SHOW-THINKING, include the thinking override or show its absence."
  (let* ((config (plist-get spec :configuration))
         (preset (plist-get config :preset)))
    (insert (format "Model: %s\n" (plist-get config :model)))
    (when show-thinking
      (insert "Thinking: " (or (plist-get config :thinking) "No override") "\n"))
    (insert (format "Preset: %s · Tools: %s\n"
                    (plist-get preset :name)
                    (if (eq (plist-get preset :inherited) t) "Pi defaults"
                      (pichat-jobs--tools-summary config))))))

(defun pichat-jobs--detail-buffer-name (kind id &optional section)
  "Return the report name for KIND and ID, optionally narrowed to SECTION."
  (pichat-buffer-name "Report"
                      (format "%s %s%s" (if (eq kind 'jobs) "Job" "Run") id
                              (if section (format " — %s" section) ""))))

(defun pichat-jobs--show-detail (owner kind id &optional section)
  "Display exact OWNER/KIND/ID's cached SECTION, never executing work."
  (let ((buffer (get-buffer-create (pichat-jobs--detail-buffer-name kind id section))))
    (with-current-buffer buffer
      (unless (derived-mode-p 'pichat-jobs-detail-mode) (pichat-jobs-detail-mode))
      (setq pichat-jobs--owner owner pichat-jobs--detail (cons kind id)
            pichat-jobs--section section)
      (pichat-jobs--render-detail))
    (pichat-view-display buffer 'pichat-report)
    (with-current-buffer buffer (pichat-jobs--render-detail))))

(defun pichat-jobs--show-history (owner job-id)
  "Display cached history for exact JOB-ID in OWNER."
  (pichat-view-pop-to-buffer (get-buffer-create pichat-jobs--buffer-name) 'pichat-jobs)
  (unless (derived-mode-p 'pichat-jobs-mode) (pichat-jobs-mode))
  (setq pichat-jobs--owner owner pichat-jobs--selection job-id
        pichat-jobs--filter job-id pichat-jobs--attention-only nil pichat-jobs--chain nil
        pichat-jobs--kind 'runs)
  (pichat-jobs-refresh))

(defun pichat-jobs--show-chain (owner id)
  "Display Runs in OWNER filtered to the run chain of exact run ID.
Point stays on ID's row.  The tab line shows the filter."
  (pichat-view-pop-to-buffer (get-buffer-create pichat-jobs--buffer-name) 'pichat-jobs)
  (unless (derived-mode-p 'pichat-jobs-mode) (pichat-jobs-mode))
  (when (eq pichat-jobs--kind 'jobs)
    (setq pichat-jobs--selection (tabulated-list-get-id)))
  (setq pichat-jobs--owner owner pichat-jobs--filter nil pichat-jobs--attention-only nil
        pichat-jobs--chain id pichat-jobs--kind 'runs)
  (pichat-jobs-refresh)
  (pichat-jobs--select id))

;;; Run chain report

(defun pichat-jobs--duration (seconds)
  "Return SECONDS as a short duration, such as \"45 s\" or \"1 h 05 min\"."
  (let ((seconds (max 0 (round seconds))))
    (cond ((< seconds 60) (format "%d s" seconds))
          ((< seconds 3600) (format "%d min" (/ seconds 60)))
          ((< seconds 86400)
           (format "%d h %02d min" (/ seconds 3600) (/ (% seconds 3600) 60)))
          (t (format "%d d %d h" (/ seconds 86400) (/ (% seconds 86400) 3600))))))

(defun pichat-jobs--elapsed (from to)
  "Return the short duration between UTC timestamps FROM and TO, or nil."
  (condition-case nil
      (pichat-jobs--duration
       (float-time (time-subtract (date-to-time to) (date-to-time from))))
    (error nil)))

(defun pichat-jobs--short-time (timestamp)
  "Return UTC TIMESTAMP as local clock time, with the date unless it is today."
  (condition-case nil
      (let ((time (date-to-time timestamp)))
        (format-time-string (if (equal (format-time-string "%F" time) (format-time-string "%F"))
                                "%H:%M" "%b %-d %H:%M")
                            time))
    (error timestamp)))

(defun pichat-jobs--run-timing (run)
  "Return how long finished RUN took, or since when unfinished RUN runs.
Return nil when RUN never started or its finish time is unknown."
  (let ((started (plist-get run :started-at))
        (finished (plist-get run :finished-at)))
    (cond ((and started finished) (pichat-jobs--elapsed started finished))
          ((and started (not (equal (plist-get run :state) "finished")))
           (concat "since " (pichat-jobs--short-time started))))))

(defun pichat-jobs--chain-relation (owner run numbers)
  "Return how RUN joined its run chain in OWNER, naming runs by NUMBERS.
NUMBERS maps member run IDs to their place in the chain.  The first run
says how it started."
  (let ((trigger (plist-get run :trigger)))
    ;; The same link order as `pichat-job--chain-parent'.
    (or (cl-loop for (key . text) in '((:requested-by . "requested by %s")
                                       (:origin-run . "after %s")
                                       (:repeat-of . "Repeat of %s")
                                       (:continue-of . "Continue work of %s"))
                 for parent = (plist-get trigger key)
                 when parent
                 return (format text (if-let* ((number (cdr (assoc parent numbers))))
                                         (format "run %d" number)
                                       "a deleted run")))
        (if (pichat-job-executor-chain-entry owner (plist-get run :id))
            "From a chat"
          (pichat-jobs--trigger-label run)))))

(defun pichat-jobs--chain-of (store ids)
  "Return the run chain of the first of IDS still in STORE, or nil."
  (seq-some (lambda (id)
              (condition-case nil (pichat-job-chain store id)
                (pichat-job-error nil)))
            ids))

(defvar pichat-jobs-chain-report-functions nil
  "Functions inserting task details in a chain report, given OWNER and CHAIN.
Use only cached state; do not prompt or change windows during refresh.")

(defun pichat-jobs--insert-chain-overview (owner chain numbers)
  "Insert run CHAIN's size, rounds, times and current step from OWNER.
NUMBERS maps member run IDs to their place in the chain."
  (let* ((members (append (plist-get chain :members) nil))
         (first (car members))
         (open (seq-remove (lambda (run) (equal (plist-get run :state) "finished"))
                           members))
         (ends (delq nil (mapcar (lambda (run) (plist-get run :finished-at)) members)))
         (end (car (sort ends (lambda (a b) (time-less-p (date-to-time b) (date-to-time a))))))
         (number (lambda (run) (cdr (assoc (plist-get run :id) numbers)))))
    (insert (string-join
             (delq nil
                   (list (format "%d runs" (length members))
                         (when (pichat-jobs--chain-rounds-p chain)
                           (format "round %d" (seq-reduce #'max (plist-get chain :rounds) 1)))
                         (concat "started " (pichat-jobs--short-time (plist-get first :created-at)))
                         (when (and (null open) end)
                           (concat "took " (pichat-jobs--elapsed (plist-get first :created-at) end)))))
             " · ")
            "\n")
    (if open
        (insert "Now: "
                (mapconcat (lambda (run) (pichat-jobs--chain-step owner run (funcall number run)))
                           open "; ")
                "\n")
      (let ((last (car (last members))))
        (insert "Ended: " (pichat-jobs--chain-step owner last (funcall number last)) "\n")))
    ;; Only a chain started from a chat has one; kept while Emacs runs.
    (when-let* ((text (pichat-job-executor-chain-delivery-text
                       (pichat-job-executor-chain-entry owner (plist-get chain :root)))))
      (insert "Chat notification: " (replace-regexp-in-string "[\n\r\t]+" " " text) "\n"))
    (insert "\n")))

(defun pichat-jobs--insert-chain-member (owner run round numbers rounds)
  "Insert RUN of a run chain in OWNER: a link to its report, then its state.
ROUND is RUN's round, shown when ROUNDS is non-nil.  NUMBERS maps member
run IDs to their place in the chain."
  (let ((start (point)) (id (plist-get run :id)))
    (insert (format "%d. " (cdr (assoc id numbers))))
    (pichat-jobs--insert-link (pichat-jobs--label run)
                              (lambda () (pichat-jobs--show-detail owner 'runs id)))
    (insert "\n   "
            (string-join (delq nil (list (pichat-jobs--status owner run)
                                         (pichat-jobs--run-timing run)
                                         (pichat-jobs--chain-relation owner run numbers)
                                         (and rounds (format "round %d" round))))
                         " · ")
            "\n")
    (when (member (plist-get (plist-get run :dispatch) :state) '("not-dispatched" "interrupted"))
      (insert "   ")
      (pichat-jobs--insert-followup owner run))
    (add-text-properties start (point) (list 'pichat-job-run-id id 'wrap-prefix "   "))))

(defun pichat-jobs--chain-position (position)
  "Return the run ID shown at POSITION in a run chain report, else POSITION."
  (or (get-text-property position 'pichat-job-run-id) position))

(defun pichat-jobs--chain-restore (saved)
  "Return the position of SAVED from `pichat-jobs--chain-position'.
A run ID resolves to its run's link, where a button press opens that run."
  (if (stringp saved)
      (let ((position (point-min)))
        (while (and position (not (equal saved (get-text-property position 'pichat-job-run-id))))
          (setq position (next-single-property-change position 'pichat-job-run-id)))
        (if-let* ((position)
                  (button (next-button position t)))
            (button-start button)
          (or position (point-min))))
    (min saved (point-max))))

(defun pichat-jobs--render-chain ()
  "Render this buffer's run chain report from cached records.
Point and window points stay on the same runs."
  (let* ((owner pichat-jobs--owner)
         (chain (pichat-jobs--chain-of (pichat-jobs--store)
                                       (cons (cdr pichat-jobs--detail) pichat-jobs--chain-known)))
         (members (append (plist-get chain :members) nil))
         (numbers (cl-loop for run in members for number from 1
                           collect (cons (plist-get run :id) number)))
         (inhibit-read-only t)
         (position (pichat-jobs--chain-position (point)))
         (windows (mapcar (lambda (window)
                            (list window (pichat-jobs--chain-position (window-start window))
                                  (pichat-jobs--chain-position (window-point window))))
                          (get-buffer-window-list (current-buffer) nil t))))
    (when members (setq pichat-jobs--chain-known (mapcar #'car numbers)))
    (erase-buffer)
    (if (null members)
        (insert "Run chain deleted. Evidence and saved sessions retained.\n")
      (pichat-jobs--insert-chain-overview owner chain numbers)
      (pichat-hooks-run 'pichat-jobs-chain-report-functions owner chain)
      (cl-loop with rounds = (pichat-jobs--chain-rounds-p chain)
               for run in members
               for round across (plist-get chain :rounds)
               do (pichat-jobs--insert-chain-member owner run round numbers rounds)))
    (setq header-line-format
          (propertize (replace-regexp-in-string
                       "%" "%%"
                       (pichat-jobs--display
                        (concat "Run chain"
                                (when members (concat " · " (pichat-jobs--label (car members))))))
                       t t)
                      'face 'bold))
    (goto-char (pichat-jobs--chain-restore position))
    (dolist (saved windows)
      (when (window-live-p (car saved))
        (set-window-start (car saved) (pichat-jobs--chain-restore (cadr saved)) t)
        (set-window-point (car saved) (pichat-jobs--chain-restore (caddr saved)))))
    (set-buffer-modified-p nil)))

(defun pichat-jobs--show-chain-report (owner id)
  "Display the report of the run chain of exact job run ID in OWNER.
Point goes to ID's run.  A run that is not part of a chain has none."
  (let* ((chain (pichat-job-chain (pichat-job-executor-store owner) id))
         (_ (when (< (length (plist-get chain :members)) 2)
              (user-error "This run is not part of a run chain")))
         (buffer (get-buffer-create
                  (pichat-buffer-name "Report" (format "Run chain %s" (plist-get chain :root)))))
         target)
    (with-current-buffer buffer
      (unless (derived-mode-p 'pichat-jobs-chain-mode) (pichat-jobs-chain-mode))
      (setq pichat-jobs--owner owner pichat-jobs--detail (cons 'chain (plist-get chain :root))
            pichat-jobs--section nil)
      (pichat-jobs--render-chain)
      (setq target (pichat-jobs--chain-restore id))
      (goto-char target))
    ;; Displaying may select a window already showing the chain, whose
    ;; own point then replaces the buffer's: move that window to ID.
    (pichat-view-display buffer 'pichat-report)
    (when-let* ((window (if (eq (window-buffer) buffer)
                            (selected-window)
                          (get-buffer-window buffer))))
      (set-window-point window target))
    buffer))

(defun pichat-jobs--run-here ()
  "Return the job run ID of this Jobs row or report.
A saved job stands for its unfinished run, else its latest run, and
for none when it has several unfinished runs."
  (let* ((store (pichat-jobs--store))
         (job-run (lambda (job-id)
                    (or (plist-get (pichat-jobs--job-run store job-id) :id)
                        (user-error "This job has never run")))))
    (cond ((derived-mode-p 'pichat-jobs-mode)
           (if (eq pichat-jobs--kind 'jobs)
               (funcall job-run (pichat-jobs-id-at-point))
             (pichat-jobs-id-at-point)))
          ((and (eq (car pichat-jobs--detail) 'runs) (null pichat-jobs--section))
           (cdr pichat-jobs--detail))
          ((and (eq (car pichat-jobs--detail) 'jobs) (null pichat-jobs--section))
           (funcall job-run (cdr pichat-jobs--detail)))
          (t (user-error "Select a job run in Jobs or open its report first")))))

(defun pichat-jobs-chain ()
  "Open the run chain of the job run at point or in this report.
On a saved job, use its unfinished run, else its latest run.  The run
chain report lists the chain's runs in order with their state, rounds
and times; a run's line opens its report.  Jobs keeps its row and filters."
  (interactive nil pichat-jobs-mode pichat-jobs-detail-mode)
  (pichat-jobs--show-chain-report pichat-jobs--owner (pichat-jobs--run-here)))

(defun pichat-jobs-chain-runs ()
  "List this run chain's runs in Runs, at the run at point.
Runs keeps the chain as a filter until you change the view or clear it."
  (interactive nil pichat-jobs-chain-mode)
  (pichat-jobs--show-chain
   pichat-jobs--owner
   (or (get-text-property (point) 'pichat-job-run-id)
       (car pichat-jobs--chain-known)
       (user-error "Run chain deleted"))))

(defvar pichat-jobs-chain-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map pichat-view-mode-map)
    (define-key map (kbd "RET") #'push-button)
    (define-key map (kbd "n") #'forward-button)
    (define-key map (kbd "p") #'backward-button)
    (define-key map (kbd "TAB") #'forward-button)
    (define-key map (kbd "<tab>") #'forward-button)
    (define-key map (kbd "<backtab>") #'backward-button)
    (define-key map (kbd "S-TAB") #'backward-button)
    (define-key map (kbd "S-<tab>") #'backward-button)
    (define-key map (kbd "h") #'pichat-jobs-chain-runs)
    (define-key map (kbd "m") #'pichat-jobs-mark)
    (define-key map (kbd "u") #'pichat-jobs-unmark)
    (define-key map (kbd "j") #'pichat-jobs-open-run)
    (define-key map (kbd "g") #'revert-buffer)
    map)
  "Keymap of the run chain report.")

(define-derived-mode pichat-jobs-chain-mode pichat-jobs-detail-mode "PiChat Run Chain"
  "Read-only report of one run chain: its job runs in the order they started.
\\<pichat-jobs-chain-mode-map>The top says what runs now, or how the chain ended.  Each run shows
its status, how long it took, which run it followed and its round.
\\[push-button] on a run opens its report; \\[quit-window] there comes back here.
\\[forward-button] and \\[backward-button] move between runs.
\\[pichat-jobs-chain-runs] lists the chain's runs in Runs.
\\[pichat-jobs-mark] selects the run at point and \\[pichat-jobs-unmark] deselects it;
\\[pichat-jobs-open-run] opens a run's report chosen by completion.

\\{pichat-jobs-chain-mode-map}")

(defvar pichat-chat-session)

;;;###autoload
(defun pichat-jobs-chat-chain ()
  "Open a run chain that this chat started, or the one its job run is in.
Ask which one when there are several, newest first.  Chains are
remembered while Emacs runs and the chat keeps its Pi session."
  (interactive)
  (let* ((session (or (and (derived-mode-p 'pichat-chat-mode) pichat-chat-session)
                      (user-error "Open a PiChat chat first")))
         (owner (or pichat-jobs--executor
                    (user-error "This chat has started no run chain")))
         (store (pichat-job-executor-store owner))
         (own (when-let* ((run (pichat-job-executor-session-last-run owner session)))
                (plist-get (pichat-job-chain store run) :root)))
         (roots (cons own (pichat-job-executor-chat-chains owner session)))
         ;; Newest first, by the store order of each chain's first run.
         (chains (delq nil (mapcar (lambda (run)
                                     (when (member (plist-get run :id) roots)
                                       (let ((chain (pichat-job-chain store (plist-get run :id))))
                                         (and (> (length (plist-get chain :members)) 1)
                                              chain))))
                                   (reverse (append (pichat-job-records store 'runs) nil))))))
    (pcase chains
      ('() (user-error "This chat has started no run chain"))
      (`(,chain) (pichat-jobs--show-chat-chain owner chain))
      (_ (let* ((choices (pichat-jobs--chain-choices chains))
                (choice (pichat-completing-read
                         "Run chain: " choices 'pichat-job-run
                         :annotation (lambda (candidate)
                                       (pichat-jobs--chain-annotation
                                        owner (cdr (assoc candidate choices))))
                         :require-match t :history 'pichat-job-run-history
                         :default (caar choices))))
           (pichat-jobs--show-chat-chain owner (cdr (assoc choice choices))))))))

(defun pichat-jobs--chain-choices (chains)
  "Return (NAME . CHAIN) completion choices for CHAINS.
A name is the first run's label, with its run ID when labels repeat."
  (let ((names (mapcar (lambda (chain) (pichat-jobs--label (aref (plist-get chain :members) 0)))
                       chains)))
    (cl-mapcar (lambda (chain name)
                 (cons (if (> (cl-count name names :test #'equal) 1)
                           (format "%s (%s)" name (plist-get chain :root))
                         name)
                       chain))
               chains names)))

(defun pichat-jobs--chain-annotation (owner chain)
  "Return the completion annotation of run CHAIN in OWNER."
  (let* ((members (append (plist-get chain :members) nil))
         (open (seq-find (lambda (run) (not (equal (plist-get run :state) "finished")))
                         members))
         (latest (or open (car (last members)))))
    (pichat-completion-annotation
     (format "%d runs" (length members))
     (concat (if open "now " "ended ")
             (substring-no-properties (pichat-jobs--status owner latest)))
     (concat "started " (pichat-jobs--short-time (plist-get (car members) :created-at))))))

(defun pichat-jobs--show-chat-chain (owner chain)
  "Display the report of run CHAIN in OWNER at its current step.
That is its first unfinished run, else its last run."
  (let ((members (append (plist-get chain :members) nil)))
    (pichat-jobs--show-chain-report
     owner (plist-get (or (seq-find (lambda (run)
                                      (not (equal (plist-get run :state) "finished")))
                                    members)
                          (car (last members)))
                      :id))))

(defun pichat-jobs--runtime-label (session)
  "Return SESSION's runtime ID and, when it has a live chat, its buffer name."
  (let ((buffer (pichat-session-buffer session)))
    (if (buffer-live-p buffer)
        (format "%s (buffer %s)" (pichat-session-runtime-id session) (buffer-name buffer))
      (format "%s" (pichat-session-runtime-id session)))))

(cl-defun pichat-jobs--open-saved (owner id)
  "Open finished job run ID's saved session independently in OWNER.
Use the job run's target, preset and tools, and restore the saved
session's model.  Offer to stop the job run's runtime if it still hosts
the saved session.  If another runtime hosts it, report that runtime
instead of opening a duplicate."
  (let* ((run (pichat-job-record (pichat-job-executor-store owner) 'runs id))
         (spec (plist-get run :spec))
         (_ (pichat-jobs--check-directory run "Continue in chat"))
         (source (car (pichat-job-launch-prepare spec)))
         (transport (pichat-session-transport source))
         (preset (pichat-session-preset-spec source))
         (file (plist-get run :session-file)))
    (unless (and (equal (plist-get run :state) "finished") file)
      (user-error "Resolve this execution before opening its saved session independently"))
    (when (pichat-transport-busy-p transport)
      (let ((captured (copy-tree run)))
        (cl-return-from pichat-jobs--open-saved
          (pichat-transport-defer
           transport
           (lambda ()
             (if (equal captured
                        (pichat-job-record (pichat-job-executor-store owner) 'runs id))
                 (pichat-jobs--open-saved owner id)
               (message "PiChat saved-session open cancelled: run changed")))))))
    (let* ((host-file (pichat-transport-runtime-file-name transport file))
           (key (pichat-saved-session-file-key transport file))
           (conflict (pichat-saved-session-file-writer key))
           (own (and conflict
                     (eq conflict (pichat-job-executor-run-session owner run))
                     (pichat-session-alive-p conflict)
                     (not (plist-get (pichat-reconfigure-source-claim conflict) :key))
                     conflict)))
      (when (and conflict (not own))
        (user-error "Runtime %s still hosts this saved session. Open or stop it first"
                    (pichat-jobs--runtime-label conflict)))
      (unless (and (file-regular-p host-file) (file-readable-p host-file))
        (user-error "The captured saved session is not readable on its target"))
      (when (or (not own)
                (yes-or-no-p (format "Stop runtime %s first? "
                                    (pichat-session-runtime-id own))))
        (when own
          (pichat-stop-session own)
          (when-let* ((other (pichat-saved-session-file-writer key)))
            (user-error "Runtime %s still hosts this saved session. Try again once it has stopped"
                        (pichat-jobs--runtime-label other))))
        (let ((token (pichat-reserve-saved-session-file key)) (previous pichat-current-session))
          (condition-case err
              (pichat-sessions-open-file-independently
               (pichat-sessions-emacs-file file source)
               :cwd (pichat-session-runtime-cwd source)
               :owner-directory (plist-get spec :directory) :source-session source
               :launch-options (list :persistence 'persistent :preset-spec preset
                                     :tools (pichat-session-tool-selection source)
                                     :restore-saved-model t)
               :readiness 'transcript-ready
               :ready (lambda (_session) (pichat-release-saved-session-file key token))
               :error-callback (lambda (response _session)
                                 (pichat-release-saved-session-file key token)
                                 (setq pichat-current-session previous)
                                 (message "Saved session open failed: %s" (plist-get response :error))))
            ((error quit)
             (pichat-release-saved-session-file key token)
             (setq pichat-current-session previous)
             (signal (car err) (cdr err)))))))))

(defun pichat-jobs--width ()
  "Return the narrowest displayed width for this view, without selecting it."
  (let ((windows (get-buffer-window-list (current-buffer) nil t)))
    (if windows (apply #'min (mapcar #'window-body-width windows))
      (window-body-width))))

(defun pichat-jobs--insert-instructions (instructions &optional key refresh)
  "Insert read-only INSTRUCTIONS, folded after five visual lines.
KEY identifies independent folding state (default task).  REFRESH redraws the
owning view (default report).  Use the chat's input styling, measured at the
narrowest displaying window."
  (let* ((key (or key 'task))
         (refresh (or refresh #'pichat-jobs--render-detail))
         (start (point))
         (prefix (pichat-chat-bar-prefix))
         (window (or (pichat-disclosure-window) (selected-window))))
    (insert instructions)
    (add-text-properties start (point)
                         (list 'line-prefix prefix 'wrap-prefix prefix
                               'face 'pichat-input-block-face))
    (let* ((end (point))
           (cut (pichat-disclosure-cut start end window))
           (long cut))
      (when long
        (if (member key pichat-jobs--expanded)
            (insert "  Show less")
          (delete-region cut end)
          (insert "…"))
        (make-text-button
         start (point) 'face 'pichat-input-block-face
         'keymap pichat-jobs--disclosure-map
         'pichat-job-disclosure t 'follow-link t
         'help-echo "TAB, RET or click to expand/collapse instructions"
         'action (lambda (button)
                   (goto-char (button-start button))
                   (setq pichat-jobs--expanded
                         (if (member key pichat-jobs--expanded)
                             (remove key pichat-jobs--expanded)
                           (cons key pichat-jobs--expanded)))
                   (funcall refresh)))
        (put-text-property (- (point) (if (member key pichat-jobs--expanded) 9 1))
                           (point) 'face 'button))
      (add-text-properties start (point)
                           (list 'line-prefix prefix 'wrap-prefix prefix
                                 'pichat-job-section key)))
    (insert "\n\n")))

(defun pichat-jobs-detail-tab ()
  "Toggle only the disclosure at point; otherwise navigate without activating."
  (interactive)
  (if-let* ((button (button-at (point)))
            (_ (button-get button 'pichat-job-disclosure)))
      (button-activate button)
    (forward-button 1 t)))

(defun pichat-jobs--disclosure (key label &optional refresh)
  "Insert a disclosure for KEY with LABEL, redrawing with REFRESH or Jobs.
Jobs reports insert fold toggles, links to other views and a few buttons
for a run's next step (`pichat-jobs--insert-command'); every command
lives in Actions."
  (insert-text-button
   (concat (if (member key pichat-jobs--expanded) "▾ " "▸ ") label)
   'follow-link t 'pichat-job-disclosure t 'keymap pichat-jobs--disclosure-map
   'action (lambda (_button)
             (setq pichat-jobs--expanded
                   (if (member key pichat-jobs--expanded) (remove key pichat-jobs--expanded)
                     (cons key pichat-jobs--expanded)))
             (funcall (or refresh #'pichat-jobs--render-detail)))))

(defun pichat-jobs-copy-response (&optional target)
  "Copy response Markdown for TARGET or the job run report at point."
  (interactive (list (pichat-jobs--menu-target)))
  (if target (pichat-jobs--action target 'copy)
    (unless (stringp pichat-jobs--response-source) (user-error "No complete captured response"))
    (kill-new pichat-jobs--response-source)))

(defun pichat-jobs--source-view (title text)
  "Display immutable TEXT in a read-only source view named TITLE."
  (let ((buffer (generate-new-buffer title)) (owner pichat-jobs--owner))
    (with-current-buffer buffer
      (pichat-view-mode)
      (setq-local pichat-jobs--owner owner)
      (let ((inhibit-read-only t)) (insert text))
      (setq-local truncate-lines nil)
      (visual-line-mode 1)
      (goto-char (point-min)))
    (pichat-view-display buffer 'pichat-details t)))

(defun pichat-jobs-response-source ()
  "Inspect exact captured response Markdown without starting Pi."
  (interactive)
  (unless (stringp pichat-jobs--response-source) (user-error "No complete captured response"))
  (pichat-jobs--source-view (pichat-buffer-name "Job Response Source")
                            pichat-jobs--response-source))

(defun pichat-jobs--preview (owner id)
  "Show the run transcript for job run ID in OWNER."
  (let* ((store (pichat-job-executor-store owner))
         (run (pichat-job-record store 'runs id))
         (digest (plist-get run :evidence)))
    (unless digest (user-error "This older run has no captured conversation"))
    (let ((evidence (pichat-job-evidence-read store digest))
          (buffer (generate-new-buffer (pichat-buffer-name "Run Preview" id))))
      (with-current-buffer buffer
        (pichat-view-mode)
        (setq-local pichat-jobs--owner owner)
        (let ((inhibit-read-only t))
          (insert (propertize "Run conversation" 'face 'bold)
                  "\nCaptured run-end snapshot · Read-only\n\n")
          (if (eql (plist-get evidence :version) 2)
              ;; Evidence arrays are vectors; normalize to the builder's lists.
              ;; Render here, not through a string copy: disclosures own markers
              ;; and overlays in this destination buffer.
              (pichat-transcript-view-render-entries
               (json-parse-string
                (json-serialize (plist-get evidence :entries))
                :object-type 'plist :array-type 'list
                :null-object nil :false-object :json-false)
               (point) (point))
            (insert (propertize "Structured preview unavailable for this older capture. Showing captured Markdown.\n\n"
                                'face 'shadow)
                    (plist-get evidence :transcript))))
        (setq-local truncate-lines nil)
        (visual-line-mode 1)
        (goto-char (point-min)))
      (pichat-view-display buffer 'pichat-preview t))))

(defun pichat-jobs--reading-position (position)
  "Capture semantic section POSITION for a refresh; otherwise absolute position."
  (let ((section (get-text-property position 'pichat-job-section)))
    (if section
        (let ((start (or (previous-single-property-change
                          (1+ position) 'pichat-job-section nil (point-min)) (point-min))))
          (list section
                (length (replace-regexp-in-string
                         "[[:space:]]" "" (buffer-substring-no-properties start position)))))
      position)))

(defun pichat-jobs--restore-position (saved)
  "Resolve SAVED reading position after a render."
  (min (point-max)
       (if (consp saved)
           (let ((start (text-property-any (point-min) (point-max)
                                           'pichat-job-section (car saved))))
             (if (not start) (point-min)
               (save-excursion
                 (goto-char start)
                 (let ((remaining (cadr saved))
                       (end (or (next-single-property-change
                                 start 'pichat-job-section nil (point-max)) (point-max))))
                   (while (and (> remaining 0) (< (point) end))
                     (unless (looking-at-p "[[:space:]]") (cl-decf remaining))
                     (forward-char 1))
                   (point)))))
         saved)))

(defun pichat-jobs--captured-error (evidence)
  "Return the last assistant's original error from captured EVIDENCE, if any."
  (let ((message (cl-loop for entry across (vconcat (plist-get evidence :entries))
                          for message = (plist-get entry :message)
                          when (equal (plist-get message :role) "assistant")
                          collect message into messages
                          finally return (car (last messages)))))
    (when-let* ((error (plist-get message :errorMessage))
                ((stringp error))
                ((not (string-blank-p error))))
      (pichat-chat-diagnostics-safe-summary-text error))))

(defun pichat-jobs--insert-followup (owner record)
  "Insert one status line for RECORD's captured after-run job in OWNER.
Actions' Navigate group opens the after-run run."
  (when-let* ((text (pichat-jobs--followup-text owner record)))
    (insert "After this run: " text "\n")))

(defun pichat-jobs--followup-text (owner record)
  "Return the name and state of RECORD's captured after-run job in OWNER, or nil."
  (when (or (plist-get record :after-job) (plist-get record :dispatch))
    (let* ((snapshot (plist-get record :after-job))
           (dispatch (plist-get record :dispatch))
           (id (plist-get dispatch :run-id))
           (run (and id (pichat-job-record (pichat-job-executor-store owner) 'runs id))))
      (format "%s · %s"
              (if snapshot
                  (pichat-jobs--display (plist-get (plist-get snapshot :spec) :title))
                (pichat-job--after-job-title (plist-get (plist-get record :spec) :after-job-id)))
              (cond ((equal (plist-get dispatch :state) "interrupted")
                     (plist-get dispatch :reason))
                    ;; A queued run's status says what it waits for.
                    (run (pichat-jobs--status owner run))
                    ((equal (plist-get dispatch :state) "not-dispatched")
                     (concat "Not dispatched — " (plist-get dispatch :reason)))
                    ((equal (plist-get dispatch :state) "deferred")
                     "Not started — waits for its starting chat")
                    ((equal (plist-get record :followup) "deferred")
                     "Started only from its starting chat, after this run stops")
                    (t "Waiting for this run to stop"))))))

(defun pichat-jobs--run-link (owner id &optional text)
  "Return a link to job run ID's report in OWNER, or nil if ID is gone.
The link shows TEXT, or the run's label."
  (when-let* ((run (and (stringp id)
                        (condition-case nil
                            (pichat-job-record (pichat-job-executor-store owner) 'runs id)
                          (pichat-job-error nil)))))
    (pichat-jobs--link (or text (pichat-jobs--label run))
                       (lambda () (pichat-jobs--show-detail owner 'runs id)))))

(defun pichat-jobs--trigger-text (owner record)
  "Return what started run RECORD in OWNER, linking the run it came from.
Repeat and Continue work name the earlier run, not the stop event that
run inherited; `pichat-jobs--context-text' names that event."
  (let* ((trigger (plist-get record :trigger))
         (event (plist-get record :event))
         (earlier (lambda (format-string id)
                    (format format-string (or (pichat-jobs--run-link owner id) "a deleted run")))))
    (cond ((equal (plist-get trigger :kind) "lifecycle")
           (concat "After run · "
                   (let ((title (pichat-jobs--display (plist-get event :title))))
                     (or (pichat-jobs--run-link owner (plist-get trigger :origin-run) title)
                         title))))
          ((plist-get trigger :continue-of)
           (funcall earlier "Continue work of %s" (plist-get trigger :continue-of)))
          ((plist-get trigger :repeat-of)
           (funcall earlier "Repeat of %s" (plist-get trigger :repeat-of)))
          ((plist-get trigger :requested-by)
           (funcall earlier "Requested by %s" (plist-get trigger :requested-by)))
          (t (pichat-jobs--trigger-label record)))))

(defun pichat-jobs--context-text (owner record)
  "Return where run RECORD's previous run context in OWNER came from, or nil.
Name the stop event a Repeat or Continue work kept from the earlier run,
and what is missing when the context is partial."
  (when-let* ((event (plist-get record :event)))
    (let ((parts
           (delq nil
                 (list
                  (unless (equal (plist-get (plist-get record :trigger) :kind) "lifecycle")
                    (let ((title (pichat-jobs--display (plist-get event :title))))
                      (concat (or (pichat-jobs--run-link owner (plist-get event :run-id) title)
                                  title)
                              ", kept from the earlier run")))
                  (when (equal (plist-get event :completeness) "partial")
                    (concat "Partial: "
                            (pichat-jobs--display
                             (or (plist-get (plist-get event :context) :warning)
                                 (if (equal (plist-get event :state) "uncertain")
                                     "the run's outcome is uncertain"
                                   "a field was truncated")))))))))
      (and parts (string-join parts " · ")))))

(defun pichat-jobs--trigger-label (run)
  "Describe RUN's trigger without conflating timing and outcome."
  (pcase (plist-get (plist-get run :trigger) :kind)
    ("conversation-once" "This conversation · Once")
    ("lifecycle" "After run") ("once" "Once") ("interval" "Interval")
    (_ (if (plist-get (plist-get run :trigger) :requested-by) "Requested by a job run" "Manual"))))

(defun pichat-jobs--link (label open)
  "Return LABEL as a link that calls OPEN, a function showing another view."
  (make-text-button (copy-sequence label) nil 'follow-link t 'pichat-job-link t
                    'help-echo "RET or click to open"
                    'action (lambda (_button) (funcall open))))

(defun pichat-jobs--insert-link (label open)
  "Insert a link with LABEL that calls OPEN, a function showing another view."
  (insert (pichat-jobs--link label open)))

(defun pichat-jobs--chain-rounds-p (chain)
  "Return non-nil if run CHAIN has more than one round."
  (> (seq-reduce #'max (plist-get chain :rounds) 1) 1))

(defun pichat-jobs--chain-step (owner run number)
  "Return \"NUMBER. LABEL · STATUS\" for RUN of a run chain in OWNER."
  (format "%d. %s · %s" number (pichat-jobs--label run) (pichat-jobs--status owner run)))

(defun pichat-jobs--chain-place (owner record chain)
  "Return RECORD's place in run CHAIN in OWNER as \"Run N of M\", or nil.
The text links to the run chain report and names the round when the
chain has more than one.  A run that is alone in its chain has no place."
  (let* ((id (plist-get record :id))
         (members (append (plist-get chain :members) nil))
         (count (length members))
         (number (1+ (or (seq-position (mapcar (lambda (run) (plist-get run :id)) members) id)
                         (1- count)))))
    (when (> count 1)
      (concat (pichat-jobs--link (format "Run %d of %d" number count)
                                 (lambda () (pichat-jobs--show-chain-report owner id)))
              (when (pichat-jobs--chain-rounds-p chain)
                (format " · round %d" (plist-get chain :round)))))))

(defun pichat-jobs--compact-duration (seconds)
  "Return SECONDS as a compact duration, such as \"42s\" or \"5m 42s\"."
  (let ((seconds (max 0 (round seconds))))
    (cond ((< seconds 60) (format "%ds" seconds))
          ((< seconds 3600) (format "%dm %ds" (/ seconds 60) (% seconds 60)))
          ((< seconds 86400) (format "%dh %dm" (/ seconds 3600) (/ (% seconds 3600) 60)))
          (t (format "%dd %dh" (/ seconds 86400) (/ (% seconds 86400) 3600))))))

(defun pichat-jobs--run-elapsed (record)
  "Return how long RECORD ran from start to finish, without queue time.
Return nil when either time is missing or the finish precedes the start."
  (let ((started (plist-get record :started-at))
        (finished (plist-get record :finished-at)))
    (when (and started finished)
      (condition-case nil
          (let ((seconds (float-time (time-subtract (date-to-time finished)
                                                    (date-to-time started)))))
            (unless (< seconds 0) (pichat-jobs--compact-duration seconds)))
        (error nil)))))

(defun pichat-jobs--model-name (record)
  "Return the model RECORD ran with, without its provider, or nil.
A run in an existing conversation names only its recorded dispatch
model, never the model configured when it was scheduled."
  (let ((model (if (pichat-job-conversation-p record)
                   (plist-get record :execution-model)
                 (plist-get (plist-get (plist-get record :spec) :configuration) :model))))
    (when (and (stringp model) (not (string-blank-p model)))
      (replace-regexp-in-string "\\`[^/]*/" "" model))))

(defun pichat-jobs--verdict-text (record)
  "Return the verdict RECORD's report shows next to its result, or nil.
Only `pichat-job-verdict' supplies one.  A task reviewer that completed
without reporting one, started directly by its work run, says so."
  (or (pichat-job-verdict record)
      (and (equal (plist-get record :state) "finished")
           (equal (plist-get record :result) "completed")
           (equal (plist-get (plist-get record :task) :role) "after-run")
           (plist-get (plist-get record :trigger) :origin-run)
           "Verdict not reported")))

(defun pichat-jobs--run-titles (record)
  "Return RECORD's title lines: its task label, then its job name.
A name equal to the label is left out."
  (let ((names (seq-uniq
                (seq-keep (lambda (text)
                            (and (stringp text) (not (string-blank-p text))
                                 (string-trim (replace-regexp-in-string "[\n\r\t]+" " " text))))
                          (list (plist-get record :label)
                                (plist-get (plist-get record :spec) :title))))))
    (or names (list (pichat-jobs--label record)))))

(defun pichat-jobs--insert-columns (rows)
  "Insert ROWS of (LEFT . RIGHT) text, RIGHT in a second column.
When any row is too wide for the narrowest window showing the report,
every RIGHT goes on its own line under its LEFT instead.  Rows without
text are left out."
  (let* ((rows (seq-filter (lambda (row) (or (car row) (cdr row))) rows))
         (column (+ 3 (apply #'max 0 (mapcar (lambda (row)
                                               (if (cdr row) (string-width (or (car row) "")) 0))
                                             rows))))
         (width (pichat-jobs--width))
         (stack (seq-some (lambda (row)
                            (and (car row) (cdr row)
                                 ;; Keep the last column free for a
                                 ;; terminal's continuation glyph.
                                 (>= (+ column (string-width (cdr row))) width)))
                          rows)))
    (pcase-dolist (`(,left . ,right) rows)
      (when left (insert left))
      (when right
        (cond ((not left))
              (stack (insert "\n"))
              (t (insert (make-string (- column (string-width left)) ?\s))))
        (insert right))
      (insert "\n"))))

(defun pichat-jobs--insert-heading (owner record chain)
  "Insert the heading of run RECORD's report in OWNER.
It names the work, then the run's status and any verdict, its time,
duration, model, place in run CHAIN and task workspace, each only when
recorded, and links to the chain's latest run from an earlier one.
Return non-nil if it named the task workspace."
  (let* ((id (plist-get record :id))
         (state (plist-get record :state))
         (execution (gethash id (pichat-job-executor-contexts owner)))
         (titles (pichat-jobs--run-titles record))
         (status (cond ((equal state "finished") (pichat-jobs--result record))
                       ((equal state "queued") (pichat-jobs--waiting-text owner record))
                       ((and (equal state "settling") execution
                             (pichat-job-execution-cleanup execution))
                        "Answer captured · Stopping runtime")
                       (t (pichat-jobs--state owner record))))
         (verdict (pichat-jobs--verdict-text record))
         (members (append (plist-get chain :members) nil))
         (latest (car (last members)))
         (workspace (and (equal (pichat-job-run-concurrency record) "task")
                         (plist-get (plist-get record :workspace) :root))))
    (insert (propertize (car titles) 'face 'bold) "\n")
    (dolist (title (cdr titles)) (insert title "\n"))
    (insert "\n")
    (pichat-jobs--insert-columns
     (list (cons (propertize (if verdict (concat status " · " verdict) status)
                             'pichat-job-status t)
                 (pichat-jobs--summary-time record))
           (cons (let ((parts (delq nil (list (pichat-jobs--run-elapsed record)
                                              (pichat-jobs--model-name record)))))
                   (and parts (string-join parts " · ")))
                 (pichat-jobs--chain-place owner record chain))
           (cons (and workspace
                      (concat "Workspace  "
                              (propertize (abbreviate-file-name workspace)
                                          'help-echo workspace)))
                 nil)))
    ;; A latest run that RECORD started is listed under Started instead.
    (when (and (> (length members) 1) (not (equal id (plist-get latest :id)))
               (not (equal id (plist-get (plist-get latest :trigger) :requested-by))))
      (insert "Latest: ")
      (pichat-jobs--insert-run-link owner latest (length members))
      (insert "\n"))
    workspace))

(defun pichat-jobs--cancellable-p (owner record)
  "Whether RECORD in OWNER still offers cancellation."
  (let ((execution (gethash (plist-get record :id) (pichat-job-executor-contexts owner))))
    (and (not (member (plist-get record :state) '("finished" "uncertain")))
         (not (and execution (pichat-job-execution-cleanup execution))))))

(defun pichat-jobs--chat-p (owner record)
  "Whether RECORD has a usable owning chat in OWNER."
  (let* ((execution (gethash (plist-get record :id) (pichat-job-executor-contexts owner)))
         (session (and execution (pichat-job-execution-session execution))))
    (and session (buffer-live-p (pichat-chat-owned-buffer session))
         (or (not (pichat-job-execution-borrowed execution))
             (pichat-job-conversation-source-p (pichat-job-execution-borrowed execution) t))
         (or (not (plist-get record :evidence))
             (not (equal (plist-get record :state) "finished"))))))

(defun pichat-jobs--recheck-p (owner record)
  "Whether RECORD in OWNER offers independent remote exit inspection."
  (let* ((execution (gethash (plist-get record :id) (pichat-job-executor-contexts owner)))
         (session (and execution (pichat-job-execution-session execution))))
    (and (equal (plist-get record :state) "uncertain") session
         (eq (pichat-transport-kind (pichat-session-transport session)) 'ssh)
         (pichat-process-lifetime-supported-p (pichat-job-execution-process execution)))))

(defun pichat-jobs--navigate-targets (owner kind record)
  "Return RECORD's existing related runs in OWNER, as (KEY LABEL ACTION RUN-ID).
KIND is `jobs' or `runs'.  Only links whose run is still in the store are
returned; Run chain is offered only for a chain of more than one run.  Keys
must not clash with any other job or run entry of Actions."
  (let* ((store (pichat-job-executor-store owner))
         (runs (plist-get (pichat-job-store-data store) :runs))
         (present (lambda (id)
                    (and (stringp id)
                         (seq-some (lambda (run) (equal id (plist-get run :id))) runs)
                         id)))
         (trigger (plist-get record :trigger)))
    (cl-loop
     for (key label action target)
     in (if (eq kind 'jobs)
            (list (list "l" "Latest run" 'latest
                        (plist-get (pichat-jobs--latest store (plist-get record :id) runs) :id))
                  (list "L" "Last occurrence" 'last-occurrence
                        (plist-get (plist-get (plist-get record :schedule) :last) :run-id)))
          (let ((id (plist-get record :id)))
            (list (list "P" "Previous run" 'previous
                        (or (plist-get trigger :continue-of) (plist-get trigger :repeat-of)))
                  (list "t" "Triggered by" 'triggered-by
                        (plist-get (plist-get record :event) :run-id))
                  (list "B" "Requested by" 'requested-by (plist-get trigger :requested-by))
                  (list "A" "After-run run" 'after-run
                        (plist-get (plist-get record :dispatch) :run-id))
                  (list "b" "Blocking run" 'blocking
                        (and (equal (plist-get record :state) "queued")
                             (plist-get (pichat-job-admission store id pichat-jobs-max-concurrency)
                                        :blocking-run)))
                  (list "l" "Run chain" 'chain
                        (and (> (length (plist-get (pichat-job-chain store id) :members)) 1)
                             id)))))
     for run = (funcall present target)
     when run collect (list key label action run))))

(defun pichat-jobs--action-items (owner kind record)
  "Return applicable grouped command entries for exact OWNER/KIND/RECORD.
Each entry is (GROUP KEY LABEL ACTION).  This is presentation, not admission."
  (let* ((store (pichat-job-executor-store owner))
         (job-id (plist-get record :job-id))
         (schedule (plist-get record :schedule))
         (rule (plist-get schedule :rule))
         (finished (equal (plist-get record :state) "finished"))
         (runs (and (eq kind 'jobs) (pichat-job-records store 'runs)))
         (unfinished
          (and (eq kind 'jobs)
               (seq-some (lambda (run)
                           (and (equal (plist-get record :id) (plist-get run :job-id))
                                (not (equal (plist-get run :state) "finished"))))
                         runs))))
    (if (eq kind 'jobs)
        (append
         (when (and (< (seq-count (lambda (run) (equal (plist-get run :state) "queued")) runs)
                       pichat-jobs-queue-limit)
                    (not (pichat-job-conflicting-run
                          store (plist-get record :id) nil
                          (pichat-job-task-adapter record "work"))))
           '((work "r" "Run job" run)))
         '((work "e" "Edit…" edit))
         (mapcar (lambda (target) (cons 'navigate (seq-take target 3)))
                 (pichat-jobs--navigate-targets owner kind record))
         '((navigate "h" "Run history" history))
         (unless unfinished '((work "D" "Delete job…" delete-job)))
         (list (list 'schedule "s" (cond ((pichat-job-schedule-ui-missed-p schedule) "Reschedule…")
                                              (schedule "Change…") (t "Set schedule…")) 'schedule))
         (cond ((eq (plist-get schedule :enabled) t)
                '((schedule "S" "Disable" disable)))
               ((and schedule (or (equal (plist-get rule :kind) "interval")
                                  (> (plist-get rule :start) (float-time))))
                '((schedule "t" "Enable…" enable))))
         (when (and (pichat-job-schedule-run-now-p schedule)
                    (not (pichat-job-executor-schedules-closed owner))
                    (not (pichat-job-executor-schedule-error owner)))
           '((schedule "n" "Run now" run-now)))
         (when (pichat-job-schedule-ui-missed-p schedule)
           '((schedule "X" "Dismiss" dismiss)))
         '((inspect "I" "Inspect raw settings…" raw)))
      (append
       (when (and (pichat-job-conversation-p record)
                  (equal (plist-get record :state) "scheduled")
                  (not (pichat-job-executor-schedules-closed owner))
                  (not (pichat-job-executor-schedule-error owner))
                  (gethash (plist-get record :id) (pichat-job-executor-conversations owner)))
         '((work "n" "Run now" conversation-run-now)))
       (when (and (not (pichat-job-executor-schedules-closed owner))
                  (not (pichat-job-executor-schedule-error owner))
                  (pichat-jobs--reschedule-source owner record))
         '((work "S" "Reschedule…" conversation-reschedule)))
       (when (pichat-job-continuable-p record) '((work "c" "Continue work…" continue)))
       (when (and finished (not (pichat-job-conversation-p record))) '((work "r" "Repeat…" repeat)))
       (when finished '((work "D" "Delete run…" delete-run)))
       (when (> (length (plist-get (pichat-job-chain store (plist-get record :id)) :members)) 1)
         '((work "C" "Delete chain…" delete-chain)))
       (when (and finished (not (pichat-job-conversation-p record)) (plist-get record :session-file))
         '((work "O" "Continue in chat" open-saved)))
       (when (pichat-jobs--cancellable-p owner record) '((work "k" "Cancel run…" cancel)))
       (when (equal (plist-get record :state) "uncertain")
         '((work "R" "Release reservation…" release)))
       (unless (pichat-job-conversation-p record) '((work "s" "Save as job…" save)))
       (when (plist-get record :evidence)
         '((inspect "p" "Preview conversation" preview)))
       (when (pichat-jobs--chat-p owner record) '((inspect "o" "View chat" chat)))
       '((inspect "G" "Diagnostics" diagnostics) (inspect "I" "Inspect raw settings…" raw))
       (when (plist-get record :session-file)
         '((inspect "Y" "Copy saved-session path" copy-path)))
       (when pichat-jobs--response-source
         '((inspect "w" "Copy response Markdown" copy) (inspect "v" "View response source" source)))
       (when (pichat-jobs--recheck-p owner record) '((inspect "X" "Recheck remote Pi exit" recheck)))
       (if (member (plist-get record :id) (pichat-jobs-selected-runs))
           '((inspect "u" "Deselect" deselect))
         '((inspect "m" "Select" select)))
       (mapcar (lambda (target) (cons 'navigate (seq-take target 3)))
               (pichat-jobs--navigate-targets owner kind record))
       (when job-id
         (append '((navigate "h" "Run history" history))
                 (when (seq-find (lambda (job) (equal (plist-get job :id) job-id))
                                 (pichat-job-records store 'jobs))
                   '((navigate "j" "Job definition" definition)))))))))

(defun pichat-jobs--list-items (scope)
  "Return list-level entries for SCOPE opened from Jobs/Runs, else nil.
Entries have the shape of `pichat-jobs--action-items'; their keys must not
clash with any job or run entry."
  (when (eq (plist-get scope :origin-kind) 'list)
    (with-current-buffer (plist-get scope :origin)
      (append
       (list (list 'list "f" (if pichat-jobs--attention-only "Show all runs"
                              "Needs attention only")
                   'attention))
       (when (and (eq pichat-jobs--kind 'runs)
                  (or pichat-jobs--filter pichat-jobs--attention-only pichat-jobs--chain))
         '((list "F" "Clear filters" clear-filters)))
       (when (eq pichat-jobs--kind 'runs)
         (let ((selected (length (pichat-jobs-selected-runs)))
               (flagged (length pichat-jobs--flags)))
           (append
            (unless (zerop selected)
              (list (list 'list "W" (format "Copy %d selected answer%s" selected
                                            (if (= selected 1) "" "s"))
                          'copy-selected)))
            '((list "d" "Flag old runs…" flag-old))
            (unless (zerop flagged)
              (list (list 'list "x" (format "Delete %d flagged run%s…" flagged
                                            (if (= flagged 1) "" "s"))
                          'delete-flagged)))
            (unless (zerop (+ selected flagged))
              '((list "U" "Unmark all" unmark-all))))))))))

(defun pichat-jobs--menu-items (scope record)
  "Return every applicable Actions entry of SCOPE for its current RECORD."
  (append (when record
            (pichat-jobs--action-items (plist-get scope :owner)
                                      (car (plist-get scope :detail)) record))
          (pichat-jobs--list-items scope)))

(defun pichat-jobs--actions-origin-p (scope)
  "Whether SCOPE's origin still shows the exact report or list row."
  (let ((origin (plist-get scope :origin)) (detail (plist-get scope :detail)))
    (and (buffer-live-p origin) (not (plist-get scope :closed))
         (with-current-buffer origin
           (and (eq scope pichat-jobs--actions)
                (eq pichat-jobs--owner (plist-get scope :owner))
                (if (eq (plist-get scope :origin-kind) 'list)
                    (and (derived-mode-p 'pichat-jobs-mode)
                         (eq pichat-jobs--kind (car detail))
                         (or (null (cdr detail))
                             (assoc (cdr detail) tabulated-list-entries)))
                  (and (equal pichat-jobs--detail detail)
                       (null pichat-jobs--section))))))))

(defun pichat-jobs--actions-current (scope)
  "Return the current record only while SCOPE owns its exact report or row.
A list scope opened without a row returns nil; it offers only list entries."
  (let ((list (eq (plist-get scope :origin-kind) 'list)))
    (pichat-transient-check-target
     (pichat-jobs--actions-origin-p scope)
     (if list "List changed. Reopen Actions" "Report changed. Reopen Actions"))
    (let* ((detail (plist-get scope :detail))
           (record (and (cdr detail)
                        (condition-case nil
                            (pichat-job-record (pichat-job-executor-store (plist-get scope :owner))
                                               (car detail) (cdr detail))
                          (pichat-job-error nil)))))
      (pichat-transient-check-target
       (or record (and list (null (cdr detail))))
       (if (eq (car detail) 'jobs) "Job deleted. Reopen Jobs" "Job run deleted. Reopen Jobs"))
      (pichat-transient-check-target
       (or (not (eq (car detail) 'jobs)) (equal record (plist-get scope :original)))
       "Job changed. Reopen Actions")
      record)))

(defun pichat-jobs--action (scope action)
  "Invoke ACTION for revalidated SCOPE, never for point in another buffer."
  (let* ((record (pichat-jobs--actions-current scope))
         (owner (plist-get scope :owner)) (kind (car (plist-get scope :detail)))
         (id (plist-get record :id)) (spec (plist-get record :spec)))
    (with-current-buffer (plist-get scope :origin)
      (unless (seq-some (lambda (item) (eq (nth 3 item) action))
                        (pichat-jobs--menu-items scope record))
        (user-error "Action no longer available. Reopen Actions"))
      (setf (plist-get scope :closed) t))
    ;; Navigation may select a new buffer; do not restore the old one over it.
    (set-buffer (plist-get scope :origin))
    (pcase action
      ('attention (pichat-jobs-attention))
      ('clear-filters (pichat-jobs-clear-filters))
      ('flag-old (call-interactively #'pichat-jobs-flag-old-runs))
      ('unmark-all (pichat-jobs-unmark-all))
      ('delete-flagged (pichat-jobs--delete-flagged owner))
      ('copy-selected (pichat-jobs-copy-answers (pichat-jobs-selected-runs)))
      ('select (pichat-jobs-mark id))
      ('deselect (pichat-jobs-unmark id))
      ('run (pichat-jobs--run-saved owner id))
      ('edit (pichat-job--edit-saved owner id))
      ('delete-job (pichat-jobs--delete-job owner id))
      ('history (pichat-jobs--show-history owner (if (eq kind 'jobs) id (plist-get record :job-id))))
      ('definition (pichat-jobs--show-detail owner 'jobs (plist-get record :job-id)))
      ('chain (pichat-jobs--show-chain-report owner id))
      ((or 'latest 'last-occurrence 'previous 'triggered-by 'requested-by 'after-run 'blocking)
       (pichat-jobs--show-detail
        owner 'runs
        (nth 3 (seq-find (lambda (target) (eq (nth 2 target) action))
                         (pichat-jobs--navigate-targets owner kind record)))))
      ('schedule (pichat-job-schedule-ui-open owner id))
      ('enable (pichat-job-schedule-ui--enable owner id record))
      ('disable (pichat-job-executor-schedule-enable owner id nil))
      ('run-now (pichat-job-executor-schedule-run-now owner id (plist-get record :schedule)))
      ('conversation-run-now
       (unless (equal record (plist-get scope :original))
         (user-error "Scheduled continuation changed. Reopen Actions"))
       (pichat-job-executor-conversation-run-now owner id record))
      ('conversation-reschedule
       (unless (equal record (plist-get scope :original))
         (user-error "Scheduled continuation changed. Reopen Actions"))
       (pichat-jobs--compose-reschedule owner record
                                        (pichat-jobs--reschedule-source owner record)))
      ('dismiss
       (pichat-job-schedule-dismiss (pichat-job-executor-store owner) id (plist-get record :schedule))
       (pichat-job-executor-notify-changed owner))
      ('continue (pichat-jobs--continue owner id))
      ('repeat (pichat-jobs--repeat owner id))
      ('delete-run (pichat-jobs--delete-run owner id))
      ('delete-chain (pichat-jobs--delete-chain owner id))
      ('open-saved (pichat-jobs--open-saved owner id))
      ('release (pichat-jobs--resolve owner id))
      ('save (pichat-job--compose owner 'save-as spec record))
      ('preview (pichat-jobs--preview owner id))
      ('chat (pichat-jobs--open-chat owner id))
      ('cancel (pichat-jobs--cancel owner id))
      ('diagnostics (pichat-jobs--diagnostics owner id))
      ('raw (pichat-jobs--show-detail owner kind id 'raw))
      ('copy (pichat-jobs-copy-response))
      ('copy-path (kill-new (plist-get record :session-file)))
      ('source (pichat-jobs-response-source))
      ('recheck
       (pichat-job-executor-recheck-exit
        owner id (lambda (success reason)
                   (message "%s" (if success "Pi exit confirmed. Reservation remains held"
                                   (or reason "Exit not confirmed")))))))))

(defun pichat-jobs--action-key (scope action key)
  "Return ACTION's key in the list or report captured by SCOPE.
KEY is the default when the origin does not require a different binding."
  (let ((evil (pichat-view-evil-normal-p)))
    (cond
     ((not (eq (plist-get scope :origin-kind) 'list))
      (if (and evil (eq action 'copy)) "g y" key))
     ((eq action 'repeat) "E")
     ((and (eq action 'history) (eq (car (plist-get scope :detail)) 'runs)) "H")
     (evil (or (alist-get action '((edit . "g e") (release . "g R")
                                  (history . "g h") (attention . "g f")
                                  (run . "g x")))
               key))
     (t key))))

(defun pichat-jobs--action-item (action)
  "Return ACTION's offered entry during menu setup."
  (seq-find (lambda (item) (eq (nth 3 item) action))
            (plist-get (transient-scope) :items)))

(defun pichat-jobs--run-heading (record width)
  "Return job run RECORD's Actions heading, at most WIDTH columns wide.
It names the run's label, result, any verdict and a short run ID.  The
ID always stays: the label is shortened first, then a missing verdict
reads \"No verdict\", then the label is left out, and only then the
result is shortened."
  (let* ((state (plist-get record :state))
         (id (plist-get record :id))
         (status (pcase state
                   ("finished" (pichat-jobs--result record))
                   ("uncertain" "Needs inspection")
                   ("queued" "Waiting")
                   (_ (capitalize (or state "unknown")))))
         (verdict (pichat-jobs--verdict-text record))
         (suffix (concat " · " (substring id 0 (min 12 (length id)))))
         (label (pichat-jobs--label record))
         (room (- width (string-width suffix)))
         (result (concat status (when verdict (concat " · " verdict))))
         (label-room (lambda () (- room (string-width result) 3))))
    ;; Keep at least two columns of the label ("A…") before compacting.
    (when (and (< (funcall label-room) 2) (equal verdict "Verdict not reported"))
      (setq result (concat status " · No verdict")))
    (truncate-string-to-width
     (concat (if (< (funcall label-room) 2)
                 (truncate-string-to-width result (max 1 room) nil nil "…")
               (concat (truncate-string-to-width label (funcall label-room) nil nil "…")
                       " · " result))
             suffix)
     width nil nil "…")))

(defun pichat-jobs--actions-heading ()
  "Name the job, job run or list targeted by Actions."
  (let* ((scope (transient-scope))
         (record (plist-get scope :original))
         (jobs (eq (car (plist-get scope :detail)) 'jobs))
         (width (max 1 (1- (frame-width)))))
    (cond ((and record jobs)
           (truncate-string-to-width
            (pichat-jobs--display
             (format "Job · %s" (plist-get (plist-get record :spec) :title)))
            width nil nil "…"))
          (record (pichat-jobs--run-heading record width))
          (t (if jobs "Jobs" "Runs")))))

(defclass pichat-jobs-action-suffix (transient-suffix)
  ((action :initarg :action))
  "Jobs action with a key that follows the originating view.")

(cl-defmethod transient-init-scope ((obj pichat-jobs-action-suffix))
  "Give OBJ the key for its originating view."
  (let ((scope (transient-scope)))
    (with-current-buffer (plist-get scope :origin)
      (oset obj key (pichat-jobs--action-key scope (oref obj action) (oref obj key))))))

(defun pichat-jobs--menu-target ()
  "Return the action's menu target, or nil outside Actions."
  (or (transient-scope 'pichat-jobs-actions-menu)
      (transient-scope 'pichat-job-runs-actions-menu)))

(defun pichat-jobs--read-actions-target ()
  "Read the current Actions target or take one at point."
  (or (pichat-jobs--menu-target) (pichat-jobs-actions-target)))

(defmacro pichat-jobs--define-action (action summary)
  "Define a command with SUMMARY to dispatch ACTION on a Jobs target."
  (declare (doc-string 2))
  `(defun ,(intern (format "pichat-jobs-action-%s" action)) (target)
     ,(concat summary "\nTARGET is a target from `pichat-jobs-actions-target'.")
     (interactive (list (pichat-jobs--read-actions-target)))
     (pichat-jobs--action target ',action)))

(pichat-jobs--define-action delete-job "Delete a saved job after confirmation.")
(pichat-jobs--define-action schedule "Edit a saved job's timing.")
(pichat-jobs--define-action enable "Enable a saved job's schedule after confirmation.")
(pichat-jobs--define-action disable "Disable a saved job's schedule.")
(pichat-jobs--define-action run-now "Run a scheduled job now.")
(pichat-jobs--define-action dismiss "Dismiss a missed occurrence.")
(pichat-jobs--define-action latest "Open a saved job's latest run.")
(pichat-jobs--define-action last-occurrence "Open the run from the last scheduled occurrence.")
(pichat-jobs--define-action raw "Inspect the job or job run's settings.")
(pichat-jobs--define-action conversation-run-now "Run a scheduled continuation now.")
(pichat-jobs--define-action conversation-reschedule "Reschedule a continuation.")
(pichat-jobs--define-action continue "Continue work in a linked job run.")
(pichat-jobs--define-action repeat "Repeat a job run.")
(pichat-jobs--define-action delete-run "Delete a job run after confirmation.")
(pichat-jobs--define-action delete-chain "Delete a run chain after confirmation.")
(pichat-jobs--define-action open-saved "Continue the run's saved conversation in a chat.")
(pichat-jobs--define-action cancel "Cancel a job run after confirmation.")
(pichat-jobs--define-action save "Compose a saved job from the run.")
(pichat-jobs--define-action preview "Preview a run's saved conversation.")
(pichat-jobs--define-action chat "Open a job run's chat.")
(pichat-jobs--define-action diagnostics "Open a job run's diagnostics.")
(pichat-jobs--define-action copy-path "Copy a run's saved session file path.")
(pichat-jobs--define-action source "Show the response source.")
(pichat-jobs--define-action recheck "Recheck a remote Pi exit.")
(pichat-jobs--define-action previous "Open the previous job run.")
(pichat-jobs--define-action triggered-by "Open the triggering run.")
(pichat-jobs--define-action requested-by "Open the requesting run.")
(pichat-jobs--define-action after-run "Open the linked after-run job run.")
(pichat-jobs--define-action blocking "Open the run blocking dispatch.")
(pichat-jobs--define-action chain "Open the run chain.")
(pichat-jobs--define-action definition "Open the saved job.")
(pichat-jobs--define-action clear-filters "Clear the Runs filters.")
(pichat-jobs--define-action flag-old "Flag old job runs for deletion.")
(pichat-jobs--define-action copy-selected "Copy the answers of the selected job runs.")
(pichat-jobs--define-action select "Select a job run.")
(pichat-jobs--define-action deselect "Deselect a job run.")

(defmacro pichat-jobs--define-actions-menu (prefix doc &rest layout)
  "Define PREFIX with DOC and static action rows in LAYOUT.
A row (KEY ACTION) names an anchor `pichat-jobs-action-ACTION'.
When a row includes COMMAND after ACTION, use that command instead."
  (declare (doc-string 2) (indent 2))
  (cl-labels ((expand (node)
                (cond ((vectorp node) (vconcat (mapcar #'expand node)))
                      ((and (consp node) (stringp (car node)))
                       (let ((key (nth 0 node)) (action (nth 1 node))
                             (command (nth 2 node)))
                         (list key (or command (intern (format "pichat-jobs-action-%s" action)))
                               :class 'pichat-jobs-action-suffix :action action
                               :if `(lambda () (pichat-jobs--action-item ',action))
                               :description `(lambda () (nth 2 (pichat-jobs--action-item ',action))))))
                      (t node))))
    `(transient-define-prefix ,prefix ()
       ,doc
       :class pichat-transient-prefix
       ,@(mapcar #'expand layout))))

(pichat-jobs--define-actions-menu pichat-jobs-actions-menu
    "Show actions for a saved job."
  [:description pichat-jobs--actions-heading
   ["Work" ("r" run pichat-jobs-run) ("e" edit pichat-jobs-edit) ("D" delete-job) ("I" raw)]
   ["Schedule" ("s" schedule) ("S" disable) ("t" enable) ("n" run-now) ("X" dismiss)]
   ["Navigate" ("l" latest) ("L" last-occurrence) ("h" history pichat-jobs-history)]]
  ["List" :if (lambda () (pichat-jobs--action-item 'attention))
   ("f" attention pichat-jobs-attention)])

(pichat-jobs--define-actions-menu pichat-job-runs-actions-menu
    "Show actions for a job run."
  [:description pichat-jobs--actions-heading
   ["Work" ("n" conversation-run-now) ("S" conversation-reschedule)
    ("c" continue) ("r" repeat) ("D" delete-run) ("C" delete-chain)
    ("O" open-saved) ("k" cancel) ("R" release pichat-jobs-release-reservation) ("s" save)]
   ["Inspect" ("p" preview) ("o" chat) ("G" diagnostics) ("I" raw)
    ("Y" copy-path) ("w" copy pichat-jobs-copy-response) ("v" source) ("X" recheck)
    ("m" select) ("u" deselect)]]
  [["Navigate" ("P" previous) ("t" triggered-by) ("B" requested-by)
    ("A" after-run) ("b" blocking) ("l" chain) ("h" history pichat-jobs-history) ("j" definition)]
   ["List" :if (lambda () (pichat-jobs--action-item 'attention))
    ("f" attention pichat-jobs-attention) ("F" clear-filters) ("W" copy-selected)
    ("d" flag-old) ("x" delete-flagged pichat-jobs-delete-flagged)
    ("U" unmark-all pichat-jobs-unmark-all)]])

(defun pichat-jobs-actions-target ()
  "Return an Actions target for the current Jobs or Runs row or report."
  (let* ((list (derived-mode-p 'pichat-jobs-mode))
         (detail (cond (list (cons pichat-jobs--kind (tabulated-list-get-id)))
                       ((eq (car pichat-jobs--detail) 'chain)
                        (user-error "Open a run's report to use Actions"))
                       ((and pichat-jobs--detail (null pichat-jobs--section))
                        pichat-jobs--detail)
                       (t (user-error "Open a job or run report first"))))
         (record (and (cdr detail)
                      (condition-case nil
                          (pichat-job-record (pichat-jobs--store) (car detail) (cdr detail))
                        (pichat-job-error nil)))))
    (unless (or record (and list (null (cdr detail))))
      (user-error (if list "%s deleted. Refresh the list" "Job deleted. Reopen Jobs")
                  (if (eq (car detail) 'jobs) "Job" "Run")))
    (pichat-jobs--actions-scope detail record)
    (pichat-job--watch-quit)
    pichat-jobs--actions))

(defun pichat-jobs--actions-scope (detail record)
  "Return a new Actions target for DETAIL and its RECORD in this buffer.
DETAIL is (KIND . ID) of the list row or report.  The target becomes
this buffer's current one, so `pichat-jobs--action' accepts it."
  (setq pichat-jobs--actions
        (list :origin (current-buffer)
              :origin-kind (if (derived-mode-p 'pichat-jobs-mode) 'list 'report)
              :owner pichat-jobs--owner :detail detail :original record :closed nil
              :items nil))
  (setf (plist-get pichat-jobs--actions :items)
        (pichat-jobs--menu-items pichat-jobs--actions record))
  pichat-jobs--actions)

(defun pichat-jobs-actions ()
  "Open Actions for the current Jobs or Runs row or report."
  (interactive)
  (pichat-job--settings-stop)
  (let* ((target (pichat-jobs-actions-target))
         (prefix (if (eq (car (plist-get target :detail)) 'jobs)
                     'pichat-jobs-actions-menu 'pichat-job-runs-actions-menu)))
    (transient-setup prefix nil nil :scope target)))

(defun pichat-jobs--summary-time (record)
  "Return a truthful compact timestamp for RECORD's current state."
  (let ((finished (equal (plist-get record :state) "finished")))
    (concat
     (when (and finished (not (plist-get record :finished-at))) "Queued ")
     (pichat-jobs--local-time
      (if finished (or (plist-get record :finished-at) (plist-get record :created-at))
        (or (plist-get record :started-at) (plist-get record :created-at)))
      "%b %-d, %H:%M %Z"))))

(defun pichat-jobs--evidence (owner record)
  "Return job run RECORD's captured evidence in OWNER, or nil if it has none.
The value is (ok . EVIDENCE), or (error . TEXT) when it cannot be read."
  (when-let* ((digest (plist-get record :evidence)))
    (condition-case err
        (cons 'ok (pichat-job-evidence-read (pichat-job-executor-store owner) digest))
      (error (cons 'error (error-message-string err))))))

(defun pichat-jobs--insert-command (record action label)
  "Insert a button LABEL that runs Actions' ACTION on job run RECORD.
The button checks, when pressed, that the run did not change since this
report was drawn and that Actions still offers ACTION; otherwise it
redraws the report.  ACTION keeps the confirmations it has in Actions."
  (let ((id (plist-get record :id)) (seen (plist-get record :updated-at)))
    (insert-text-button label 'follow-link t 'pichat-job-command action
                        'help-echo (format "RET or click: %s, as in Actions" label)
                        'action (lambda (_button) (pichat-jobs--run-command id seen action)))))

(defun pichat-jobs--run-command (id seen action)
  "Run Actions' ACTION on job run ID from its report.
SEEN is the run's :updated-at when the report showed the button.  A run
that is gone or changed since, or an ACTION Actions no longer offers,
redraws the report and does nothing."
  (let ((record (condition-case nil (pichat-job-record (pichat-jobs--store) 'runs id)
                  (pichat-job-error nil))))
    (unless (and record (equal pichat-jobs--detail (cons 'runs id)) (null pichat-jobs--section)
                 (equal (plist-get record :updated-at) seen)
                 (seq-some (lambda (item) (eq (nth 3 item) action))
                           (pichat-jobs--action-items pichat-jobs--owner 'runs record)))
      (pichat-jobs--render-detail)
      (user-error "The run changed. Check the updated report"))
    (pichat-jobs--action (pichat-jobs--actions-scope (cons 'runs id) record) action)))

(defun pichat-jobs--insert-run-link (owner run number)
  "Insert a link to RUN's report in OWNER, as \"NUMBER. LABEL\", and its status."
  (let ((id (plist-get run :id)))
    (pichat-jobs--insert-link (format "%d. %s" number (pichat-jobs--label run))
                              (lambda () (pichat-jobs--show-detail owner 'runs id)))
    (insert " · " (pichat-jobs--status owner run))))

(defun pichat-jobs--insert-started (owner record chain)
  "Insert the runs RECORD in OWNER started with a job tool, from run CHAIN.
Each is listed with its status and round, and its run input is folded
below it.  The run RECORD follows is in Actions, as Triggered by."
  (let* ((id (plist-get record :id))
         (members (append (plist-get chain :members) nil))
         (numbers (cl-loop for run in members for number from 1
                           collect (cons (plist-get run :id) number)))
         (rounds (and (pichat-jobs--chain-rounds-p chain) (plist-get chain :rounds)))
         (round-of (lambda (run)
                     (and rounds
                          (aref rounds (1- (cdr (assoc (plist-get run :id) numbers)))))))
         (started (seq-filter (lambda (run)
                                (equal id (plist-get (plist-get run :trigger) :requested-by)))
                              members)))
    (dolist (run started)
      (insert "Started: ")
      (pichat-jobs--insert-run-link owner run (cdr (assoc (plist-get run :id) numbers)))
      (when-let* ((round (funcall round-of run))) (insert (format " · round %d" round)))
      (insert "\n")
      (when-let* ((input (plist-get run :input)))
        (let ((key (cons 'started (plist-get run :id))))
          (insert "  ")
          (pichat-jobs--disclosure key "Run input it gave")
          (insert "\n")
          (when (member key pichat-jobs--expanded)
            (pichat-jobs--insert-instructions input (cons 'started-input (plist-get run :id)))))))))

(defun pichat-jobs--insert-inspection (owner record evidence)
  "Insert why uncertain RECORD in OWNER holds a slot and what to check first.
EVIDENCE is RECORD's captured evidence from `pichat-jobs--evidence'.
Buttons run the Actions entries of the same name; releasing stays in
Actions.  PiChat's own note stays in Diagnostics."
  (let* ((store (pichat-job-executor-store owner))
         (id (plist-get record :id))
         (runs (append (pichat-job-records store 'runs) nil))
         (active (seq-count (lambda (run) (member (plist-get run :state) pichat-job--active-states))
                            runs))
         (blocked (seq-filter (lambda (run)
                                (equal id (cdr (pichat-jobs--blocking owner run))))
                              runs))
         (waiting (seq-count (lambda (run) (eq (car (pichat-jobs--blocking owner run)) 'limit))
                             runs))
         (spec (plist-get record :spec)))
    (insert "PiChat cannot confirm that this run's work stopped.\n"
            (format "Holds a run slot: %d of %d in use" active pichat-jobs-max-concurrency))
    (when (> waiting 0)
      (insert (format " · %d waiting for a slot" waiting)))
    (insert "\n")
    (dolist (run blocked)
      (insert "Blocks: ")
      (pichat-jobs--insert-link (pichat-jobs--label run)
                                (let ((other (plist-get run :id)))
                                  (lambda () (pichat-jobs--show-detail owner 'runs other))))
      (insert " · " (pichat-jobs--status owner run) "\n"))
    (insert "Before releasing, check:\n- what it did: ")
    (cond ((pichat-jobs--chat-p owner record)
           (pichat-jobs--insert-command record 'chat "View chat"))
          ((eq (car evidence) 'ok)
           (pichat-jobs--insert-command record 'preview "Preview conversation"))
          (t (insert (if evidence "captured conversation unreadable"
                       "no conversation captured"))))
    (insert "\n- what PiChat recorded: ")
    (pichat-jobs--insert-command record 'diagnostics "Diagnostics")
    (insert "\n- changes in " (abbreviate-file-name (plist-get spec :directory))
            " · " (or (plist-get (plist-get (plist-get spec :configuration) :transport) :label)
                      "local")
            "\n")
    (when (pichat-jobs--recheck-p owner record)
      (insert "- whether Pi still runs: ")
      (pichat-jobs--insert-command record 'recheck "Recheck remote Pi exit")
      (insert "\n"))
    (insert "Then release its reservation in Actions. That does not stop tools.\n")))

(defun pichat-jobs--insert-fold (key label)
  "Insert a disclosure line for KEY with LABEL that keeps point on refresh."
  (let ((start (point)))
    (pichat-jobs--disclosure key label)
    (insert "\n")
    (put-text-property start (point) 'pichat-job-section (intern (format "%s-fold" key)))))

(defun pichat-jobs--insert-rows (rows)
  "Insert ROWS of (LABEL . VALUE) as an indented two-column table.
A nil row is a blank line; rows without a VALUE are left out.  Long
values wrap under the value column.  When that column leaves too little
room in the narrowest window showing the report, each VALUE goes on its
own line under its LABEL instead."
  (let* ((rows (seq-filter (lambda (row) (or (null row) (cdr row))) rows))
         (column (+ 4 (apply #'max 0 (mapcar (lambda (row) (string-width (or (car row) "")))
                                            rows))))
         (stack (< (- (pichat-jobs--width) column) 20))
         (prefix (make-string (if stack 4 column) ?\s)))
    (dolist (row rows)
      (let ((start (point)))
        (when row
          (insert "  " (car row))
          (if stack (insert "\n" prefix)
            (insert (make-string (- column 2 (string-width (car row))) ?\s)))
          (insert (cdr row)))
        (insert "\n")
        (put-text-property start (point) 'wrap-prefix prefix)))))

(defun pichat-jobs--time-rows (record)
  "Return RECORD's local timeline as rows for `pichat-jobs--insert-rows'.
A time on another day or in another zone than the heading's time keeps
its date and zone.  Unknown times are left out, except a finish that
cannot be established."
  (let* ((finished (equal (plist-get record :state) "finished"))
         (reference (if finished
                        (or (plist-get record :finished-at) (plist-get record :created-at))
                      (or (plist-get record :started-at) (plist-get record :created-at))))
         (day (lambda (time) (pichat-jobs--local-time time "%F %Z")))
         (trigger (plist-get record :trigger)))
    (append
     (when-let* ((due (plist-get trigger :due))
                 ((not (pichat-job-conversation-p record)))
                 ((not (plist-get trigger :dispatched-at))))
       (list (cons "Scheduled for" (pichat-job-schedule-ui-time due))))
     (cl-loop
      for (key . label) in (append (if (pichat-job-conversation-p record)
                                       '((:created-at . "Scheduled") (:queued-at . "Queued"))
                                     '((:created-at . "Queued")))
                                   '((:started-at . "Started") (:finished-at . "Finished")
                                     (:resolved-at . "Released")))
      for value = (plist-get record key)
      when value
      collect (cons label (pichat-jobs--local-time
                           value (if (equal (funcall day value) (funcall day reference))
                                     "%H:%M:%S" "%b %-d, %H:%M:%S %Z")))
      else when (and (eq key :finished-at)
                     (or (equal (plist-get record :state) "uncertain")
                         (plist-get record :resolved-at)))
      collect (cons label "Not established")))))

(defun pichat-jobs--execution-rows (owner record)
  "Return run RECORD's execution details in OWNER as rows.
The rows say what started the run, where it ran and when; the heading,
Actions and Inspect raw settings show the rest."
  (let* ((spec (plist-get record :spec))
         (config (plist-get spec :configuration))
         (conversation (pichat-job-conversation-p record))
         (directory (plist-get spec :directory)))
    (append
     (list (cons "Trigger" (pichat-jobs--trigger-text owner record))
           (cons "Context" (pichat-jobs--context-text owner record))
           ;; Only a chain started from a chat has one; kept while Emacs runs.
           (cons "Notification"
                 (when-let* ((text (pichat-job-executor-chain-delivery-text
                                    (pichat-job-executor-chain-entry owner (plist-get record :id)))))
                   (replace-regexp-in-string "[\n\r\t]+" " " text)))
           ;; A follow-up that did not start is shown above the answer.
           (cons "After this run"
                 (unless (member (plist-get (plist-get record :dispatch) :state)
                                 '("not-dispatched" "interrupted"))
                   (pichat-jobs--followup-text owner record)))
           (cons "Preset" (when-let* ((name (plist-get (plist-get config :preset) :name)))
                            (concat (pichat-jobs--display name)
                                    (and conversation " (when scheduled)"))))
           (cons "Model" (and conversation (not (plist-get record :execution-model))
                              "Not recorded at dispatch"))
           (cons "Target" (plist-get (plist-get config :transport) :label))
           (cons "Directory" (and directory
                                  (propertize (abbreviate-file-name directory)
                                              'help-echo directory)))
           nil)
     (pichat-jobs--time-rows record))))

(defun pichat-jobs--insert-run-instructions (record)
  "Insert the Instructions fold of run RECORD, unless it has no text.
It holds the job's instructions, the run input and the additional
instructions of Continue work, each folded when long."
  (let* ((guidance (plist-get (plist-get record :continuation) :guidance))
         (blocks (seq-filter
                  (lambda (block)
                    (and (stringp (nth 2 block)) (not (string-blank-p (nth 2 block)))))
                  (list (list nil 'task (plist-get (plist-get record :spec) :instructions))
                        (list "Run input" 'input (plist-get record :input))
                        (list "Additional instructions" 'guidance guidance)))))
    (when blocks
      (pichat-jobs--insert-fold 'instructions "Instructions")
      (when (member 'instructions pichat-jobs--expanded)
        (insert "\n")
        (pcase-dolist (`(,title ,key ,text) blocks)
          (when title (insert title "\n"))
          (pichat-jobs--insert-instructions text key))))))

(defun pichat-jobs--render-run (owner record)
  "Insert cached run RECORD's state, answer and relations for OWNER.
A heading names the work, its status, any verdict and its place in a run
chain.  What needs attention, runs it started and a few buttons for the
next step follow, then the answer.  Instructions and execution details
are folded below it."
  (let* ((id (plist-get record :id))
         (store (pichat-job-executor-store owner))
         (execution (gethash id (pichat-job-executor-contexts owner)))
         (session (and execution (pichat-job-execution-session execution)))
         (state (plist-get record :state))
         (conversation (pichat-job-conversation-p record))
         (chain (pichat-job-chain store id))
         (evidence (pichat-jobs--evidence owner record))
         (markdown (and (eq (car evidence) 'ok) (plist-get (cdr evidence) :response)))
         (captured-error (and (eq (car evidence) 'ok) (pichat-jobs--captured-error (cdr evidence))))
         (summary (and (null evidence) (plist-get record :summary)))
         (answer (or (not (string-blank-p (or markdown "")))
                     captured-error
                     (not (string-blank-p (or summary "")))))
         (workspace (pichat-jobs--insert-heading owner record chain)))
    (when conversation
      (let ((destination (plist-get record :destination)))
        (insert "This conversation · Pi session: " (plist-get destination :session-id)
                " · Runtime: " (plist-get destination :runtime-id) "\n"
                "Scheduled for: " (pichat-job-schedule-ui-time (plist-get (plist-get record :trigger) :due)) "\n")
        (when (equal state "scheduled")
          (insert "Emacs and this chat/runtime must remain alive. Sleep may delay delivery.\n"))
        (when-let* ((instant (plist-get (plist-get record :trigger) :dispatched-at)))
          (insert "Run now requested: " (pichat-job-schedule-ui-time instant) "\n"))
        (when (and (equal state "finished") (equal (plist-get record :result) "cancelled"))
          (insert "Not sent: " (or (plist-get record :reason) "Cancelled before dispatch") "\n"))
        (when-let* ((model (plist-get record :execution-model)))
          (insert "Verified dispatch model: " model "\n"))
        (insert "\n")))
    (when (and (not conversation)
               (plist-get (plist-get record :trigger) :dispatched-at))
      (let ((trigger (plist-get record :trigger)))
        (insert "Scheduled for: " (pichat-job-schedule-ui-time (plist-get trigger :due)) "\n"
                "Run now requested: " (pichat-job-schedule-ui-time (plist-get trigger :dispatched-at)) "\n\n")))
    (when (equal state "queued")
      (let* ((decision (pichat-job-admission store id pichat-jobs-max-concurrency))
             (blocker (plist-get decision :blocking-run))
             (other (and blocker (pichat-job-record store 'runs blocker))))
        (insert (format "Waiting reason: %s\n" (or (plist-get decision :reason) "Ready for dispatch")))
        (when-let* ((root (and (not workspace) (plist-get (plist-get record :workspace) :root))))
          (insert "In workspace: " (abbreviate-file-name root) "\n"))
        (when other
          (insert "Waiting for: ")
          (pichat-jobs--insert-link (pichat-jobs--label other)
                                    (lambda () (pichat-jobs--show-detail owner 'runs blocker)))
          (insert " · " (pichat-jobs--status owner other) "\n"))))
    (when session
      (when-let* ((attention (pichat-chat-pending-user-input-summary session)))
        (insert (format "Needs input: %s" attention))
        (when (pichat-jobs--chat-p owner record)
          (insert " · ")
          (pichat-jobs--insert-command record 'chat "View chat"))
        (insert "\n")))
    (pichat-jobs--insert-started owner record chain)
    (when (member (plist-get (plist-get record :dispatch) :state) '("not-dispatched" "interrupted"))
      (pichat-jobs--insert-followup owner record))
    (when (equal state "uncertain")
      (pichat-jobs--insert-inspection owner record evidence))
    (when (equal (plist-get (plist-get record :event) :completeness) "partial")
      (insert (propertize "Previous run context is partial or unavailable." 'face 'warning)
              "\n"))
    (when-let* ((warning (plist-get (plist-get record :continuation) :warning)))
      (insert (propertize (pichat-jobs--display warning) 'face 'warning) "\n"))
    (let ((continue (pichat-job-continuable-p record))
          ;; A run that is not a saved job's can become one.
          (save (and (equal state "finished") (not conversation)
                     (not (plist-get record :job-id)))))
      (when (or continue save)
        (insert "Next: ")
        (when continue
          (pichat-jobs--insert-command record 'continue "Continue work…"))
        (when (and continue save) (insert " · "))
        (when save
          (pichat-jobs--insert-command record 'save "Save as job…"))
        (insert "\n")))
    (let ((start (point)))
      (setq pichat-jobs--response-source nil)
      (when answer
        (insert "\n" (propertize "Answer" 'face 'bold) "\n"))
      (pcase (car evidence)
        ('ok
         (unless (string-blank-p (or markdown ""))
           (setq pichat-jobs--response-source markdown)
           (insert "\n" (pichat-response-view-render-markdown markdown (pichat-jobs--width))))
         (when captured-error (insert "\n" captured-error "\n"))
         (unless answer (insert "\nNo response captured.\n")))
        ('error (insert (format "\nResponse unavailable: %s\n" (cdr evidence))))
        (_ (if answer
               (insert "\nResponse preview (complete response not captured)\n\n" summary "\n")
             (when (member state '("finished" "uncertain"))
               (insert "\nNo response captured.\n")))))
      (put-text-property start (point) 'pichat-job-section 'response))
    ;; One blank line, whether or not the answer ends its line.
    (insert (if (bolp) "\n" "\n\n"))
    (pichat-jobs--insert-run-instructions record)
    (pichat-jobs--insert-fold 'execution "Execution details")
    (when (member 'execution pichat-jobs--expanded)
      (insert "\n")
      (let ((start (point)))
        (pichat-jobs--insert-rows (pichat-jobs--execution-rows owner record))
        ;; Lets a refresh keep point on its row when text above changes.
        (put-text-property start (point) 'pichat-job-section 'execution-details)))))

(defun pichat-jobs--render-job (owner record)
  "Insert job RECORD's instructions and details from OWNER."
  (let* ((id (plist-get record :id)) (spec (plist-get record :spec)))
    (pichat-jobs--insert-instructions (plist-get spec :instructions))
    (insert "Latest run: "
            (if-let* ((latest (pichat-jobs--latest (pichat-jobs--store) id)))
                (format "%s · %s" (pichat-jobs--status owner latest)
                        (pichat-jobs--summary-time latest))
              "Never run")
            "\n")
    (let ((schedule (plist-get record :schedule)))
      (unless (and (equal (plist-get (plist-get schedule :rule) :kind) "once")
                   (not (eq (plist-get schedule :enabled) t))
                   (equal (plist-get (plist-get schedule :last) :state) "submitted"))
        (pichat-job-schedule-ui-insert owner record)))
    (when (pichat-job-source-diverged-p record)
      (insert (propertize "Saved edits differ from last import. Reimport requires replacement confirmation.\n"
                          'face 'warning)))
    (insert (format "Workspace: %s · %s%s\n\n"
                    (propertize (abbreviate-file-name (or (plist-get spec :directory) "Selected project"))
                                'help-echo (plist-get spec :directory))
                    (plist-get (plist-get (plist-get spec :configuration) :transport) :label)
                    (if (equal (pichat-job-concurrency spec) "job") ""
                      (concat " · Runs at once: "
                              (pichat-jobs-concurrency-text (pichat-job-concurrency spec))))))
    (pichat-jobs--disclosure 'definition "Details")
    (when (member 'definition pichat-jobs--expanded)
      (insert "\n")
      (when-let* ((source (plist-get record :source)))
        (insert "Imported from: " (plist-get source :file) "\n"))
      (pichat-jobs--insert-settings spec)
      (when-let* ((prompt (plist-get spec :input)))
        (insert "Run input: asked when run (" (pichat-jobs--display prompt) ")\n"))
      (when (plist-get spec :after-job-id)
        (insert (format "After this run: %s\n"
                        (pichat-job--after-job-title (plist-get spec :after-job-id)))))
      (pichat-job-schedule-ui-insert owner record t))))

(defun pichat-jobs--render-detail ()
  "Render this report from cached records: a job, a job run or a run chain."
  (if (eq (car pichat-jobs--detail) 'chain)
      (pichat-jobs--render-chain)
    (pichat-jobs--render-record)))

(defun pichat-jobs--render-record ()
  "Render exact cached details with progressive disclosure of captured inputs."
  (let* ((owner pichat-jobs--owner)
         (kind (car pichat-jobs--detail)) (id (cdr pichat-jobs--detail))
         (record (seq-find (lambda (item) (equal (plist-get item :id) id))
                           (pichat-job-records (pichat-jobs--store) kind)))
         (spec (plist-get record :spec))
         (inhibit-read-only t)
         (position (pichat-jobs--reading-position (point)))
         (windows (mapcar (lambda (window)
                            (list window (pichat-jobs--reading-position (window-start window))
                                  (pichat-jobs--reading-position (window-point window))))
                          (get-buffer-window-list (current-buffer) nil t))))
    (erase-buffer)
    (cond
     ((null record)
      (setq pichat-jobs--response-source nil)
      (insert (if (eq kind 'jobs) "Job deleted. Run history is preserved.\n"
                "Run deleted. Evidence and saved session retained.\n")))
     ((eq pichat-jobs--section 'raw)
      (insert (pp-to-string record)))
     ((eq pichat-jobs--section 'diagnostics)
      (insert "Recorded execution diagnostics\n\n"
              (or (plist-get record :reason) "No execution note recorded.")
              "\n\nRuntime logs are unavailable (no retained runtime).\n"))
     (t
      (if (eq kind 'jobs)
          (pichat-jobs--render-job owner record)
        (pichat-jobs--render-run owner record))))
    (setq header-line-format
          (propertize
           (replace-regexp-in-string
            "%" "%%"
            (pichat-jobs--display
             (if (and (eq kind 'runs) (plist-get record :label))
                 (format "%s · %s" (plist-get record :label) (plist-get spec :title))
               (plist-get spec :title)))
            t t)
           'face 'bold))
    (goto-char (pichat-jobs--restore-position position))
    (dolist (saved windows)
      (when (window-live-p (car saved))
        (set-window-start (car saved) (pichat-jobs--restore-position (cadr saved)) t)
        (set-window-point (car saved) (pichat-jobs--restore-position (caddr saved)))))
    (set-buffer-modified-p nil)))

(defun pichat-jobs-detail-refresh ()
  "Refresh the inspected report from durable evidence at its displayed width."
  (interactive)
  (pichat-jobs--render-detail))

(defun pichat-jobs-preview ()
  "Toggle a read-only details preview, preserving selection in Jobs/Runs."
  (interactive)
  (let* ((id (pichat-jobs-id-at-point))
         (buffer (get-buffer (pichat-jobs--detail-buffer-name pichat-jobs--kind id)))
         (window (and buffer (get-buffer-window buffer t))))
    (if window (quit-window nil window)
      (save-selected-window (pichat-jobs-details)))))

(defvar pichat-jobs-detail-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map pichat-view-mode-map)
    (define-key map (kbd "RET") #'push-button)
    (define-key map (kbd "TAB") #'pichat-jobs-detail-tab)
    (define-key map (kbd "<tab>") #'pichat-jobs-detail-tab)
    (define-key map (kbd "<backtab>") #'backward-button)
    (define-key map (kbd "S-TAB") #'backward-button)
    (define-key map (kbd "S-<tab>") #'backward-button)
    (define-key map (kbd "g") #'revert-buffer)
    (define-key map (kbd "a") #'pichat-jobs-actions)
    (define-key map (kbd "l") #'pichat-jobs-chain)
    (define-key map (kbd "w") #'pichat-jobs-copy-response)
    (define-key map (kbd "m") #'pichat-jobs-mark)
    (define-key map (kbd "u") #'pichat-jobs-unmark)
    (define-key map (kbd "j") #'pichat-jobs-open-run)
    (define-key map (kbd "k") #'pichat-jobs-cancel)
    map))
(define-derived-mode pichat-jobs-detail-mode pichat-view-mode "PiChat Job Details"
  "Read-only cached job/run details with contextual commands.
\\<pichat-jobs-detail-mode-map>A run report starts with a heading: the work, its status and any
verdict, and its place in a run chain.  Runs it started and what needs
attention follow, then the answer.  Below it, Instructions and Execution
details are folded; \\[pichat-jobs-detail-tab] on a fold opens or closes it.
A few buttons offer the next step, such as View chat for a question, and
run the Actions entry of the same name.  \\[pichat-jobs-detail-tab] elsewhere
moves between buttons and links, \\[backward-button] back.
\\[pichat-jobs-actions] opens Actions; its Inspect raw settings shows every
recorded field, such as IDs and tools.
\\[pichat-jobs-chain] opens the run chain the run belongs to.
\\[pichat-jobs-copy-response] copies this run's answer, \\[pichat-jobs-mark] selects the run and
\\[pichat-jobs-unmark] deselects it; see `pichat-jobs-selected-runs'.
\\[pichat-jobs-open-run] opens another run's report, chosen by completion, and
\\[pichat-jobs-cancel] cancels this run after confirmation.
With Evil Normal state, use g a, g l, g y, g m, g u, g j and g k."
  (setq-local revert-buffer-function
              (lambda (&rest _) (pichat-jobs-detail-refresh)))
  (add-hook 'window-size-change-functions #'pichat-jobs--resize nil t)
  (add-hook 'pichat-job-executor-changed-functions #'pichat-jobs--changed)
  (setq-local truncate-lines nil truncate-partial-width-windows nil)
  (visual-line-mode 1)
  (pichat-response-view-install-faces))

(defun pichat-jobs-details ()
  "Open details for the selected job or job run without starting work."
  (interactive)
  (pichat-jobs--show-detail pichat-jobs--owner pichat-jobs--kind
                            (pichat-jobs-id-at-point)))

;;; The composer owns a detached draft, never a live runtime.  Captures survive
;;; instruction edits.  Explicit execution changes re-resolve after review.

(cl-defstruct (pichat-job--composer (:constructor pichat-job--composer-create))
  "Detached working copy of a job or scheduled continuation.
EDITOR is nil for a menu over a list, report or chat.  For a job composer
buffer, which is then the origin and holds the instructions, it names the
surface in use: `text' for the buffer, `menu' for its options menu."
  kind origin origin-owner owner context draft job run conversation due
  closed pending submitted-run-id tool-discovery editor)

(defclass pichat-job--composer-prefix (pichat-transient-draft-prefix) ()
  "Prefix whose value is a job composer rather than infix arguments.")

(cl-defmethod transient-init-value ((object pichat-job--composer-prefix))
  "Initialize OBJECT without loading any persisted menu values."
  (oset object value nil))

(cl-defmethod transient-prefix-value ((object pichat-job--composer-prefix))
  "Return the current composer for OBJECT's command."
  (pichat-transient-draft (oref object command)))

(defun pichat-job--menu-composer ()
  "Return the job composer owned by the menu, if any."
  (transient-args 'pichat-job-edit-menu))

(defun pichat-job--close-context (scope)
  "Invalidate SCOPE before cancelling owned discovery and late returns."
  (setf (pichat-job--composer-closed scope) t)
  (when-let* ((discovery (pichat-job--composer-tool-discovery scope)))
    (pichat-tool-discovery-draft-reset discovery nil)))

(defun pichat-job--compose (owner kind &optional spec run capture)
  "Open the job composer for OWNER in mode KIND.
SPEC and RUN supply initial job settings and an optional prior job run.
CAPTURE identifies a conversation when composing a scheduled continuation."
  (let* ((draft (pichat-job--make-draft spec nil default-directory))
         (scope (pichat-job--composer-create
                 :kind kind :origin (current-buffer)
                 :origin-owner pichat-jobs--owner :owner owner
                 :context (pichat-job--edit-context)
                 :draft draft :run (and run (pichat-job--copy run))
                 :conversation capture)))
    (pcase kind
      ('repeat (setf (plist-get draft :repeat-of) (plist-get run :id)))
      ('continue (setf (plist-get draft :continue-of) (plist-get run :id)
                       (plist-get draft :guidance) "")))
    (setf (pichat-job--composer-draft scope) draft)
    (pichat-job--settings-start scope)
    scope))

(defun pichat-job--composer-edit-p ()
  "Whether this composer edits a saved definition."
  (pichat-job--composer-job (pichat-job--menu-composer)))

(defun pichat-job--composer-runnable-p ()
  "Whether this invocation offers independent execution."
  (not (memq (pichat-job--composer-kind (pichat-job--menu-composer)) '(edit save-as schedule))))

(defun pichat-job--composer-savable-p ()
  "Whether this composer offers saving a new reusable definition."
  (and (not (pichat-job--composer-edit-p))
       (not (pichat-job--composer-conversation-p))
       (not (pichat-job--settings-continuation-p))))

(defun pichat-job--composer-conversation-p ()
  "Whether this invocation schedules in its exact originating conversation."
  (eq (pichat-job--composer-kind (pichat-job--menu-composer)) 'schedule))

(defun pichat-job--composer-fixed-source-p ()
  "Whether workspace/name/target changes would change the captured source."
  (or (pichat-job--composer-conversation-p) (pichat-job--settings-continuation-p)))

(defun pichat-job--composer-check (scope)
  "Require current SCOPE with no pending picker or prior final action.
In a job composer buffer, also take the buffer's text as the instructions."
  (pichat-transient-check-target
   (pichat-job--settings-current-p scope)
   "Job context changed or closed. Reopen the composer")
  (when (pichat-job--composer-pending scope) (user-error "Finish the pending picker first"))
  (pichat-job--compose-sync scope))

(defun pichat-job--composer-submit (scope save)
  "Save or submit SCOPE through existing capture/admission paths.
SAVE creates a definition only.  Failures retain a recoverable detached draft."
  (let ((token (list 'submission)))
    (condition-case err
        (progn
          (pichat-job--composer-check scope)
          (when (eq (pichat-job--composer-kind scope) 'schedule)
            (user-error "Use explicit Schedule for this conversation"))
          (when (pichat-job--composer-job scope) (user-error "Use Save in the saved-job editor"))
          (when (and (not save) (eq (pichat-job--composer-kind scope) 'save-as))
            (user-error "Save as job does not execute work"))
          (let* ((draft (pichat-job--composer-draft scope))
                 (owner (pichat-job--composer-owner scope))
                 (store (pichat-job-executor-store owner))
                 (continuation (plist-get draft :continue-of)) spec capture input id)
            (when (and save continuation)
              (user-error "Continuation is one run, not a reusable job"))
            (when (and save (not (pichat-job--text-p (plist-get draft :title))))
              (user-error "Review Name before saving a job"))
            (setf (pichat-job--composer-pending scope) token)
            (with-current-buffer (pichat-job--composer-origin scope)
              (let ((pichat-job--draft draft) (pichat-jobs--owner owner))
                (setq spec (pichat-job--submission-spec))))
            ;; Repeat and continuation reuse the earlier run's input.  Ask only
            ;; when there is none to reuse and the definition declares a prompt.
            ;; A repeated or continued follow-up keeps its envelope instead.
            (unless (or save
                        (and (or continuation (plist-get draft :repeat-of))
                             (plist-get (pichat-job--composer-run scope) :event)))
              (setq input (or (and (or continuation (plist-get draft :repeat-of))
                                   (plist-get spec :input)
                                   (plist-get (pichat-job--composer-run scope) :input))
                              (pichat-jobs--read-input spec))))
            (when continuation
              (setq capture (pichat-job-continuation-context
                             store (pichat-job-record store 'runs continuation)))
              (when (plist-get capture :warning)
                (unless (yes-or-no-p "Continue with incomplete context? ")
                  (user-error "Continuation not submitted"))))
            ;; Capture/confirmation may have processed asynchronous events.
            (unless (and (pichat-job--settings-current-p scope)
                         (eq (pichat-job--composer-pending scope) token))
              (user-error "Job context changed. Reopen the composer"))
            (setq id
                  (if save (pichat-job-save store spec)
                    (pichat-job-executor-submit-options
                     owner (list :spec spec :repeat-of (plist-get draft :repeat-of)
                                 :continue-of continuation
                                 :guidance (plist-get draft :guidance)
                                 :capture capture :input input)
                     (lambda (accepted-id)
                       ;; Commit is final even if later refresh/dispatch fails.
                       (setf (pichat-job--composer-submitted-run-id scope) accepted-id)
                       (pichat-job--close-context scope)))))
            (pichat-job--close-context scope)
            ;; A job composer buffer is done; its report takes its place.
            (when (pichat-job--composer-editor scope)
              (pichat-view-close (pichat-job--composer-origin scope) t))
            (cond
             (save
              (pichat-jobs--changed owner)
              (pichat-jobs--show-detail owner 'jobs id)
              (message "Saved job. Nothing started"))
             ((pichat-job--composer-editor scope)
              (pichat-jobs--show-detail owner 'runs id)
              (message "PiChat queued %s once. No job saved" id))
             (t
              ;; There is no setup view to kill, and no worker chat to select.
              (pichat-view-focus (pichat-job--composer-origin scope))
              (message "PiChat queued %s. Inspect it in Jobs → Runs" id)))))
      ((error quit)
       (if (and scope (pichat-job--composer-closed scope))
           (when-let* ((id (pichat-job--composer-submitted-run-id scope)))
             (message "PiChat queued %s before error. Inspect Jobs → Runs" id))
         (when (and scope (eq (pichat-job--composer-pending scope) token))
           (setf (pichat-job--composer-pending scope) nil))
         (pichat-job--settings-show scope))
       (signal (car err) (cdr err))))))

(defun pichat-job--default-title (text)
  "Return a job name made from the first nonblank line of TEXT."
  (truncate-string-to-width (string-trim (car (split-string text "\n" t "[ \t]+")))
                            60 nil nil "…"))

(defun pichat-job--composer-ask-name (scope)
  "Read a name for SCOPE's job, suggesting one made from its instructions."
  (let* ((draft (pichat-job--composer-draft scope))
         (default (pichat-job--default-title (plist-get draft :instructions)))
         (token (list 'name)) name)
    (setf (pichat-job--composer-pending scope) token)
    (unwind-protect
        (setq name (string-trim (read-string (format-prompt "Job name" default) nil
                                             'pichat-job-name-history default)))
      (when (eq token (pichat-job--composer-pending scope))
        (setf (pichat-job--composer-pending scope) nil)))
    (unless (and (pichat-job--settings-current-p scope)
                 (eq draft (pichat-job--composer-draft scope)))
      (user-error "Job draft changed. Save it again"))
    (when (string-empty-p name) (user-error "Job name is required. Nothing saved"))
    (let ((updated (copy-tree draft t)))
      (setf (plist-get updated :title) name (plist-get updated :dirty) t)
      (setf (pichat-job--composer-draft scope) updated))))

(defun pichat-job--composer-finish (scope save)
  "Run SCOPE's work once, or SAVE it as a job, asking for what is missing.
Saving without a name asks for one.  Without a model, list the models;
choosing one continues, and quitting starts and saves nothing."
  (condition-case err
      (progn
        (pichat-job--composer-check scope)
        (unless (pichat-job--text-p (plist-get (pichat-job--composer-draft scope) :instructions))
          (user-error "Write the instructions first"))
        (when (and save
                   (not (memq (pichat-job--composer-kind scope) '(edit schedule)))
                   (not (plist-get (pichat-job--composer-draft scope) :continue-of))
                   (not (pichat-job--text-p
                         (plist-get (pichat-job--composer-draft scope) :title))))
          (pichat-job--composer-ask-name scope)))
    ((error quit)
     (pichat-job--settings-show scope)
     (signal (car err) (cdr err))))
  (let ((draft (pichat-job--composer-draft scope)))
    (if (or (plist-get draft :spec)
            (stringp (plist-get (plist-get draft :profile) :model)))
        (pichat-job--composer-submit scope save)
      (setf (pichat-job--composer-pending scope) (list 'picker))
      (message "Choose a model to %s" (if save "save the job" "run once"))
      (pichat-job--settings-model scope (copy-tree draft t)
                                  (lambda () (pichat-job--composer-finish scope save))))))

(transient-define-suffix pichat-job-composer-run ()
  "Submit independent work once, without saving a definition.
Ask for a model when none is chosen."
  (interactive)
  (pichat-job--composer-finish (pichat-job--menu-composer) nil))

(transient-define-suffix pichat-job-composer-save ()
  "Save a reusable definition without starting work.
Ask for a name, and a model when none is chosen."
  (interactive)
  (pichat-job--composer-finish (pichat-job--menu-composer) t))

(defvar-local pichat-job--inspection-scope nil)

(defun pichat-job-composer-inspection-return ()
  "Return from full-value inspection to its exact composer."
  (interactive)
  (let ((scope pichat-job--inspection-scope))
    (pichat-view-return (pichat-job--composer-origin scope) t)
    (pichat-job--settings-show scope)))

(defvar pichat-job-composer-review-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "t") #'pichat-job-composer-inspection-return)
    map))

(define-derived-mode pichat-job-composer-review-mode pichat-view-mode "PiChat Job Review"
  "Inspect staged work in full; t returns to the composer."
  (setq-local truncate-lines nil)
  (visual-line-mode 1))

(transient-define-suffix pichat-job-composer-inspect ()
  "Inspect full staged instructions and execution captures without resolving."
  (interactive)
  (let* ((scope (pichat-job--menu-composer))
         (draft (and scope (pichat-job--composer-draft scope))) buffer)
    (pichat-job--composer-check scope)
    (setq buffer (generate-new-buffer (pichat-buffer-name "Job Review")))
    (with-current-buffer buffer
      (pichat-job-composer-review-mode)
      (setq pichat-job--inspection-scope scope)
      (let ((inhibit-read-only t))
        (insert (format "Name: %s\nWorkspace: %s\nAfter this run: %s\nRun input prompt: %s\nRuns at once: %s\n\nInstructions:\n"
                        (plist-get draft :title) (if (plist-get draft :global-root)
                                                     "Selected project (local)"
                                                   (plist-get draft :directory))
                        (let ((pichat-jobs--owner (pichat-job--composer-owner scope)))
                          (pichat-job--after-job-title (plist-get draft :after-job-id)))
                        (or (plist-get draft :input) "None")
                        (pichat-jobs-concurrency-text
                         (or (plist-get draft :concurrency) "job")))
                (plist-get draft :instructions) "\n\n")
        (when-let* ((input (and (plist-get draft :input)
                                (or (plist-get draft :repeat-of) (plist-get draft :continue-of))
                                (plist-get (pichat-job--composer-run scope) :input))))
          (insert "Run input (reused from the earlier run):\n" input "\n\n"))
        ;; A follow-up keeps the envelope of the run whose stop it handles.
        (when-let* ((event (and (or (plist-get draft :repeat-of) (plist-get draft :continue-of))
                                (plist-get (pichat-job--composer-run scope) :event))))
          (insert (format "After run of (kept from the earlier run): %s · %s\n\n"
                          (pichat-jobs--display (plist-get event :title))
                          (plist-get event :run-id))))
        (when (plist-get draft :continue-of)
          (insert "Additional guidance:\n" (plist-get draft :guidance) "\n\n"))
        (when-let* ((run (and (plist-get draft :continue-of) (pichat-job--composer-run scope))))
          (insert "Previous run context (untrusted):\n"
                  (plist-get (pichat-job-continuation-context
                              (pichat-job-executor-store (pichat-job--composer-owner scope)) run)
                             :context)
                  "\n\n"))
        (when-let* ((capture (pichat-job--composer-conversation scope)))
          (insert "This conversation (provenance, not restart authorization):\n"
                  (pp-to-string (plist-get capture :destination)) "\n"))
        (insert (if (plist-get draft :spec) "Captured execution (may be sensitive):\n"
                  "Staged execution profile (not yet captured):\n")
                (pp-to-string (or (plist-get (plist-get draft :spec) :configuration)
                                  (plist-get draft :profile)))))
      (goto-char (point-min)))
    (pichat-view-display buffer 'pichat-details t)))

(defun pichat-job--composer-heading ()
  "Describe this invocation and context-specific warnings, not usage help."
  (let* ((scope (pichat-job--menu-composer)) (draft (pichat-job--composer-draft scope))
         (preset (plist-get (plist-get (plist-get draft :spec) :configuration) :preset)))
    (mapconcat
     (lambda (line)
       (with-temp-buffer
         (insert line)
         (let ((fill-column (max 30 (min 76 (- (frame-width) 4)))))
           (fill-region (point-min) (point-max)))
         (buffer-string)))
     (split-string
      (concat (pcase (pichat-job--composer-kind scope)
                ('edit (if (plist-get draft :global-root)
                           "Edit global job · Workspace: Selected project · Target: local"
                         "Edit job"))
                ('repeat "Repeat run")
                ('continue "Continue work")
                ('save-as "Save as job")
                ('schedule "Schedule · This conversation")
                (_ "New job"))
              (when (and preset
                         (condition-case nil
                             (not (equal preset (pichat-job-launch--preset
                                                 (pichat-presets-resolve
                                                  (intern (plist-get preset :name))))))
                           (error t)))
                "\nCurrent preset differs or is unavailable. Captured settings remain in use.")
              (when-let* ((run (and (plist-get draft :continue-of) (pichat-job--composer-run scope)))
                          (warning (plist-get
                                    (pichat-job-continuation-context
                                     (pichat-job-executor-store (pichat-job--composer-owner scope)) run)
                                    :warning)))
                (concat "\n" warning)))
      "\n")
     "\n")))

(defun pichat-job--make-draft (spec id directory &optional global-root)
  "Return detached editable work from SPEC/ID, defaulting to DIRECTORY.
For global jobs use GLOBAL-ROOT for pickers, never as a run directory."
  (list :spec (and spec (pichat-job--copy spec)) :id id :global-root global-root
        :directory (or global-root (plist-get spec :directory)
                       (pichat-project-root directory) directory)
        :instructions (or (plist-get spec :instructions) "")
        :title (or (plist-get spec :title) "")
        :after-job-id (plist-get spec :after-job-id)
        :input (plist-get spec :input)
        :concurrency (plist-get spec :concurrency)
        :profile (list :preset pichat-default-preset :target 'inferred
                       :model (or pichat-default-model 'prompt) :tools nil)
        :dirty nil))

;;; A job composer buffer starts with the instructions.  It is the origin of
;;; its composer: its text is the draft's instructions, and its options menu
;;; edits the same draft.  It lives until it runs, saves or is discarded.

(defvar-local pichat-job--compose-overlay nil
  "Overlay that shows the draft's settings above the instructions.")

(defvar pichat-job-compose-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "C-c C-c") #'pichat-job-compose-run)
    (define-key map (kbd "C-c C-s") #'pichat-job-compose-save)
    (define-key map (kbd "C-c C-o") #'pichat-job-compose-options)
    (define-key map (kbd "C-c C-k") #'pichat-job-compose-discard)
    map)
  "Keymap of a job composer buffer.")

(define-derived-mode pichat-job-compose-mode text-mode "PiChat-Job"
  "Write instructions, then run them once or save them as a job.
The lines above the text show the workspace, target, preset and model;
they are not part of the instructions.  Nothing starts until you run or
save, and each asks only for what is missing: a model when none is
configured, and a name when saving.  Running once saves no job.

\\[pichat-job-compose-options] shows the other settings: name,
workspace, after-run job, run input prompt, runs at once, preset,
model, tools and target.  Changing them keeps the text.

\\{pichat-job-compose-mode-map}"
  (setq-local header-line-format
              (substitute-command-keys
               "\\<pichat-job-compose-mode-map>\\[pichat-job-compose-run] Run once  \
\\[pichat-job-compose-save] Save job  \\[pichat-job-compose-options] Options  \
\\[pichat-job-compose-discard] Discard")))

(defun pichat-job--compose-buffer (owner)
  "Return OWNER's open job composer buffer, or nil."
  (seq-find (lambda (buffer)
              (let ((scope (buffer-local-value 'pichat-job--settings buffer)))
                (and scope
                     (eq 'pichat-job-compose-mode (buffer-local-value 'major-mode buffer))
                     (eq owner (pichat-job--composer-owner scope))
                     (not (pichat-job--composer-closed scope)))))
            (buffer-list)))

(defun pichat-job--compose-settings (scope)
  "Describe the workspace and settings of SCOPE's draft in a few lines.
Optional settings appear only when set."
  (let* ((draft (pichat-job--composer-draft scope))
         (config (plist-get (plist-get draft :spec) :configuration))
         (profile (plist-get draft :profile))
         (directory (plist-get draft :directory))
         (target (if config
                     (plist-get (plist-get config :transport) :label)
                   (let ((target (plist-get profile :target)))
                     (or (ignore-errors
                           (pichat-transport-label
                            (pichat-transport-resolve
                             directory (unless (eq target 'inferred) target))))
                         (format "%s" target)))))
         (preset (if config (plist-get (plist-get config :preset) :name)
                   (plist-get profile :preset)))
         (model (if config (plist-get config :model) (plist-get profile :model))))
    (concat
     "Workspace: " (pichat-jobs--display (abbreviate-file-name directory)) "\n"
     (format "Target: %s · Preset: %s · Model: %s\n"
             (pichat-jobs--display (format "%s" target))
             (pichat-jobs--display (format "%s" preset))
             (if (stringp model) (pichat-jobs--display model) "chosen when you run"))
     (when (pichat-job--text-p (plist-get draft :title))
       (concat "Name: " (pichat-jobs--display (plist-get draft :title)) "\n"))
     (when (plist-get draft :after-job-id)
       (concat "After this run: "
               (let ((pichat-jobs--owner (pichat-job--composer-owner scope)))
                 (pichat-job--after-job-title (plist-get draft :after-job-id)))
               "\n"))
     (when (plist-get draft :input)
       (concat "Run input: asked when run (" (pichat-jobs--display (plist-get draft :input))
               ")\n"))
     (when (plist-get draft :concurrency)
       (concat "Runs at once: " (pichat-jobs-concurrency-text (plist-get draft :concurrency))
               "\n")))))

(defun pichat-job--compose-summary (scope)
  "Show the settings of SCOPE's draft above its job composer buffer's text."
  (let ((buffer (pichat-job--composer-origin scope)))
    (when (buffer-live-p buffer)
      (with-current-buffer buffer
        (unless (overlayp pichat-job--compose-overlay)
          ;; Empty and not advancing: text typed at the start stays below.
          (setq pichat-job--compose-overlay (make-overlay 1 1 nil nil nil)))
        (move-overlay pichat-job--compose-overlay (point-min) (point-min))
        (overlay-put pichat-job--compose-overlay 'before-string
                     (concat (propertize (pichat-job--compose-settings scope)
                                         'face 'shadow)
                             "\n"))))))

(defun pichat-job--compose-sync (scope)
  "Make the text of SCOPE's job composer buffer its draft's instructions.
Do nothing for a composer without such a buffer."
  (when (pichat-job--composer-editor scope)
    (let ((text (with-current-buffer (pichat-job--composer-origin scope)
                  ;; All of it, also when narrowed.
                  (save-restriction
                    (widen)
                    (buffer-substring-no-properties (point-min) (point-max)))))
          (draft (pichat-job--composer-draft scope)))
      (unless (equal text (plist-get draft :instructions))
        (let ((updated (copy-tree draft t)))
          (setf (plist-get updated :instructions) text
                (plist-get updated :dirty) t)
          (setf (pichat-job--composer-draft scope) updated))))))

;;;###autoload
(defun pichat-job-new (&optional directory)
  "Write instructions in a job composer buffer, then run them or save a job.
The job works in the project of DIRECTORY, by default the current one.
Nothing starts until you run or save; see `pichat-job-compose-mode'.  If
a job composer buffer is open already, show it instead.  Return it."
  (interactive)
  (let ((owner (pichat-jobs--engine)))
    (if-let* ((open (pichat-job--compose-buffer owner)))
        (progn
          (pichat-view-display open 'pichat-compose)
          (message "%s" (substitute-command-keys
                         "A job draft is open. \\<pichat-job-compose-mode-map>\
\\[pichat-job-compose-discard] discards it"))
          open)
      (let* ((directory (or directory default-directory))
             (buffer (generate-new-buffer (pichat-buffer-name "Job" "new"))))
        (with-current-buffer buffer
          (pichat-job-compose-mode)
          (setq default-directory (file-name-as-directory directory))
          (setq pichat-job--settings
                (pichat-job--composer-create
                 :kind 'new :origin buffer :owner owner :editor 'text
                 :context (pichat-job--edit-context)
                 :draft (pichat-job--make-draft nil nil directory)))
          (add-hook 'kill-buffer-hook #'pichat-job--settings-origin-killed nil t)
          (pichat-job--compose-summary pichat-job--settings))
        (pichat-view-display buffer 'pichat-compose)))))

(defun pichat-job--compose-current ()
  "Return the composer of this job composer buffer; make the text its surface."
  (let ((scope pichat-job--settings))
    (unless (and (derived-mode-p 'pichat-job-compose-mode) scope)
      (user-error "Not a job composer buffer. Use M-x pichat-job-new"))
    (pichat-transient-check-target
     (pichat-job--settings-current-p scope)
     "Job draft closed. Start another with M-x pichat-job-new")
    (setf (pichat-job--composer-editor scope) 'text)
    scope))

(defun pichat-job-compose-run ()
  "Run this buffer's instructions once without saving a job.
Ask for a model when none is set, and for run input when the draft has
a run input prompt.  The run's report then replaces this buffer."
  (interactive)
  (pichat-job--composer-finish (pichat-job--compose-current) nil))

(defun pichat-job-compose-save ()
  "Save this buffer's instructions and settings as a job without running it.
Ask for a name, suggesting the first line, and for a model when none is
set.  The job's report then replaces this buffer."
  (interactive)
  (pichat-job--composer-finish (pichat-job--compose-current) t))

(defun pichat-job-compose-options ()
  "Show the other settings of this buffer's draft in the composer menu.
In the menu, \\`i' returns to the text and \\`C-g' leaves the menu; both
keep the draft."
  (interactive)
  (let ((scope (pichat-job--compose-current)))
    (pichat-job--composer-check scope)
    (setf (pichat-job--composer-editor scope) 'menu)
    (pichat-job--settings-show scope)))

(defun pichat-job-compose-discard ()
  "Discard this buffer's draft without running or saving anything.
Ask first when the buffer has text."
  (interactive)
  (unless (derived-mode-p 'pichat-job-compose-mode)
    (user-error "Not a job composer buffer"))
  (when (and (not (string-blank-p (save-restriction (widen) (buffer-string))))
             (not (y-or-n-p "Discard this job draft? ")))
    (user-error "Draft kept"))
  (when pichat-job--settings
    (pichat-job--close-context pichat-job--settings))
  (pichat-view-close (current-buffer) t)
  (message "Job draft discarded. Nothing started"))

(defun pichat-job--continuation-notice-context ()
  "Return this chat's exact notice context, rejecting rebound/dead sources."
  (pcase-let ((`(,owner ,id ,capture) pichat-job-executor--continuation-notice))
    (unless (and (derived-mode-p 'pichat-chat-mode)
                 (eq (current-buffer) (plist-get capture :buffer))
                 (pichat-job-conversation-notice-p capture)
                 (pichat-job-record (pichat-job-executor-store owner) 'runs id))
      (user-error "Scheduled-continuation notice is stale. Inspect Jobs Runs"))
    (list owner id capture)))

(defun pichat-job-review-continuation ()
  "Open the cancelled scheduled continuation named in this chat's notice."
  (interactive)
  (pcase-let ((`(,owner ,id ,_capture) (pichat-job--continuation-notice-context)))
    (pichat-jobs--show-detail owner 'runs id)))

(defun pichat-jobs--reschedule-source (owner run)
  "Return RUN's retained source in OWNER for explicit renewed review.
Use only live captures or exact chat notices, never resolve stored runtime IDs.
Finished work without a not-sent notice is not a rescheduling authority.
Check availability only; capture and verify history when opening the composer."
  (when (pichat-job-conversation-p run)
    (let* ((id (plist-get run :id))
           (capture
            (cond
             ((member (plist-get run :state) '("scheduled" "queued"))
              (gethash id (pichat-job-executor-conversations owner)))
             ((and (equal (plist-get run :state) "finished")
                   (equal (plist-get run :result) "cancelled"))
              (seq-some
               (lambda (buffer)
                 (let ((notice (buffer-local-value 'pichat-job-executor--continuation-notice buffer)))
                   (when (and (eq owner (car notice)) (equal id (cadr notice))
                              (eq buffer (plist-get (nth 2 notice) :buffer)))
                     (nth 2 notice))))
               (buffer-list))))))
      (when (and capture
                 (equal (plist-get run :destination) (plist-get capture :destination))
                 (pichat-job-conversation-notice-p capture)
                 (let ((session (plist-get capture :session)))
                   (and (pichat-job-conversation-available-p session)
                        (pichat-job-conversation--model session)
                        (pichat-chat-canonical-entry-cache session))))
        capture))))

(defun pichat-jobs--compose-reschedule (owner run source)
  "Review RUN's prompt in a fresh capture of exact live SOURCE for OWNER.
Opening or cancelling this composer leaves the original job run unchanged."
  (unless (and source (pichat-job-conversation-notice-p source))
    (user-error "Originating conversation unavailable. Schedule from its chat"))
  (let* ((capture (pichat-job-conversation-capture (plist-get source :session)))
         (spec (pichat-job-conversation-spec capture (plist-get (plist-get run :spec) :instructions))))
    (pichat-job--compose owner 'schedule spec nil capture)))

(defun pichat-job-reschedule-continuation ()
  "Review a fresh capture and the cancelled prompt; never reschedule silently.
No time is selected.  Choose When and explicitly Schedule to authorize it."
  (interactive)
  (pcase-let* ((`(,owner ,id ,source) (pichat-job--continuation-notice-context))
               (run (pichat-job-record (pichat-job-executor-store owner) 'runs id)))
    (pichat-jobs--compose-reschedule owner run source)))

;;;###autoload
(defun pichat-job-schedule-continuation ()
  "Schedule a one-shot prompt in this exact live Pi conversation.
The shared composer starts with `continue' and no selected time.  Edit the
instructions and choose When, then explicitly Schedule.  Opening or
cancelling the composer sends nothing and preserves the chat draft.

Execution settings are inherited read-only; inspect full settings and
conversation provenance with the composer's inspection action.
Emacs and the captured chat/runtime must remain alive.  Submitted input
invalidates the scheduled continuation; renaming and model selection do not.
Execution uses
Pi's verified current model; no other conversation or runtime is substituted.
Sleep may delay delivery, and quota availability is not checked.
Review or cancel the scheduled continuation in Jobs Runs."
  (interactive)
  (unless (derived-mode-p 'pichat-chat-mode) (user-error "Invoke scheduling from its owning Pi chat"))
  (let* ((capture (pichat-job-conversation-capture pichat-chat-session))
         (spec (pichat-job-conversation-spec capture "continue")))
    (pichat-job--compose (pichat-jobs--engine) 'schedule spec nil capture)))

(transient-define-suffix pichat-job-composer-when ()
  "Choose a future local date/time using Org's calendar.
Enter just a time such as 15:30, or +1d 09:00 for tomorrow morning.
The default is the current selection or about five minutes ahead.
This stages the time only; Schedule remains a separate explicit action."
  (interactive)
  (let ((scope (pichat-job--menu-composer)) (token (list 'time)))
    (pichat-job--composer-check scope)
    (unless (pichat-job--composer-conversation scope) (user-error "Not an existing-conversation composer"))
    (setf (pichat-job--composer-pending scope) token)
    (unwind-protect
        (let ((due (pichat-job-schedule-ui-read-time (pichat-job--composer-due scope))))
          (unless (and (pichat-job--settings-current-p scope) (eq token (pichat-job--composer-pending scope)))
            (user-error "Conversation or composer changed. Reopen scheduling"))
          (unless (> due (float-time)) (user-error "Choose a future time"))
          (setf (pichat-job--composer-due scope) due))
      (when (eq token (pichat-job--composer-pending scope)) (setf (pichat-job--composer-pending scope) nil))
      (pichat-job--settings-show scope))))

(transient-define-suffix pichat-job-composer-schedule ()
  "Authorize exactly this reviewed one-shot; save no reusable definition."
  (interactive)
  (let* ((scope (pichat-transient-check-target
                 (pichat-job--menu-composer) "Composer closed. Reopen Schedule"))
         (capture (pichat-job--composer-conversation scope))
         (owner (pichat-job--composer-owner scope)) (token (list 'schedule))
         (due (pichat-job--composer-due scope)) (draft (pichat-job--composer-draft scope))
         ;; Before acceptance a failure releases only this action; after it,
         ;; the authorized run is reported and the composer is not reopened.
         (failed (lambda (reason)
                   (cond
                    ((pichat-job--composer-submitted-run-id scope)
                     (message "Scheduled %s before error. Inspect Jobs: %s" (pichat-job--composer-submitted-run-id scope) reason))
                    ((eq token (pichat-job--composer-pending scope))
                     (setf (pichat-job--composer-pending scope) nil)
                     (pichat-job--settings-show scope)
                     (message "%s" reason))))))
    (pichat-job--composer-check scope)
    (unless (and capture (pichat-job-schedule-instant-p due) (> due (float-time)))
      (user-error "Choose a future When before Schedule"))
    (setf (pichat-job--composer-pending scope) token)
    (condition-case err
        (let ((pending (seq-find
                        (lambda (run)
                          (and (pichat-job-conversation-p run)
                               (equal (plist-get (plist-get run :destination) :runtime-id)
                                      (plist-get (plist-get capture :destination) :runtime-id))
                               (not (equal (plist-get run :state) "finished"))))
                        (pichat-job-records (pichat-job-executor-store owner) 'runs))))
          (when pending
            (unless (member (plist-get pending :state) '("scheduled" "queued"))
              (user-error "Active/uncertain work cannot be replaced. Inspect Jobs"))
            (unless (yes-or-no-p "Replace pending attempt? ")
              (user-error "Pending attempt retained")))
          (pichat-job-executor-conversation-schedule
           owner capture (plist-get draft :instructions) due pending
           (lambda (id)
             (setf (pichat-job--composer-submitted-run-id scope) id)
             (pichat-job--close-context scope)
             (pichat-jobs--show-detail owner 'runs id)
             (message "Scheduled once, nothing sent. Inspect or cancel in Jobs → Runs"))
           failed
           (lambda () (and (pichat-job--settings-current-p scope) (eq token (pichat-job--composer-pending scope))))))
      ((error quit)
       (funcall failed (error-message-string err))
       (signal (car err) (cdr err))))))

(defun pichat-job--instructions-finish (apply-text)
  "Close the editor and, if APPLY-TEXT is non-nil, update its owning draft."
  (unless pichat-job--instructions (user-error "No job instructions editor"))
  (let* ((context pichat-job--instructions) (editor (current-buffer))
         (origin (plist-get context :origin)) (scope (plist-get context :scope))
         (draft (plist-get context :draft))
         (valid (and (buffer-live-p origin)
                     (with-current-buffer origin
                       (and (eq pichat-jobs--owner (plist-get context :owner))
                            (pichat-job--settings-current-p scope)
                            (eq (pichat-job--composer-pending scope) editor)
                            (eq (pichat-job--composer-draft scope) draft)
                            (equal draft (plist-get context :snapshot)))))))
    (when (and apply-text (not valid))
      (user-error "Job draft changed or closed. Reopen its instructions"))
    (when valid
      (let ((text (buffer-substring-no-properties (point-min) (point-max))))
        (with-current-buffer origin
          (when apply-text
            (let ((updated (copy-tree draft t)))
              (setf (plist-get updated (plist-get context :key)) text
                    (plist-get updated :dirty) t)
              (setf (pichat-job--composer-draft scope) updated)))
          (setf (pichat-job--composer-pending scope) nil))))
    (pichat-view-return origin t)
    (when valid (pichat-job--settings-show scope))))

(defun pichat-job-instructions-apply ()
  "Apply this editor's text without saving a definition or submitting work."
  (interactive) (pichat-job--instructions-finish t))

(defun pichat-job-instructions-cancel ()
  "Discard this editor's text, retaining prior staged instructions."
  (interactive) (pichat-job--instructions-finish nil))

(defun pichat-job--instructions-killed ()
  "Release this editor's pending ownership without reopening any menu."
  (let ((scope (plist-get pichat-job--instructions :scope)))
    (when (eq (pichat-job--composer-pending scope) (current-buffer))
      (setf (pichat-job--composer-pending scope) nil))))

(defun pichat-job-edit-instructions (&optional scope)
  "Edit exact composer SCOPE's instructions; Apply never saves or runs."
  (interactive)
  (setq scope (or scope pichat-job--settings))
  (pichat-job--composer-check scope)
  (if (pichat-job--composer-editor scope)
      ;; A job composer buffer is the instructions editor.
      (progn (setf (pichat-job--composer-editor scope) 'text)
             (pichat-view-focus (pichat-job--composer-origin scope)))
    (pichat-job--edit-instructions-buffer scope)))

(defun pichat-job--edit-instructions-buffer (scope)
  "Open an editor for the instructions of SCOPE, a menu's composer."
  (let* ((origin (pichat-job--composer-origin scope))
         (owner (buffer-local-value 'pichat-jobs--owner origin))
         (draft (pichat-job--composer-draft scope))
         (key (if (plist-get draft :continue-of) :guidance :instructions))
         (context (list :origin origin :owner owner :scope scope :draft draft
                        :snapshot (copy-tree draft t) :key key))
         (buffer (generate-new-buffer (pichat-buffer-name "Job Instructions"))))
    (with-current-buffer buffer (text-mode))
    (pichat-view-display buffer 'pichat-compose)
    (insert (or (plist-get draft key) ""))
    (setq pichat-job--instructions context)
    (setf (pichat-job--composer-pending scope) (current-buffer))
    (add-hook 'kill-buffer-hook #'pichat-job--instructions-killed nil t)
    (let ((map (copy-keymap (current-local-map))))
      (define-key map (kbd "C-c C-c") #'pichat-job-instructions-apply)
      (define-key map (kbd "C-c C-k") #'pichat-job-instructions-cancel)
      (use-local-map map))
    (setq header-line-format
          (substitute-command-keys
           "\\[pichat-job-instructions-apply] Apply to composer   \
\\[pichat-job-instructions-cancel] Cancel"))))

(defun pichat-job--invalidate-capture ()
  "Drop captured settings so changing execution re-resolves preset/target."
  (when (plist-get pichat-job--draft :spec)
    (let* ((config (plist-get (plist-get pichat-job--draft :spec) :configuration))
           (target (plist-get (plist-get config :transport) :id))
           (thinking (plist-get config :thinking)))
      (setf (plist-get pichat-job--draft :profile)
            (append (list :preset (intern (plist-get (plist-get config :preset) :name))
                          :target (if (equal target "local") 'local (intern target))
                          :model (plist-get config :model)
                          :tools (pichat-job-launch--untools
                                  (pichat-job-launch--unpreset (plist-get config :preset))
                                  (plist-get config :tools)))
                    (when thinking (list :thinking thinking)))
            (plist-get pichat-job--draft :spec) nil))))

(defun pichat-job--pick-project ()
  "Pick a workspace for the dynamically bound private draft."
  (when (plist-get pichat-job--draft :continue-of)
    (user-error "Continuation keeps the original workspace"))
  (let ((directory (read-directory-name "Job workspace: " (plist-get pichat-job--draft :directory))))
    (pichat-job--invalidate-capture)
    (setf (plist-get pichat-job--draft :directory) (file-name-as-directory (expand-file-name directory))
          (plist-get pichat-job--draft :dirty) t)))

(defun pichat-job--edit-context ()
  "Return the exact report or list-row context owned by a saved-job editor."
  (list pichat-jobs--detail pichat-jobs--section pichat-jobs--kind pichat-jobs--filter
        (when (derived-mode-p 'pichat-jobs-mode) (tabulated-list-get-id))
        (when (and (derived-mode-p 'pichat-chat-mode)
                   (fboundp 'pichat-chat-source-token))
          (list pichat-chat-session (pichat-chat-source-token)))))

(defun pichat-job--settings-current-p (scope)
  "Whether SCOPE still owns its exact live origin and captured records."
  (let ((origin (and scope (pichat-job--composer-origin scope))))
    (and (buffer-live-p origin)
         (not (pichat-job--composer-closed scope))
         (with-current-buffer origin
           (and (eq scope pichat-job--settings)
                (eq pichat-jobs--owner (pichat-job--composer-origin-owner scope))
                (equal (pichat-job--composer-context scope) (pichat-job--edit-context))
                (or (not (pichat-job--composer-conversation scope))
                    (pichat-job-conversation-current-p (pichat-job--composer-conversation scope)))
                (or (not (pichat-job--composer-run scope))
                    (equal (pichat-job--composer-run scope)
                           (seq-find
                            (lambda (run) (equal (plist-get run :id)
                                                 (plist-get (pichat-job--composer-run scope) :id)))
                            (pichat-job-records
                             (pichat-job-executor-store (pichat-job--composer-owner scope)) 'runs))))
                (or (not (pichat-job--composer-job scope))
                    (and (equal (pichat-job--composer-context scope) (pichat-job--edit-context))
                         (equal (pichat-job--composer-job scope)
                                (seq-find (lambda (job)
                                            (equal (plist-get job :id)
                                                   (plist-get (pichat-job--composer-job scope) :id)))
                                          (pichat-job-records (pichat-jobs--store) 'jobs))))))))))

(defun pichat-job--settings-show (scope)
  "Redisplay the configuration menu for current SCOPE.
For a job composer buffer, update its settings and show the surface in
use: the buffer or its options menu."
  (when (pichat-job--settings-current-p scope)
    (when (pichat-job--composer-editor scope)
      (pichat-job--compose-summary scope))
    (if (eq (pichat-job--composer-editor scope) 'text)
        (pichat-view-focus (pichat-job--composer-origin scope))
      (with-current-buffer (pichat-job--composer-origin scope)
        (transient-setup 'pichat-job-edit-menu nil nil
                         :scope (current-buffer) :draft scope)))))

(defun pichat-job--menus-open-p ()
  "Return non-nil while a composer or Actions target is still open."
  (seq-some (lambda (buffer)
              (with-current-buffer buffer
                (or (and pichat-job--settings
                         (not (pichat-job--composer-editor pichat-job--settings))
                         (not (pichat-job--composer-closed pichat-job--settings)))
                    (and pichat-jobs--actions
                         (not (plist-get pichat-jobs--actions :closed))))))
            (buffer-list)))

(defun pichat-job--watch-quit ()
  "Discard staged menus when the user quits, while one is open.
The composer and Actions call this when they open a menu;
`pichat-job--settings-abandoned' retires the watch once none is open."
  (add-hook 'transient-post-exit-hook #'pichat-job--settings-abandoned))

(defun pichat-job--settings-abandoned ()
  "Discard staged menus after explicitly quitting the Transient stack.
Do not discard model selections merely because their asynchronous picker exited
its prefix while waiting for the model-list process.  Stop watching once no
composer or Actions target is open."
  (when (memq this-command '(transient-quit-one transient-quit-all transient-quit-seq))
    (pichat-job--settings-stop)
    (dolist (buffer (buffer-list))
      (with-current-buffer buffer
        (when pichat-jobs--actions
          (setf (plist-get pichat-jobs--actions :closed) t)))))
  (unless (pichat-job--menus-open-p)
    (remove-hook 'transient-post-exit-hook #'pichat-job--settings-abandoned)))

(defun pichat-job--settings-stop ()
  "Close old editing scopes without changing their owning drafts.
A job composer buffer keeps its draft until it is run, saved, discarded
or killed; quitting its options menu returns to it."
  (dolist (buffer (buffer-list))
    (with-current-buffer buffer
      (when (and pichat-job--settings
                 (not (pichat-job--composer-editor pichat-job--settings)))
        (pichat-job--close-context pichat-job--settings)))))

(defun pichat-job--settings-origin-killed ()
  "Retire this origin's scope and any owned discovery."
  (when pichat-job--settings (pichat-job--close-context pichat-job--settings)))

(defun pichat-job--settings-start (scope)
  "Install SCOPE as the sole current editing menu, invalidating late returns."
  (pichat-job--settings-stop)
  (setq pichat-job--settings scope)
  (add-hook 'kill-buffer-hook #'pichat-job--settings-origin-killed nil t)
  (pichat-job--watch-quit)
  (pichat-job--settings-show scope))

(defun pichat-job--settings-picker-owner-p (scope token)
  "Whether TOKEN is current SCOPE's exact pending picker.
A picker callback must check this before mutating anything it captured:
after its first return the token is retired, and an applied private draft
has become SCOPE's installed draft."
  (and (eq (pichat-job--composer-pending scope) token)
       (pichat-job--settings-current-p scope)))

(defun pichat-job--settings-finish-picker (scope token draft &optional then)
  "Apply DRAFT only for SCOPE's exact pending TOKEN; nil retains prior choices.
Then call THEN if DRAFT was applied, else show SCOPE's composer again."
  (when (pichat-job--settings-picker-owner-p scope token)
    (setf (pichat-job--composer-pending scope) nil)
    (when draft (setf (pichat-job--composer-draft scope) draft))
    (if (and draft then)
        (funcall then)
      (pichat-job--settings-show scope))))

(defun pichat-job--settings-drop-picker (scope token)
  "Retire SCOPE's exact pending TOKEN without showing or changing anything."
  (when (pichat-job--settings-picker-owner-p scope token)
    (setf (pichat-job--composer-pending scope) nil)))

(defun pichat-job--settings-selected-p (scope)
  "Whether SCOPE's origin is the buffer of the selected window.
A late picker result may prompt or continue only then; not while the
user works elsewhere or answers another prompt."
  (eq (window-buffer (selected-window)) (pichat-job--composer-origin scope)))

(defun pichat-job--settings-model (scope draft &optional then)
  "Choose a concrete model asynchronously for staged DRAFT in SCOPE.
Once a model is chosen, call THEN instead of showing the composer again.
If the listing cannot start, retire SCOPE's pending picker and signal.
If the models arrive after the user left SCOPE's origin, prompt for
nothing: cancel the choice and keep the draft unchanged."
  (let* ((token (pichat-job--composer-pending scope))
         (target (plist-get (plist-get draft :profile) :target))
         (process
          (condition-case err
              (pichat-list-models-async
               nil (lambda (models)
                     (when (pichat-job--settings-picker-owner-p scope token)
                       (if (not (pichat-job--settings-selected-p scope))
                           (progn
                             (pichat-job--settings-drop-picker scope token)
                             (message "Job draft not selected. Model choice cancelled, nothing started"))
                         (condition-case err
                             (let ((model (pichat-read-model-table-choice "Job model: " models t)))
                               (setf (plist-get (plist-get draft :profile) :model) model)
                               (pichat-job--settings-finish-picker scope token draft then))
                           ((error quit)
                            (pichat-job--settings-finish-picker scope token nil)
                            (message "%s" (error-message-string err)))))))
               (plist-get draft :directory) (unless (eq target 'inferred) target))
            ((error quit)
             (when (eq token (pichat-job--composer-pending scope))
               (setf (pichat-job--composer-pending scope) nil))
             (signal (car err) (cdr err))))))
    ;; Empty/error listings do not call the model helper's success callback.
    (when (processp process)
      (let ((sentinel (process-sentinel process)))
        (set-process-sentinel
         process
         (lambda (process event)
           (unwind-protect (when sentinel (funcall sentinel process event))
             (when (memq (process-status process) '(exit signal))
               ;; Show the composer again only where the user still is.
               (if (pichat-job--settings-selected-p scope)
                   (pichat-job--settings-finish-picker scope token nil)
                 (pichat-job--settings-drop-picker scope token))))))))))

(defun pichat-job--settings-edit (choice)
  "Edit CHOICE transactionally within the current settings menu."
  (let ((scope (pichat-job--menu-composer)))
    (pichat-transient-check-target
     (pichat-job--settings-current-p scope)
     "Job draft changed. Reopen Execution settings")
    (when (pichat-job--composer-pending scope) (user-error "Finish the pending picker first"))
    (when (pichat-job--composer-conversation scope) (user-error "This conversation's settings are inherited read-only"))
    (when (and (plist-get (pichat-job--composer-draft scope) :global-root)
               (member choice '("Workspace" "Target")))
      (user-error "Global jobs run in the selected local project"))
    (when (and (plist-get (pichat-job--composer-draft scope) :continue-of)
               (equal choice "Target"))
      (user-error "Continuation keeps the original target"))
    ;; Capture invalidation works on a private copy, never the origin.
    (let ((draft (copy-tree (pichat-job--composer-draft scope) t)))
      (setf (pichat-job--composer-pending scope) 'editing)
      (condition-case err
          (progn
            (unless (member choice '("Name" "Workspace" "After this run" "Run input"
                                     "Runs at once"))
              (let ((pichat-job--draft draft))
                (pichat-job--invalidate-capture)
                (setq draft pichat-job--draft)))
            (unless (pichat-job--settings-current-p scope)
              (user-error "Job draft changed. Reopen its editor"))
            (let ((profile (plist-get draft :profile)))
              (pcase choice
                ("Name" (setf (plist-get draft :title)
                              (read-string "Job name: " (plist-get draft :title)
                                           'pichat-job-name-history)))
                ("Run input"
                 (let ((prompt (string-trim
                                (read-string "Run input prompt (empty for none): "
                                             (plist-get draft :input)
                                             'pichat-job-input-prompt-history))))
                   (unless (or (string-empty-p prompt) (pichat-job-input-prompt-p prompt))
                     (user-error "Run input prompt must be one line of at most %d characters"
                                 pichat-job-input-prompt-max-length))
                   (setf (plist-get draft :input) (unless (string-empty-p prompt) prompt)
                         (plist-get draft :dirty) t)))
                ("Runs at once"
                 (let ((value (pichat-job--read-concurrency
                               (or (plist-get draft :concurrency) "job"))))
                   (setf (plist-get draft :concurrency) (unless (equal value "job") value)
                         (plist-get draft :dirty) t)))
                ((or "Workspace" "After this run")
                 (let ((pichat-job--draft draft)
                       (pichat-jobs--owner (pichat-job--composer-owner scope)))
                   (if (equal choice "Workspace") (pichat-job--pick-project)
                     (pichat-job--pick-after-job))
                   (setq draft pichat-job--draft)))
                ("Preset"
                 (let* ((initial (symbol-name (plist-get profile :preset)))
                        (name (pichat-read-configuration-preset
                               "Preset: " initial (plist-get profile :tools))))
                   (unless (equal name initial)
                     (setf (plist-get profile :tools) nil))
                   (setf (plist-get profile :preset) (intern name))))
                ("Target"
                 (setf (plist-get profile :target)
                       (intern (pichat-read-target "Target: "))))
                ((or "Model" "Tools")
                 (setf (pichat-job--composer-pending scope) (list 'picker))
                 (if (equal choice "Model")
                     (pichat-job--settings-model scope draft)
                   (let* ((token (pichat-job--composer-pending scope))
                          (directory (plist-get draft :directory))
                          (target (plist-get profile :target))
                          (transport (pichat-transport-resolve
                                      directory (unless (eq target 'inferred) target))))
                     (setf (pichat-job--composer-tool-discovery scope)
                           (or (pichat-job--composer-tool-discovery scope)
                               (pichat-tool-discovery-draft-create)))
                     (pichat-tool-picker-open
                      (pichat-presets-resolve (plist-get profile :preset))
                      (plist-get profile :tools) directory transport pichat-pi-executable
                      (lambda (selection)
                        ;; Fence first: once applied, PROFILE is part of the
                        ;; installed draft, so a duplicate or stale return
                        ;; must not write to it.
                        (when (pichat-job--settings-picker-owner-p scope token)
                          (unless (eq selection :cancel)
                            (setf (plist-get profile :tools) selection))
                          (pichat-job--settings-finish-picker
                           scope token (unless (eq selection :cancel) draft))))
                      (let ((model (plist-get profile :model))) (and (stringp model) model))
                      (pichat-job--composer-tool-discovery scope)))))
                (_ (user-error "Unknown execution setting")))
              (unless (member choice '("Tools" "Model"))
                (unless (pichat-job--settings-current-p scope)
                  (user-error "Job draft changed. Reopen its editor"))
                (setf (pichat-job--composer-draft scope) draft
                      (pichat-job--composer-pending scope) nil)
                (pichat-job--settings-show scope))))
        ((error quit)
         (setf (pichat-job--composer-pending scope) nil)
         (pichat-job--settings-show scope)
         (signal (car err) (cdr err)))))))

(defun pichat-job--settings-description (setting)
  "Describe SETTING inline, using captured values until explicitly edited."
  (let* ((draft (pichat-job--composer-draft (pichat-job--menu-composer)))
         (config (plist-get (plist-get draft :spec) :configuration))
         (profile (plist-get draft :profile))
         (value
          (pcase setting
            ('preset (if config (plist-get (plist-get config :preset) :name)
                       (plist-get profile :preset)))
            ('model (if config (plist-get config :model) (plist-get profile :model)))
            ('target (if config (plist-get (plist-get config :transport) :label)
                       (plist-get profile :target)))
            ('tools
             (if config
                 (let* ((preset (pichat-job-launch--unpreset (plist-get config :preset)))
                        (tools (pichat-job-launch--untools preset (plist-get config :tools))))
                   (not (equal tools (pichat-tool-selection-resolve preset))))
               (plist-get profile :tools))))))
    (if (eq setting 'tools)
        (if value (propertize "Tools" 'face 'transient-value) "Tools")
      (concat (capitalize (symbol-name setting)) ": "
              (propertize (if (and (eq setting 'model) (not (stringp value)))
                              "Choose…"
                            (format "%s" value))
                          'face 'transient-value)))))

(defun pichat-job--settings-continuation-p ()
  "Whether the settings menu belongs to a continuation."
  (plist-get (pichat-job--composer-draft (pichat-job--menu-composer)) :continue-of))

(transient-define-suffix pichat-job-settings-preset ()
  "Choose a preset." (interactive) (pichat-job--settings-edit "Preset"))
(transient-define-suffix pichat-job-settings-tools ()
  "Choose Tools." (interactive) (pichat-job--settings-edit "Tools"))
(transient-define-suffix pichat-job-settings-model ()
  "Choose a concrete model." (interactive) (pichat-job--settings-edit "Model"))
(transient-define-suffix pichat-job-settings-target ()
  "Choose a target." (interactive) (pichat-job--settings-edit "Target"))

(transient-define-suffix pichat-job-settings-cancel ()
  "Discard the detached composer draft without changing its origin."
  (interactive)
  (when-let* ((scope (pichat-job--menu-composer)))
    (pichat-job--close-context scope)))

(defun pichat-job-execution-settings ()
  "Return to this origin's shared composer, which includes execution settings."
  (interactive)
  (pichat-job--composer-check pichat-job--settings)
  (pichat-job--settings-show pichat-job--settings))

(defun pichat-job--edit-saved (owner id)
  "Stage exact saved ID in OWNER over its existing report or selected row."
  (unless (and (eq owner pichat-jobs--owner)
               (or (and (derived-mode-p 'pichat-jobs-mode)
                        (eq pichat-jobs--kind 'jobs) (equal (tabulated-list-get-id) id))
                   (and (derived-mode-p 'pichat-jobs-detail-mode)
                        (equal pichat-jobs--detail (cons 'jobs id))
                        (null pichat-jobs--section))))
    (user-error "Job view changed. Reopen Edit"))
  (let* ((job (pichat-job-record (pichat-jobs--store) 'jobs id))
         (spec (plist-get job :spec))
         (draft (pichat-job--make-draft spec id default-directory (pichat-job-global-root job))))
    (pichat-job--settings-start
     (pichat-job--composer-create
      :origin (current-buffer) :owner owner :job job
      :kind 'edit :origin-owner pichat-jobs--owner
      :context (pichat-job--edit-context)
      :draft draft))))

(defun pichat-job--location-fixed-p ()
  "Return non-nil when neither workspace nor target can be edited."
  (or (pichat-job--composer-fixed-source-p)
      (plist-get (pichat-job--composer-draft (pichat-job--menu-composer)) :global-root)))

(defun pichat-job--edit-description (field)
  "Describe saved-job FIELD with one bounded inline value."
  (let* ((scope (pichat-job--menu-composer)) (draft (pichat-job--composer-draft scope))
         (value (pcase field
                  ('name (plist-get draft :title))
                  ('instructions (if (plist-get draft :continue-of)
                                     (plist-get draft :guidance)
                                   (plist-get draft :instructions)))
                  ('workspace (abbreviate-file-name (plist-get draft :directory)))
                  ('after (let ((pichat-jobs--owner (pichat-job--composer-owner scope)))
                            (pichat-job--after-job-title (plist-get draft :after-job-id))))
                  ('input (or (plist-get draft :input) "None"))
                  ('concurrency (pichat-jobs-concurrency-text
                                 (or (plist-get draft :concurrency) "job")))))
         (label (pcase field ('after "After this run") ('input "Run input")
                       ('concurrency "At once")
                       ('instructions (if (plist-get draft :continue-of) "Guidance" "Instructions"))
                       (_ (capitalize (symbol-name field))))))
    (concat label ": "
            (propertize (truncate-string-to-width (pichat-jobs--display value) 20 nil nil "…")
                        'face 'transient-value))))

(defun pichat-job--edit-execution-description (field)
  "Bound existing execution FIELD presentation for the compact editor."
  (truncate-string-to-width (pichat-job--settings-description field) 30 nil nil "…"))

(transient-define-suffix pichat-job-edit-name ()
  "Stage the job's name." (interactive) (pichat-job--settings-edit "Name"))
(transient-define-suffix pichat-job-edit-workspace ()
  "Stage a workspace change." (interactive) (pichat-job--settings-edit "Workspace"))
(transient-define-suffix pichat-job-edit-after ()
  "Stage the after-run default." (interactive) (pichat-job--settings-edit "After this run"))
(transient-define-suffix pichat-job-edit-input ()
  "Stage the run input prompt asked for each time the job runs.
Empty input removes it.  Jobs that take run input cannot be scheduled."
  (interactive) (pichat-job--settings-edit "Run input"))
(transient-define-suffix pichat-job-edit-concurrency ()
  "Stage which runs of the job may overlap.
The default runs one at a time per job.  One per workspace lets runs in
different jj workspaces overlap and makes jobs with this setting take
turns in each workspace.  Independent runs overlap freely; that is not a
sandbox.  Every run counts against the run limit.  Jobs coordinates only
its own runs, not other processes or editors using the workspace."
  (interactive) (pichat-job--settings-edit "Runs at once"))

(defun pichat-job--read-concurrency (current)
  "Read a concurrency setting, offering CURRENT first; return its value."
  (let* ((choices (mapcar (lambda (choice) (cons (nth 1 choice) choice))
                          pichat-jobs--concurrency-choices))
         (completion-extra-properties
          (list :annotation-function
                (lambda (name) (concat "  " (nth 3 (assoc name choices))))))
         (name (completing-read "Runs at once: " choices nil t nil nil
                                (pichat-jobs-concurrency-text current))))
    (nth 1 (assoc name choices))))

(defun pichat-job--concurrency-fixed-p ()
  "Return non-nil if this composer keeps the Runs at once of its earlier run."
  (or (pichat-job--composer-fixed-source-p)
      (plist-get (pichat-job--composer-draft (pichat-job--menu-composer)) :repeat-of)))

(transient-define-suffix pichat-job-edit-text ()
  "Edit multiline instructions; Apply returns here without saving."
  (interactive)
  (let ((scope (pichat-job--menu-composer)))
    (pichat-job--composer-check scope)
    (pichat-job-edit-instructions scope)))

(transient-define-suffix pichat-job-edit-save ()
  "Save this exact definition once without running or changing timing."
  (interactive)
  (let ((scope (pichat-job--menu-composer)) (token (list 'save)))
    (condition-case err
        (progn
          (pichat-transient-check-target
           (and (pichat-job--settings-current-p scope) (pichat-job--composer-job scope))
           "Job changed or editor closed. Reopen Edit")
          (when (pichat-job--composer-pending scope) (user-error "Finish the pending picker first"))
          (let ((origin (pichat-job--composer-origin scope)) (owner (pichat-job--composer-owner scope))
                (id (plist-get (pichat-job--composer-job scope) :id)) spec)
            (setf (pichat-job--composer-pending scope) token)
            (with-current-buffer origin
              (let ((pichat-job--draft (pichat-job--composer-draft scope)))
                (unless (pichat-job--text-p (plist-get pichat-job--draft :title))
                  (user-error "Job name is required"))
                (setq spec (pichat-job--submission-spec)))
              ;; Capture or validation can process minibuffers/remote file events.
              (unless (pichat-job--settings-current-p scope)
                (user-error "Job changed. Reopen Edit"))
              (unless (equal spec (plist-get (pichat-job--composer-job scope) :spec))
                (unless (pichat-job--settings-current-p scope)
                  (user-error "Job changed. Reopen Edit"))
                (pichat-job-save (pichat-jobs--store) spec id))
              (pichat-job--close-context scope)
              (pichat-jobs--changed owner)
              (when (derived-mode-p 'pichat-jobs-mode) (pichat-jobs--select id)))
            (message "Saved job. Nothing started")))
      ((error quit)
       (when (and scope (eq (pichat-job--composer-pending scope) token))
         (setf (pichat-job--composer-pending scope) nil))
       (pichat-job--settings-show scope)
       (signal (car err) (cdr err))))))

(transient-define-prefix pichat-job-edit-menu ()
  "Compose a job, repeat, continuation, or scheduled prompt.
Only explicit final actions save, run or schedule work.  Inspection shows
full instructions and captured execution settings.  Global jobs keep the
selected project and local target; edits never change the authored file.

Repeat uses captured settings and may repeat changes or external actions;
previous effects are not undone.  Continue work starts a fresh Pi session
with captured previous-run context, not the original conversation.
Context-specific capture or incomplete-context warnings appear in the menu.

Schedule targets only the captured live conversation, with inherited,
read-only execution settings.  Emacs and that chat/runtime must stay alive;
intervening work invalidates the scheduled continuation.  Sleep may delay
delivery, and quota availability is not checked.
See `pichat-job-schedule-continuation'."
  :class pichat-job--composer-prefix
  [:description (lambda () (pichat-job--composer-heading))
   ["Job"
    ("n" pichat-job-edit-name :description (lambda () (pichat-job--edit-description 'name))
     :if-not pichat-job--composer-fixed-source-p)
    ("i" pichat-job-edit-text :description (lambda () (pichat-job--edit-description 'instructions)))
    ("d" pichat-job-edit-workspace :description (lambda () (pichat-job--edit-description 'workspace))
     :if-not pichat-job--location-fixed-p)
    ("a" pichat-job-edit-after :description (lambda () (pichat-job--edit-description 'after))
     :if-not pichat-job--composer-conversation-p)
    ("u" pichat-job-edit-input :description (lambda () (pichat-job--edit-description 'input))
     :if-not pichat-job--composer-fixed-source-p)
    ("c" pichat-job-edit-concurrency
     :description (lambda () (pichat-job--edit-description 'concurrency))
     :if-not pichat-job--concurrency-fixed-p)]
   ["Timing" :if pichat-job--composer-conversation-p
    ("w" pichat-job-composer-when
     :description (lambda () (concat "When: " (if-let* ((due (pichat-job--composer-due (pichat-job--menu-composer))))
                                                   (pichat-job-schedule-ui-time due) "Choose a time"))))]
   ["Execution" :if-not pichat-job--composer-conversation-p
    ("p" pichat-job-settings-preset
     :description (lambda () (pichat-job--edit-execution-description 'preset)))
    ("m" pichat-job-settings-model
     :description (lambda () (pichat-job--edit-execution-description 'model)))
    ("x" pichat-job-settings-tools
     :description (lambda () (pichat-job--edit-execution-description 'tools)))
    ("t" pichat-job-settings-target
     :description (lambda () (pichat-job--edit-execution-description 'target))
     :if-not pichat-job--location-fixed-p)]]
  [["Inspect" ("v" "Details" pichat-job-composer-inspect)]
   ["Action"
    ("RET" "Save" pichat-job-edit-save :if pichat-job--composer-edit-p)
    ("r" "Run once" pichat-job-composer-run :if pichat-job--composer-runnable-p)
    ("s" "Save job" pichat-job-composer-save :if pichat-job--composer-savable-p)
    ("S" "Schedule" pichat-job-composer-schedule :if pichat-job--composer-conversation-p)]]
  (interactive)
  (pichat-job-execution-settings))

(defun pichat-job--after-job-title (id)
  "Return saved job ID's display title, including absent/None choices."
  (if (not id) "None"
    (if-let* ((job (seq-find (lambda (job) (equal (plist-get job :id) id))
                             (pichat-job-records (pichat-jobs--store) 'jobs))))
        (pichat-jobs--display (plist-get (plist-get job :spec) :title))
      "Unavailable job — choose another or None")))

(defun pichat-jobs--job-choices (jobs)
  "Return (LABEL . ID) completion choices for saved JOBS.
A label is the job's name; names that several jobs share get the job ID."
  (let ((names (mapcar (lambda (job)
                         (pichat-jobs--display (plist-get (plist-get job :spec) :title)))
                       jobs)))
    (cl-mapcar (lambda (job name)
                 (cons (if (> (cl-count name names :test #'equal) 1)
                           (format "%s (%s)" name (plist-get job :id))
                         name)
                       (plist-get job :id)))
               jobs names)))

(defun pichat-jobs--job-annotation (id jobs)
  "Return the completion annotation for saved job ID among JOBS, or nil.
Show the job's workspace and model."
  (when-let* ((job (seq-find (lambda (job) (equal (plist-get job :id) id)) jobs))
              (spec (plist-get job :spec)))
    (pichat-completion-annotation
     (and (stringp (plist-get spec :directory))
          (abbreviate-file-name (plist-get spec :directory)))
     (plist-get (plist-get spec :configuration) :model))))

(defun pichat-job--pick-after-job ()
  "Pick an after-run job for the bound draft without presenting setup."
  (let* ((origin (current-buffer)) (draft pichat-job--draft)
         (snapshot (copy-tree draft t))
         (all (append (pichat-job-records (pichat-jobs--store) 'jobs) nil))
         (jobs (if-let* ((root (plist-get draft :global-root)))
                   (seq-filter (lambda (job)
                                 (pichat-job-global-successor-p job root (plist-get draft :id))) all)
                 all))
         (choices (cons '("None") (pichat-jobs--job-choices jobs)))
         (default (car (rassoc (plist-get draft :after-job-id) choices)))
         (choice (pichat-completing-read
                  "After this run (receives bounded previous-run context): "
                  choices 'pichat-job
                  :annotation (lambda (candidate)
                                (pichat-jobs--job-annotation
                                 (cdr (assoc candidate choices)) jobs))
                  :require-match t :history 'pichat-job-history
                  :default default)))
    (unless (and (buffer-live-p origin)
                 (eq (current-buffer) origin) (eq pichat-job--draft draft)
                 (equal draft snapshot))
      (user-error "Job draft changed. Reopen After this run"))
    (unless (equal (plist-get draft :after-job-id) (cdr (assoc choice choices)))
      (setf (plist-get pichat-job--draft :after-job-id) (cdr (assoc choice choices))
            (plist-get pichat-job--draft :dirty) t))))

(defun pichat-job--submission-spec ()
  "Capture the dynamically bound private draft; never launch or pick a model."
  (let* ((draft pichat-job--draft)
         (text (plist-get draft :instructions))
         (_ (unless (pichat-job--text-p text) (user-error "Enter job instructions first")))
         (title (or (and (pichat-job--text-p (plist-get draft :title)) (plist-get draft :title))
                    (pichat-job--default-title text))))
    (unless (pichat-job--text-p text) (user-error "Enter job instructions first"))
    (let ((spec
           (if-let* ((captured (plist-get draft :spec)))
               (let ((spec (pichat-job--copy captured)))
                 (setf (plist-get spec :instructions) text (plist-get spec :title) title)
                 spec)
             (unless (stringp (plist-get (plist-get draft :profile) :model))
               (user-error "Choose Model in Execution settings before submission"))
             (if-let* ((root (plist-get draft :global-root)))
                 (pichat-job-launch-capture-global title text root (plist-get draft :profile))
               (pichat-job-launch-capture title text (plist-get draft :directory)
                                          (plist-get draft :profile))))))
      (when (or (plist-member spec :after-job-id) (plist-get draft :after-job-id))
        (setf (plist-get spec :after-job-id) (plist-get draft :after-job-id)))
      ;; Remove a cleared declaration rather than storing nil.
      (dolist (key '(:input :concurrency))
        (setq spec (if (plist-get draft key)
                       (plist-put spec key (plist-get draft key))
                     (cl-loop for (name value) on spec by #'cddr
                              unless (eq name key) append (list name value)))))
      ;; Global jobs choose and verify their workspace at submission.
      (when (and (not (plist-get draft :global-root))
                 (equal (pichat-job-concurrency spec) "workspace"))
        (condition-case err (pichat-job-workspace-identity (plist-get spec :directory))
          (pichat-job-workspace-error (user-error "%s" (cadr err)))))
      (pichat-job--validate-spec spec))))

(defun pichat-job-run-once ()
  "Submit this origin's composer draft once, without saving a definition."
  (interactive)
  (pichat-job--composer-submit pichat-job--settings nil))

(defun pichat-job-save-draft ()
  "Save this origin's reviewed new job without submitting work."
  (interactive)
  (pichat-job--composer-submit pichat-job--settings t))

(provide 'pichat-jobs)
;;; pichat-jobs.el ends here
