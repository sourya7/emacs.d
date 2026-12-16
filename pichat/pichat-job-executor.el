;;; pichat-job-executor.el --- Owned and borrowed job execution -*- lexical-binding: t; -*-

;;; Commentary:
;; Coordinate runtime execution and timer wakeups for Jobs.  Timers submit
;; through the same durable admission as manual runs.  The executor verifies
;; settlement before releasing a job slot; uncertain job runs keep their slot.

;;; Code:
(require 'pichat-job-launch)
(require 'pichat-mcp-launch)
(require 'pichat-chat)
(require 'pichat-process-lifetime)
(require 'pichat-job-conversation)
(require 'pichat-hooks)

(declare-function pichat-session-by-runtime-id "pichat" (runtime-id))
(declare-function pichat-forget-session "pichat" (session))

(defgroup pichat-jobs nil "Reviewed background and existing-conversation jobs." :group 'pichat)
(defcustom pichat-jobs-max-concurrency 3
  "Maximum number of job runs that can hold a slot at once.
Uncertain job runs keep their slots until released.  Zero is invalid."
  :type '(integer :tag "Positive slot count" :value 1 :match-alternatives
                  ((lambda (v) (and (integerp v) (> v 0)))))
  :group 'pichat-jobs)
(defcustom pichat-jobs-queue-limit 20
  "Maximum number of job runs waiting to start.
Manual, scheduled and after-run submissions share this queue.  Zero is invalid."
  :type '(integer :tag "Positive queue size" :value 1 :match-alternatives
                  ((lambda (v) (and (integerp v) (> v 0)))))
  :group 'pichat-jobs)
(defcustom pichat-jobs-max-chain-runs 8
  "Maximum runs in a run chain before job tools may not start another.
Zero prevents job tools from extending a run chain.
This limit does not apply to Run job, Repeat or Continue work in Jobs."
  :type 'natnum :group 'pichat-jobs)
(defcustom pichat-jobs-max-notified-runs 8
  "Maximum job runs a chat may start between two of the user's messages.
A chat that starts a saved job with the `pichat_job_run_now' tool is sent a
message when the run chain finishes, and may answer it by starting another
run.  The tool counts every run the chat started since the user's last
message (prompt, command, steering or follow-up) and refuses past this
limit; the user's next message resets the count.  PiChat's own messages do
not reset it.  Zero prevents a chat from starting jobs with job tools.
Runs started from Jobs, by schedules or by job runs are not
counted; `pichat-jobs-max-chain-runs' bounds the latter."
  :type 'natnum :group 'pichat-jobs)
(defcustom pichat-jobs-forget-completed-runtimes t
  "Whether a job run that completes successfully forgets its runtime.
When non-nil, once a job run in its own runtime finishes with result
Completed and the runtime has stopped, the runtime is forgotten: it leaves
the runtime manager and `pichat_chats_list', and its read-only chat buffer
is killed.  A chat shown in a window is kept until you kill it; its runtime
is forgotten then.  The run's report, Preview conversation, Continue in chat
and Diagnostics (the recorded execution note) do not need the runtime.
Runs that fail, are cancelled or become uncertain keep their runtime for
inspection, and runs in an existing conversation never forget it."
  :type 'boolean :group 'pichat-jobs)
(defcustom pichat-jobs-control-timeout 30
  "Seconds to wait for readiness, settlement sync or cancellation.
Running work and user interaction have no implicit timeout."
  :type '(number :tag "Positive seconds" :value 1 :match-alternatives
                 ((lambda (v) (and (numberp v) (> v 0)))))
  :group 'pichat-jobs)

(cl-defstruct (pichat-job-executor (:constructor pichat-job-executor--create))
  store contexts pumping schedules schedule-error schedules-closed
  (launch-waits (make-hash-table :test #'equal))
  (conversations (make-hash-table :test #'equal))
  ;; Run chains started from a chat, keyed by root run ID; memory only.
  (chains (make-hash-table :test #'equal))
  ;; Per chat runtime: (USER-INPUT-GENERATION . RUNS STARTED SINCE); memory only.
  (chat-run-counts (make-hash-table :test #'eq :weakness 'key))
  ;; IDs of finished runs already reported; memory only.
  (finished-runs (make-hash-table :test #'equal)))
(cl-defstruct (pichat-job-execution (:constructor pichat-job-execution--create))
  executor id token session process generation source handlers timer watch
  submitted accepted started settled settlement cancelling cleanup retired failure
  borrowed previous-guard guard previous-buffer-execution)
(defvar-local pichat-job-executor--buffer-execution nil)
(defvar pichat-job-executor--input-owner nil
  "Dynamic execution ownership; never supplied by stored instructions.")
(defvar pichat-job-executor-changed-functions nil
  "Abnormal hook run after a change to jobs, job runs or their execution.
Each function receives the executor.  Read the store and the executor's
caches; do not change them.  Return values are ignored, and a failing
function is reported and skipped.")
(defvar pichat-job-run-finished-functions nil
  "Abnormal hook run once when a job run finishes.
Each function receives a copy of the job run record, a plist whose
:state is \"finished\" and whose :id, :job-id, :result, :reason and
:summary describe the run.  Finished includes cancelled and failed runs.
An uncertain job run finishes only when the user releases it.  The hook
runs after the change is saved, before the executor's changed hook.
Return values are ignored, and a failing function is reported and
skipped.")
(defvar pichat-job-executor-chain-finished-functions nil
  "Abnormal hook run once per finish of a run chain started from a chat.
Each function is called with the executor, the chain's entry (see
`pichat-job-executor-chain-remember') and the chain (see `pichat-job-chain').
The entry's :lost is non-nil when the starting chat can no longer receive a
notice; its :chat is then nil.  A chain finishes again after a Repeat or
Continue from Jobs adds a run to it.  Return values are ignored, and a
failing function is reported and skipped.")
(defvar pichat-job-executor-chain-forgotten-functions nil
  "Abnormal hook run when a remembered chain's entry is forgotten.
Each function is called with the executor and the entry, after the entry is
removed because its root run was deleted; it releases what the entry's
delivery still holds.  Return values are ignored, and a failing function
is reported and skipped.")

(defun pichat-job-executor-open (store)
  "Own STORE for execution and explicitly reconcile interrupted work.
Do not call while another executor owns STORE.  No queued work is replayed."
  (pichat-job-reconcile store)
  (let ((executor (pichat-job-executor--create
                   :store store :contexts (make-hash-table :test #'equal)
                   :schedules (make-hash-table :test #'equal))))
    ;; Runs that finished before this executor are not reported.
    (pichat-job-executor--finished-check executor t)
    (pichat-job-executor-schedule-refresh executor)
    executor))

(defun pichat-job-executor-chain-remember (executor root session)
  "Remember chat SESSION as the starting chat of EXECUTOR's chain ROOT.
Call it for a new run that a chat (not a job run) started, so ROOT is a chain
root.  Nothing is stored in the run record; the entry lasts until ROOT is
deleted or Emacs exits.  Return the entry, or nil when SESSION has no owned
chat buffer or live runtime.  The entry is a plist: :root, :chat (the
address from `pichat-job-conversation-address', dropped once the chat is
gone), :lost (why it is gone), :from (the chat's runtime ID and Pi session
ID, kept; see `pichat-job-executor-chat-chains'), :finished (the member run
IDs of the last finish reported) and :delivery (the delivery of the last
finish; see `pichat-job-executor-chain-delivery-text')."
  (when-let* ((address (pichat-job-conversation-address session)))
    (puthash root (list :root root :chat address :lost nil
                        :from (list :runtime-id (pichat-session-runtime-id session)
                                    :session-id (pichat-session-id session))
                        :finished nil :delivery nil)
             (pichat-job-executor-chains executor))))

(defun pichat-job-executor-chat-chains (executor session)
  "Return the root run IDs of the chains chat SESSION started in EXECUTOR.
A chain belongs to SESSION's runtime and its current Pi session, also after
the chat stopped receiving notices.  Roots are in store order, oldest
first; chains are remembered only while Emacs runs."
  (let ((from (list :runtime-id (pichat-session-runtime-id session)
                    :session-id (pichat-session-id session)))
        roots)
    (maphash (lambda (root entry)
               (when (equal from (plist-get entry :from)) (push root roots)))
             (pichat-job-executor-chains executor))
    (seq-filter (lambda (id) (member id roots))
                (mapcar (lambda (run) (plist-get run :id))
                        (plist-get (pichat-job-store-data (pichat-job-executor-store executor))
                                   :runs)))))

(defun pichat-job-executor-chat-runs (executor session)
  "Return the number of runs chat SESSION started since the user's last message.
Only runs EXECUTOR counted with `pichat-job-executor-chat-run-started' are
included."
  (let ((entry (gethash session (pichat-job-executor-chat-run-counts executor))))
    (if (and entry (eql (car entry) (pichat-session-user-input-generation session)))
        (cdr entry)
      0)))

(defun pichat-job-executor-chat-run-started (executor session)
  "Count one more run that chat SESSION started in EXECUTOR; return the count."
  (let ((count (1+ (pichat-job-executor-chat-runs executor session))))
    (puthash session (cons (pichat-session-user-input-generation session) count)
             (pichat-job-executor-chat-run-counts executor))
    count))

(defun pichat-job-executor-chain-entry (executor root)
  "Return EXECUTOR's remembered entry for chain ROOT, or nil."
  (gethash root (pichat-job-executor-chains executor)))

(defun pichat-job-executor-chain-delivery-text (entry)
  "Describe the delivery of chain ENTRY's last finish to its chat, or nil.
The delivery is a plist with :state (sending, waiting, sent, queued or
not-notified) and :reason; it lasts only while Emacs runs."
  (when-let* ((delivery (plist-get entry :delivery)))
    (pcase (plist-get delivery :state)
      ("sending" "Sending to the starting chat")
      ("waiting" "Waiting for the starting chat's compaction to finish")
      ("sent" "Sent to the starting chat")
      ("queued" "Sent. Queued after the starting chat's current work")
      (_ (concat "Not notified: " (or (plist-get delivery :reason) "unknown reason"))))))

(defun pichat-job-executor--chains-check (executor)
  "Report each remembered chain of EXECUTOR that finished since its last report.
A chain is finished when every member is finished or uncertain.  An after-run
job is queued in the same transaction as its predecessor's stop, so a chain
never looks finished between two of its runs, unless the run deferred it
(see `pichat-job-dispatch-deferred'): then each settled run is a finish.
A finish is identified by its
member runs: releasing an uncertain run does not report again, a Repeat or
Continue added to the chain does.  Entries whose root was deleted are
forgotten, and a chat that is gone is dropped, keeping why."
  (let ((table (pichat-job-executor-chains executor))
        (store (pichat-job-executor-store executor)))
    (dolist (root (hash-table-keys table))
      (when-let* ((entry (gethash root table)))
        (let ((chain (condition-case nil (pichat-job-chain store root)
                       (pichat-job-error nil))))
          (if (not (and chain (equal root (plist-get chain :root))))
              (progn
                (remhash root table)
                (pichat-hooks-run 'pichat-job-executor-chain-forgotten-functions
                                  executor entry))
            (when-let* ((chat (plist-get entry :chat))
                        (lost (pichat-job-conversation-address-lost chat)))
              (setf (plist-get entry :chat) nil
                    (plist-get entry :lost) lost))
            (let ((members (append (plist-get chain :members) nil)))
              (when (seq-every-p (lambda (run) (member (plist-get run :state) '("finished" "uncertain")))
                                 members)
                (let ((finish (mapcar (lambda (run) (plist-get run :id)) members)))
                  (unless (equal finish (plist-get entry :finished))
                    ;; Mark first: a function may cause nested changes.
                    (setf (plist-get entry :finished) finish)
                    (pichat-hooks-run 'pichat-job-executor-chain-finished-functions
                                      executor entry chain)))))))))))

(defun pichat-job-executor--finished-check (executor &optional quiet)
  "Report each run of EXECUTOR's store that finished since the last check.
Record the finished run IDs; with QUIET, record them without reporting.
Runs deleted since the last check are dropped from the record."
  (let* ((store (pichat-job-executor-store executor))
         (known (pichat-job-executor-finished-runs executor))
         (current (make-hash-table :test #'equal))
         new)
    (seq-doseq (run (plist-get (pichat-job-store-data store) :runs))
      (when (equal (plist-get run :state) "finished")
        (let ((id (plist-get run :id)))
          (puthash id t current)
          (unless (gethash id known) (push id new)))))
    ;; Record first: a function may cause nested changes.
    (setf (pichat-job-executor-finished-runs executor) current)
    (unless quiet
      (dolist (id (nreverse new))
        ;; A function may already have deleted a later run.
        (when-let* ((run (condition-case nil (pichat-job-record store 'runs id)
                           (pichat-job-error nil))))
          (pichat-hooks-run 'pichat-job-run-finished-functions run))))))

(defun pichat-job-executor-notify-changed (executor)
  "Tell observers that EXECUTOR's jobs, job runs or their execution changed.
Call it after changing EXECUTOR's store other than through EXECUTOR.  Job
runs and remembered run chains that have finished since the last call are
reported first, through `pichat-job-run-finished-functions' and the chain
hooks; then `pichat-job-executor-changed-functions' runs."
  (condition-case err (pichat-job-executor--finished-check executor)
    (error (message "PiChat job run check failed: %s" (error-message-string err))))
  (condition-case err (pichat-job-executor--chains-check executor)
    (error (message "PiChat chain check failed: %s" (error-message-string err))))
  (pichat-hooks-run 'pichat-job-executor-changed-functions executor))

(defun pichat-job-executor-schedule-stop (executor)
  "Retire EXECUTOR's timing callbacks without cancelling runs or saved rules."
  (when (pichat-job-executor-schedules executor)
    (maphash (lambda (_id entry) (cancel-timer (cdr entry)))
             (pichat-job-executor-schedules executor))
    (clrhash (pichat-job-executor-schedules executor)))
  (setf (pichat-job-executor-schedules-closed executor) t))

(defun pichat-job-executor-schedule-refresh (executor)
  "Synchronize owned native one-shot timers with EXECUTOR's durable definitions.
Call explicitly after definition/timing changes, never from a UI redraw or hook.
Retain identical timers: refreshing a late timer must not skip its due work."
  (unless (or (pichat-job-executor-schedules-closed executor)
              (pichat-job-executor-schedule-error executor))
    (let ((timers (or (pichat-job-executor-schedules executor)
                      (setf (pichat-job-executor-schedules executor)
                            (make-hash-table :test #'equal))))
          (wanted (make-hash-table :test #'equal)))
      (seq-doseq (job (pichat-job-records (pichat-job-executor-store executor) 'jobs))
        (let ((schedule (plist-get job :schedule)))
          (when (eq (plist-get schedule :enabled) t)
            (puthash (plist-get job :id) schedule wanted))))
      (seq-doseq (run (pichat-job-records (pichat-job-executor-store executor) 'runs))
        (when (and (pichat-job-conversation-p run) (equal (plist-get run :state) "scheduled"))
          (puthash (plist-get run :id)
                   (list :conversation run :next (plist-get (plist-get run :trigger) :due)) wanted)))
      (maphash (lambda (id entry)
                 (unless (equal (car entry) (gethash id wanted))
                   (cancel-timer (cdr entry))
                   (remhash id timers))) timers)
      (maphash
       (lambda (id schedule)
         (unless (gethash id timers)
           (let ((entry (cons schedule nil)))
             (setcdr entry
                     (run-at-time
                      (seconds-to-time (plist-get schedule :next)) nil
                      (lambda ()
                        (when (and (not (pichat-job-executor-schedules-closed executor))
                                   (eq entry (gethash id timers)))
                          (remhash id timers)
                          (condition-case err
                              (progn
                                (if-let* ((run (plist-get schedule :conversation)))
                                    (pichat-job-executor--conversation-dispatch executor id run)
                                  (pichat-job-schedule-dispatch
                                   (pichat-job-executor-store executor) id schedule
                                   (float-time) pichat-jobs-queue-limit))
                                ;; Rearm before runtime startup can process nested events.
                                (pichat-job-executor-schedule-refresh executor)
                                (pichat-job-executor-notify-changed executor)
                                (pichat-job-executor-pump executor))
                            (error
                             ;; Storage failure must not create an unrecorded attempt
                             ;; or spin/retry the same overdue occurrence.
                             (pichat-job-executor-schedule-stop executor)
                             (setf (pichat-job-executor-schedule-error executor)
                                   (format "Scheduling stopped (%s). Inspect storage and restart Emacs"
                                           (car err)))
                             (pichat-job-executor-notify-changed executor)
                             (message "%s" (pichat-job-executor-schedule-error executor))))))))
             (puthash id entry timers)))) wanted))))

(defun pichat-job-executor-schedule-change (executor id rule &optional project)
  "Save ID's RULE and PROJECT disabled, then update EXECUTOR's timer ownership."
  (pichat-job-schedule-set (pichat-job-executor-store executor) id rule project)
  (pichat-job-executor-schedule-refresh executor)
  (pichat-job-executor-notify-changed executor))

(defun pichat-job-executor-schedule-enable (executor id enabled)
  "Explicitly ENABLED or disable ID's future submissions in EXECUTOR."
  (when (and enabled (pichat-job-executor-schedule-error executor))
    (user-error "%s" (pichat-job-executor-schedule-error executor)))
  (pichat-job-schedule-enable (pichat-job-executor-store executor) id enabled)
  (pichat-job-executor-schedule-refresh executor)
  (pichat-job-executor-notify-changed executor))

(defun pichat-job-executor-schedule-run-now (executor id expected)
  "Explicitly consume ID's authorized one-shot owned by EXPECTED in EXECUTOR.
Retire its original timer before hooks or startup can process nested events."
  (when (or (pichat-job-executor-schedules-closed executor)
            (pichat-job-executor-schedule-error executor))
    (user-error "Scheduling is stopped. Inspect storage and restart Emacs"))
  (unless (and (equal expected (plist-get (pichat-job-record (pichat-job-executor-store executor) 'jobs id)
                                        :schedule))
               (pichat-job-schedule-run-now-p expected))
    (user-error "Schedule changed. Reopen its report"))
  (let ((run
         (condition-case err
             (pichat-job-schedule-dispatch
              (pichat-job-executor-store executor) id expected
              (float-time) pichat-jobs-queue-limit t)
           (error
            ;; Never let the original timer send later after a failed write.
            (pichat-job-executor-schedule-stop executor)
            (setf (pichat-job-executor-schedule-error executor)
                  (format "Scheduling stopped (%s). Inspect storage and restart Emacs" (car err)))
            (pichat-job-executor-notify-changed executor)
            (signal (car err) (cdr err))))))
    (pichat-job-executor-schedule-refresh executor)
    (pichat-job-executor-notify-changed executor)
    (when run (pichat-job-executor-pump executor))
    (unless run (user-error "Not submitted. Inspect the schedule's current reason"))
    run))

(defun pichat-job-executor--conversation-dispatch (executor id expected &optional run-now)
  "Consume EXPECTED conversation ID using live authority in EXECUTOR.
RUN-NOW dispatches the same scheduled continuation before its due time."
  (let* ((store (pichat-job-executor-store executor))
         (run (pichat-job-record store 'runs id))
         (capture (gethash id (pichat-job-executor-conversations executor))))
    (when (and (equal run expected) (pichat-job-conversation-p run)
               (equal (plist-get run :state) "scheduled"))
      (prog1
          (if (not (and capture (pichat-job-conversation-current-p capture)))
              (progn (pichat-job-executor--conversation-invalidated executor id nil) nil)
            (pichat-job-conversation-dispatch
             store id expected (float-time) pichat-jobs-queue-limit nil run-now))
        (when (equal "finished" (plist-get (pichat-job-record store 'runs id) :state))
          (pichat-job-executor--conversation-notice executor id capture)
          (pichat-job-executor--conversation-forget executor id))))))

(defun pichat-job-executor-conversation-run-now (executor id expected)
  "Explicitly consume pending conversation ID early in EXECUTOR.
EXPECTED must be the exact run reviewed by the caller.  Existing live authority,
queue limits and fresh pre-submission verification remain mandatory."
  (when (or (pichat-job-executor-schedules-closed executor)
            (pichat-job-executor-schedule-error executor))
    (user-error "Scheduling is stopped. Inspect storage and restart Emacs"))
  (unless (and (equal expected (pichat-job-record (pichat-job-executor-store executor) 'runs id))
               (pichat-job-conversation-p expected)
               (equal (plist-get expected :state) "scheduled"))
    (user-error "Scheduled continuation changed. Reopen its report"))
  (let ((run
         (condition-case err
             (pichat-job-executor--conversation-dispatch executor id expected t)
           (error
            ;; A failed commit must not leave the old timer able to send later.
            (pichat-job-executor-schedule-stop executor)
            (setf (pichat-job-executor-schedule-error executor)
                  (format "Scheduling stopped (%s). Inspect storage and restart Emacs" (car err)))
            (pichat-job-executor-notify-changed executor)
            (signal (car err) (cdr err))))))
    ;; Remove the original callback before hooks or startup can process events.
    (pichat-job-executor-schedule-refresh executor)
    (pichat-job-executor-notify-changed executor)
    (when run (pichat-job-executor-pump executor))
    (unless run (user-error "Not sent. Inspect the continuation's current reason"))
    run))

(defun pichat-job-executor--run (execution)
  "Return EXECUTION's detached durable run."
  (pichat-job-record (pichat-job-executor-store
                      (pichat-job-execution-executor execution))
                     'runs (pichat-job-execution-id execution)))

(defun pichat-job-executor--owned-p (execution)
  "Whether callbacks still belong to EXECUTION's exact process lifetime."
  (let ((session (pichat-job-execution-session execution)))
    (and (not (pichat-job-execution-retired execution))
         (eq execution (gethash (pichat-job-execution-id execution)
                               (pichat-job-executor-contexts
                                (pichat-job-execution-executor execution))))
         (or (null (pichat-job-execution-process execution))
             (and (eq (pichat-job-execution-process execution)
                      (pichat-session-process session))
                  (eql (pichat-job-execution-generation execution)
                       (pichat-session-process-generation session)))))))

(defun pichat-job-executor--source-p (execution)
  "Whether EXECUTION still hosts its captured Pi source."
  (let ((session (pichat-job-execution-session execution)))
    (and (pichat-job-executor--owned-p execution)
         (equal (pichat-job-execution-source execution)
                (list (pichat-session-id session) (pichat-session-session-file session)))
         (or (not (pichat-job-execution-borrowed execution))
             (and (pichat-job-conversation-source-p (pichat-job-execution-borrowed execution))
                  (eq (pichat-job-execution-guard execution) (pichat-session-input-guard session)))))))

(defun pichat-job-executor--clear-timer (execution)
  "Cancel EXECUTION's bounded control timer."
  (when-let* ((timer (pichat-job-execution-timer execution))) (cancel-timer timer))
  (setf (pichat-job-execution-timer execution) nil))

(defun pichat-job-executor--retire (execution &optional release)
  "Retire EXECUTION's callbacks, preserving its readable transcript.
Restore borrowed uncertain ownership only on explicit RELEASE after
inspection."
  (pichat-job-executor--clear-timer execution)
  (when-let* ((cancel (pichat-job-execution-watch execution))) (funcall cancel))
  (setf (pichat-job-execution-watch execution) nil
        (pichat-job-execution-retired execution) t)
  (dolist (pair (pichat-job-execution-handlers execution))
    (pichat-off (car pair) (cdr pair) (pichat-job-execution-session execution)))
  (setf (pichat-job-execution-handlers execution) nil)
  (when (pichat-job-execution-borrowed execution)
    (pichat-job-executor--conversation-forget
     (pichat-job-execution-executor execution) (pichat-job-execution-id execution))
    (when (or release
              (not (equal (condition-case nil (plist-get (pichat-job-executor--run execution) :state)
                            (pichat-job-error nil))
                          "uncertain")))
      (let* ((session (pichat-job-execution-session execution))
             (buffer (plist-get (pichat-job-execution-borrowed execution) :buffer)))
        (when (eq (pichat-session-input-guard session) (pichat-job-execution-guard execution))
          (setf (pichat-session-input-guard session) (pichat-job-execution-previous-guard execution)))
        (when (buffer-live-p buffer)
          (with-current-buffer buffer
            (when (eq pichat-job-executor--buffer-execution execution)
              (setq pichat-job-executor--buffer-execution (pichat-job-execution-previous-buffer-execution execution))
              (unless pichat-job-executor--buffer-execution
                (remove-hook 'kill-buffer-query-functions #'pichat-job-executor--guard-kill t)))))))))

(defun pichat-job-executor--advance (execution state &optional details)
  "Durably advance EXECUTION to STATE with DETAILS."
  (when (pichat-job-executor--owned-p execution)
    (let ((run (pichat-job-advance
                (pichat-job-executor-store (pichat-job-execution-executor execution))
                (pichat-job-execution-id execution) (pichat-job-execution-token execution)
                state details pichat-jobs-queue-limit)))
      (when run
        (when (member state '("finished" "uncertain"))
          (pichat-job-executor--retire execution))
        (pichat-job-executor-notify-changed (pichat-job-execution-executor execution))
        (when (member state '("finished" "uncertain"))
          (pichat-job-executor-pump (pichat-job-execution-executor execution))))
      run)))

(defun pichat-job-executor--uncertain (execution reason)
  "Retain EXECUTION's global slot with bounded redacted REASON; never replay."
  ;; Retain the last synchronized cache where available, never live UI text.
  ;; It may predate the stop, so the event remains explicitly partial.
  (when (pichat-job-executor--owned-p execution)
    (let* ((session (pichat-job-execution-session execution))
           (store (pichat-job-executor-store (pichat-job-execution-executor execution)))
           (cache (and session (not (pichat-job-execution-borrowed execution))
                       (pichat-chat-canonical-entry-cache session)))
           (digest (or (plist-get (pichat-job-executor--run execution) :evidence)
                       (and cache
                            (condition-case nil
                                (pichat-job-evidence-save
                                 store (plist-get (pichat-job-executor--cache-result cache) :capture))
                              (error nil))))))
      (pichat-job-executor--advance
       execution "uncertain"
       (append (list :reason (pichat-chat-diagnostics-safe-summary-text reason))
               (when digest (list :evidence digest)))))))

(defun pichat-job-executor--deadline (execution reason)
  "Start a bounded control wait for EXECUTION, using REASON on timeout."
  (pichat-job-executor--clear-timer execution)
  (setf (pichat-job-execution-timer execution)
        (run-at-time pichat-jobs-control-timeout nil
                     (lambda ()
                       (when (pichat-job-executor--owned-p execution)
                         (if (and (pichat-job-execution-borrowed execution)
                                  (not (pichat-job-execution-submitted execution)))
                             (pichat-job-executor--failed execution reason)
                           (pichat-job-executor--uncertain execution reason)))))))

(defun pichat-job-executor--startup-failure (session)
  "Return SESSION's tool or extension startup failure, or nil.
The startup checks record it before the runtime stops; the run reports
it instead of the generic process exit or ended runtime."
  (when-let* (((pichat-session-p session))
              (record (seq-find (lambda (record)
                                  (memq (plist-get record :category)
                                        '(extension-failed tool-startup-failed)))
                                (pichat-session-diagnostics session)))
              ((eql (car (plist-get record :notice-context))
                    (pichat-session-process-generation session))))
    (plist-get record :summary)))

(defun pichat-job-executor--failed (execution reason)
  "Handle a control failure in EXECUTION with REASON.
Before submission, a tool or extension startup failure replaces REASON."
  (when (pichat-job-executor--owned-p execution)
    (cond
     ((pichat-job-execution-submitted execution)
      (pichat-job-executor--uncertain execution reason))
     ((pichat-job-execution-borrowed execution)
      (pichat-job-executor--conversation-invalidated
       (pichat-job-execution-executor execution) (pichat-job-execution-id execution) reason))
     (t (pichat-job-executor--stop-before-prompt
         execution "failed"
         (or (pichat-job-executor--startup-failure
              (pichat-job-execution-session execution))
             reason))))))

(defun pichat-job-executor--stop-before-prompt (execution result reason &optional captured)
  "Stop EXECUTION's exact owned lifetime and finish only on exit evidence.
RESULT and REASON describe startup failure, cancellation or captured completion.
CAPTURED is already durable synchronized evidence for a settled run.
SSH reuses the verified-lifetime observer, never the local endpoint's sentinel."
  (if (pichat-job-execution-borrowed execution)
      ;; Borrowing never invokes a worker's stop/read-only cleanup policy.
      (pichat-job-executor--advance
       execution "finished" (append (list :result (if captured result "cancelled")
                                          :safe-to-release t :reason reason) captured))
    (let* ((session (pichat-job-execution-session execution))
           (process (pichat-session-process session))
           (transport (pichat-session-transport session)))
    ;; Suppress sentinel/control failure handling while the stop barrier owns it.
    (setf (pichat-job-execution-cancelling execution) t
          (pichat-job-execution-cleanup execution) (and captured t))
    (pichat-job-executor--clear-timer execution)
    (cl-labels
        ((finish ()
           (when (buffer-live-p (pichat-session-buffer session))
             (with-current-buffer (pichat-session-buffer session)
               (setq buffer-read-only t)))
           (pichat-job-executor--advance
            execution "finished" (append (list :result result :safe-to-release t :reason reason)
                                         captured))
           (pichat-job-executor-pump (pichat-job-execution-executor execution))))
      (if (eq (pichat-transport-kind (pichat-session-transport session)) 'ssh)
          (if (not (pichat-process-lifetime-supported-p process))
              (progn
                (ignore-errors (pichat-backend-stop-session session))
                (pichat-job-executor--uncertain execution
                                                "SSH stop lacks verified Pi identity"))
            (cl-labels
                ((start-watch ()
                   (setf (pichat-job-execution-watch execution) nil)
                   (when (pichat-job-executor--owned-p execution)
                     (condition-case err
                         (setf (pichat-job-execution-watch execution)
                               (pichat-process-lifetime-watch
                                transport (pichat-session-runtime-cwd session)
                                process pichat-jobs-control-timeout nil
                                (lambda ()
                                  (when (pichat-job-executor--owned-p execution)
                                    (pichat-backend-stop-session session)))
                                (lambda (success failure)
                                  (when (pichat-job-executor--owned-p execution)
                                    (if success
                                        (progn
                                          (pichat-process-lifetime-confirm process)
                                          (finish)
                                          ;; Completion can pump another same-target
                                          ;; launch. Cleanup owns the captured process
                                          ;; and survives execution retirement.
                                          (pichat-transport-run-when-idle
                                           transport
                                           (lambda ()
                                             (pichat-process-lifetime-cleanup process)))
                                          (pichat-job-executor--forget-runtime execution))
                                      (pichat-job-executor--uncertain execution failure))))))
                       (error (pichat-job-executor--uncertain
                               execution (error-message-string err)))))))
              (if (pichat-transport-busy-p transport)
                  ;; Retirement cancels the wait just as it cancels an observer.
                  (setf (pichat-job-execution-watch execution)
                        (pichat-transport-defer transport #'start-watch))
                (start-watch))))
        (pichat-backend-stop-session session)
        (if (pichat-session-alive-p session)
            (pichat-job-executor--uncertain execution "Local process did not stop")
          (finish)
          (pichat-job-executor--forget-runtime execution)))))))

(defun pichat-job-executor--forget-session (execution session)
  "Forget stopped runtime SESSION of retired EXECUTION.
Clear EXECUTION's reference first, so Diagnostics uses the recorded note."
  (when (eq (pichat-job-execution-session execution) session)
    (setf (pichat-job-execution-session execution) nil))
  (when (fboundp 'pichat-forget-session)
    (condition-case err (pichat-forget-session session)
      (error (message "PiChat could not forget the job's runtime: %s"
                      (error-message-string err))))))

(defun pichat-job-executor--forget-on-kill ()
  "Forget the completed job runtime of the chat buffer being killed."
  (when-let* ((execution pichat-job-executor--buffer-execution)
              (session (pichat-job-execution-session execution)))
    (when (eq session (bound-and-true-p pichat-chat-session))
      (pichat-job-executor--forget-session execution session))))

(defun pichat-job-executor--forget-runtime (execution)
  "Forget completed EXECUTION's stopped runtime and kill its chat buffer.
Only with `pichat-jobs-forget-completed-runtimes', for a retired owned
execution whose durable run finished with result completed.  A chat buffer
shown in a window is kept; its runtime is forgotten when it is killed."
  (let ((session (pichat-job-execution-session execution)))
    (when (and pichat-jobs-forget-completed-runtimes session
               (pichat-job-execution-retired execution)
               (not (pichat-job-execution-borrowed execution))
               (not (pichat-session-alive-p session))
               (let ((run (condition-case nil (pichat-job-executor--run execution)
                            (pichat-job-error nil))))
                 (and (equal (plist-get run :state) "finished")
                      (equal (plist-get run :result) "completed"))))
      (let ((buffer (pichat-chat-owned-buffer session)))
        (if (and buffer (get-buffer-window buffer t))
            (with-current-buffer buffer
              (add-hook 'kill-buffer-hook #'pichat-job-executor--forget-on-kill nil t))
          (pichat-job-executor--forget-session execution session)
          (when buffer
            (condition-case err (kill-buffer buffer)
              (error (message "PiChat could not close the job's chat: %s"
                              (error-message-string err))))))))))

(defun pichat-job-executor--guard (execution command)
  "Permit owned input or read-only COMMAND for EXECUTION's inspection chat."
  (unless (or (eq pichat-job-executor--input-owner execution)
              pichat-rpc-internal-request
              (and (stringp command) (string-prefix-p "get_" command))
              (equal command "extension_ui_response"))
    (user-error "This is a job-owned chat. Use Jobs to run, repeat or cancel work")))

(defun pichat-job-executor--guard-kill ()
  "Keep an active job chat owner alive until job cancellation is resolved."
  (if-let* ((execution (bound-and-true-p pichat-job-executor--buffer-execution)))
      (if (pichat-job-execution-retired execution) t
        (message "Active job owns this chat. Cancel it through Jobs before killing") nil)
    t))

(defun pichat-job-executor--call (execution type payload continuation)
  "Send owned control TYPE/PAYLOAD for EXECUTION; invoke CONTINUATION on success."
  (when (pichat-job-executor--owned-p execution)
    (let ((pichat-job-executor--input-owner execution)
          (pichat-rpc-request-timeout pichat-jobs-control-timeout))
      (pichat-rpc-send
       (pichat-job-execution-session execution) type payload
       (lambda (response _session)
         (when (and (pichat-job-executor--owned-p execution)
                    (not (and (pichat-job-execution-cancelling execution)
                              (not (pichat-job-execution-submitted execution)))))
           (condition-case err (funcall continuation response)
             (error (pichat-job-executor--failed execution (error-message-string err))))))
       (lambda (response _session)
         (unless (pichat-job-execution-cancelling execution)
           (pichat-job-executor--failed execution (or (plist-get response :error)
                                                     "Job control request failed"))))))))

(defun pichat-job-executor--ready (execution response)
  "Prepare EXECUTION to submit work after checking initial state RESPONSE."
  (let* ((session (pichat-job-execution-session execution))
         (data (plist-get response :data))
         (model (plist-get data :model))
         (actual (and model (concat (plist-get model :provider) "/" (plist-get model :id))))
         (expected (pichat-session-startup-model session)))
    (unless (and (pichat-job--text-p (pichat-session-id session))
                 (pichat-job--text-p (pichat-session-session-file session))
                 (equal expected actual)
                 (not (pichat-session-streaming-p session)))
      (error "Job startup did not confirm a fresh saved session and selected model"))
    (pichat-session-report-thinking-level session data)
    (setf (pichat-job-execution-source execution)
          (list (pichat-session-id session) (pichat-session-session-file session)))
    (pichat-job-executor--call
     execution "set_auto_retry" '(:enabled :json-false)
     (lambda (_response)
       (pichat-job-executor--call
        execution "set_auto_compaction" '(:enabled :json-false)
        (lambda (_response)
          (pichat-job-executor--clear-timer execution)
          (pichat-job-executor--advance
           execution "running" (list :runtime-id (pichat-session-runtime-id session)
                                      :session-file (pichat-session-session-file session)))
          ;; Write running before the possibly ambiguous external submission.
          (setf (pichat-job-execution-submitted execution) t)
          (let ((pichat-job-executor--input-owner execution))
            (pichat-backend-submit-prompt
             session (pichat-job-prompt (pichat-job-executor--run execution)) nil nil
             (lambda (ack _session)
               (when (pichat-job-executor--owned-p execution)
                 (if (member (plist-get (plist-get ack :data) :disposition)
                             '(nil "started"))
                     (setf (pichat-job-execution-accepted execution) t)
                   (pichat-job-executor--uncertain execution "Prompt was not accepted as agent work"))))
             (lambda (_response _session)
               (unless (pichat-job-execution-cancelling execution)
                 (pichat-job-executor--failed execution "Job submission failed or was ambiguous")))))))))))

(defun pichat-job-executor--cache-result (cache)
  "Extract final response and run-bounded transcript from authoritative CACHE.
Use active-branch order, not hash order or accumulated commentary.  An empty
last response stays empty.  No domain success is inferred from prose."
  (let* ((entries (pichat-pi-entry-cache-active-branch cache))
         (assistant (cl-loop for entry in entries
                             for message = (plist-get entry :message)
                             when (equal (plist-get message :role) "assistant")
                             collect message))
         (bad (seq-find (lambda (message)
                          (member (plist-get message :stopReason) '("error" "aborted")))
                        (reverse assistant)))
         (transcript (pichat-pi-build-canonical-transcript cache))
         (response (pichat-chat-navigation-select-response transcript nil nil)))
    (unless response (error "Settled job has no authoritative assistant result"))
    (let ((markdown (pichat-chat-navigation-response-markdown response)))
      (list :result (if bad "failed" "completed")
            :reason (when bad
                      (pichat-chat-diagnostics-safe-summary-text
                       (or (plist-get bad :errorMessage) "Agent stopped abnormally")))
            :summary (truncate-string-to-width markdown 2000 nil nil "…")
            :capture (list :version 2 :response markdown
                           :response-entry (pichat-chat-navigation-response-node-key response)
                           :leaf (pichat-entry-cache-leaf-id cache)
                           :captured-at (pichat-job--now)
                           ;; RPC uses plist/list JSON.  Evidence uses vectors for
                           ;; arrays so json-serialize cannot mistake content or
                           ;; tool arguments for object property lists.
                           :entries (pichat-job-evidence-value
                                     (vconcat entries)))))))

(defun pichat-job-executor--synchronized (execution payload)
  "Validate settled synchronized PAYLOAD and fresh idle state for EXECUTION."
  (when (and (pichat-job-execution-settled execution)
             (not (pichat-job-execution-cleanup execution))
             (eql (plist-get payload :settlement-sequence)
                  (pichat-job-execution-settlement execution))
             (pichat-job-executor--source-p execution)
             (eql (plist-get payload :process-generation)
                  (pichat-job-execution-generation execution))
             (equal (list (plist-get payload :session-id) (plist-get payload :session-file))
                    (pichat-job-execution-source execution)))
    (let* ((qualified (when (pichat-job-execution-borrowed execution)
                        (pichat-job-conversation-outcome
                         (pichat-job-execution-borrowed execution) (plist-get payload :cache)
                         (pichat-job-prompt (pichat-job-executor--run execution)))))
           (outcome (pichat-job-executor--cache-result (plist-get payload :cache))))
      (when qualified
        (setf (plist-get outcome :result) (plist-get qualified :result)
              (plist-get outcome :reason) (plist-get qualified :reason)
              (plist-get (plist-get outcome :capture) :boundary) (plist-get qualified :boundary)
              (plist-get (plist-get outcome :capture) :prompt-entry) (plist-get qualified :prompt-entry)))
      (pichat-job-executor--call
       execution "get_state" nil
       (lambda (response)
        ;; Several qualified sync notifications can race their idle-state replies.
        ;; The first completion owns cleanup; later replies must not start a
        ;; second stop observer or turn the stopping runtime into a sync failure.
        (unless (pichat-job-execution-cleanup execution)
         (unless (and (pichat-job-executor--source-p execution)
                      (or (not (pichat-job-execution-borrowed execution))
                          (and (pichat-job-execution-accepted execution)
                               (pichat-job-conversation-state-p
                                (pichat-job-execution-borrowed execution) (plist-get response :data))
                               (eq (plist-get payload :cache)
                                   (pichat-chat-canonical-entry-cache (pichat-job-execution-session execution)))))
                      (eq (pichat-session-state (pichat-job-execution-session execution)) 'idle))
           (error "Settled job source/state changed before completion"))
         (when (> (pichat-chat-pending-user-input-count
                   (pichat-job-execution-session execution)) 0)
           (error "Settled job still has pending user input"))
         (let* ((store (pichat-job-executor-store (pichat-job-execution-executor execution)))
                (capture (append (plist-get outcome :capture)
                                 (list :source (vconcat (pichat-job-execution-source execution)))))
                (digest (pichat-job-evidence-save store capture))
                (captured (list :summary (plist-get outcome :summary)
                                :evidence digest :synchronized t)))
           ;; Persist evidence before stopping.  A crash/failed stop leaves
           ;; settling/uncertain with the report intact and its slot still held.
           (pichat-job-advance store (pichat-job-execution-id execution)
                               (pichat-job-execution-token execution) "settling" captured)
           ;; Without declared access modes, no job can assert that descendants
           ;; are harmless.  Keep the existing conservative abnormal-stop guard.
           (if (or (pichat-job-execution-cancelling execution)
                   (equal (plist-get outcome :result) "failed"))
               ;; Keep the agent's own error in the reason: an after-run job
               ;; gets no conversation to classify the failure from.
               (pichat-job-executor--uncertain
                execution (concat "Agent stopped abnormally. Tool descendants need inspection"
                                  (when-let* (((not (pichat-job-execution-cancelling execution)))
                                              (error (plist-get outcome :reason)))
                                    (concat ": " error))))
             (pichat-job-executor--stop-before-prompt
              execution (plist-get outcome :result) (plist-get outcome :reason) captured)))))))))

(defun pichat-job-executor--event (execution event payload)
  "Handle an owned runtime EVENT/PAYLOAD for EXECUTION."
  (when (pichat-job-executor--owned-p execution)
    (condition-case err
        (pcase event
          ('rpc-event
           (pcase (plist-get payload :normalized-event)
             ('agent-start
              (if (pichat-job-execution-settled execution)
                  (pichat-job-executor--uncertain execution "Unexpected new agent work after settlement")
                (setf (pichat-job-execution-started execution) t)))
             ('agent-settled
              (when (pichat-job-execution-submitted execution)
                (if (not (pichat-job-executor--source-p execution))
                    (pichat-job-executor--uncertain execution "Job conversation source changed")
                  (setf (pichat-job-execution-settled execution) t
                        (pichat-job-execution-settlement execution)
                        (1+ (pichat-chat-settlement-sequence
                             (pichat-session-buffer (pichat-job-execution-session execution)))))
                  (pichat-job-executor--advance execution "settling")
                  (pichat-job-executor--deadline execution "Result not synchronized after settlement"))))))
          ('transcript-synchronized (pichat-job-executor--synchronized execution payload))
          ('transcript-sync-failed
           (when (and (pichat-job-execution-settled execution)
                      (eql (plist-get payload :settlement-sequence)
                           (pichat-job-execution-settlement execution)))
             (pichat-job-executor--uncertain execution "Result not synchronized")))
          ('session-rebinding
           (pichat-job-executor--uncertain execution "Job conversation cannot be rebound"))
          ('user-input-pending-changed
           (pichat-job-executor-notify-changed (pichat-job-execution-executor execution)))
          ('session-ended
           (unless (pichat-job-execution-cancelling execution)
             (pichat-job-executor--failed execution "Job runtime ended before verified completion"))))
      (error (pichat-job-executor--uncertain execution (error-message-string err))))))

(defun pichat-job-executor--conversation-forget (executor id)
  "Revoke EXECUTOR's permission to send continuation ID without stopping Pi."
  (when-let* ((capture (gethash id (pichat-job-executor-conversations executor))))
    (setf (plist-get capture :invalidated) t)
    (remhash id (pichat-job-executor-conversations executor))
    (dolist (pair (plist-get capture :handlers))
      (pichat-off (car pair) (cdr pair) (plist-get capture :session)))
    (when (buffer-live-p (plist-get capture :buffer))
      (with-current-buffer (plist-get capture :buffer)
        (remove-hook 'kill-buffer-hook (plist-get capture :kill-hook) t)))))

(defvar-local pichat-job-executor--continuation-notice nil
  "Last invalidated scheduled continuation available to review or reschedule.")

(defun pichat-job-executor--conversation-clear-notice ()
  "Discard source-qualified feedback and actions in the current chat."
  (setq pichat-job-executor--continuation-notice nil)
  (pichat-chat-clear-status 'scheduled-continuation))

(defun pichat-job-executor--conversation-notice (executor id capture)
  "Show EXECUTOR's notice for ID in CAPTURE's chat without selecting it."
  (when (and capture (not (plist-get capture :notified))
             (pichat-job-conversation-notice-p capture))
    (setf (plist-get capture :notified) t)
    ;; Presentation failure must not prevent retiring cancelled live authority.
    (condition-case nil
        (let ((run (pichat-job-record (pichat-job-executor-store executor) 'runs id)))
          (with-current-buffer (plist-get capture :buffer)
            (setq pichat-job-executor--continuation-notice (list executor id capture))
            (add-hook 'pichat-chat-source-reset-hook #'pichat-job-executor--conversation-clear-notice nil t)
            (pichat-chat-set-status
             'scheduled-continuation
             (format "Scheduled continuation · Pi session %s: %s. M-x pichat-job-review-continuation / pichat-job-reschedule-continuation"
                     (plist-get (plist-get capture :destination) :session-id)
                     (or (plist-get run :reason) "Not sent")))))
      (error nil))))

(defun pichat-job-executor--conversation-invalidated (executor id reason &optional evidence)
  "Record why continuation ID in EXECUTOR can no longer send.
REASON is the explanation and EVIDENCE describes what changed."
  (let* ((capture (gethash id (pichat-job-executor-conversations executor)))
         (store (pichat-job-executor-store executor))
         (run (pichat-job-record store 'runs id))
         (execution (gethash id (pichat-job-executor-contexts executor)))
         (evidence (or evidence (pichat-job-conversation-invalidation capture)))
         (reason (or reason (pichat-job-conversation-invalidation-text evidence))))
    (when capture (setf (plist-get capture :invalidated) t))
    (when (and (pichat-job-conversation-p run)
               (member (plist-get run :state) '("scheduled" "queued" "starting" "running" "settling")))
      (condition-case err
          (progn
            (cond
             ((member (plist-get run :state) '("scheduled" "queued"))
              (pichat-job-cancel-queued store id nil reason evidence))
             ((member (plist-get run :state) '("starting" "running" "settling"))
              (pichat-job-advance
               store id (plist-get run :attempt)
               (if (and execution (not (pichat-job-execution-submitted execution))) "finished" "uncertain")
               (list :reason reason :result "cancelled" :safe-to-release t :invalidation evidence))))
            (pichat-job-executor--conversation-notice executor id capture)
            (if execution (pichat-job-executor--retire execution)
              (pichat-job-executor--conversation-forget executor id))
            (pichat-job-executor-schedule-refresh executor)
            (pichat-job-executor-notify-changed executor)
            (pichat-job-executor-pump executor))
        (error
         ;; In-memory invalidation is final even if storage cannot record it.
         (pichat-job-executor-schedule-stop executor)
         (setf (pichat-job-executor-schedule-error executor)
               (format "Conversation scheduling stopped (%s). Inspect storage" (car err)))
         (pichat-job-executor-notify-changed executor))))))

(defun pichat-job-executor--conversation-observe (executor id capture)
  "Watch CAPTURE for changes while continuation ID waits in EXECUTOR."
  (let* ((session (plist-get capture :session))
         (handler
          (lambda (_session event payload)
            (let* ((execution (gethash id (pichat-job-executor-contexts executor)))
                   (submitted (and execution (pichat-job-execution-submitted execution)))
                   (own (and execution (eq pichat-job-executor--input-owner execution))))
              (when (and (eq capture (gethash id (pichat-job-executor-conversations executor)))
                         (or (memq event '(session-rebinding session-ended))
                             (and (eq event 'rpc-input-sending) (not own)
                                  (eq (pichat-rpc-command-intent (plist-get payload :command)) 'input)
                                  (not (and submitted (equal (plist-get payload :command) "extension_ui_response"))))
                             (and (eq event 'rpc-event) (not submitted)
                                  (memq (plist-get payload :normalized-event)
                                        '(agent-start compaction-start retry-start queue-update)))
                             (not (if submitted (pichat-job-conversation-source-p capture)
                                    (pichat-job-conversation-unchanged-p capture)))))
                (pichat-job-executor--conversation-invalidated
                 executor id (and submitted "Conversation ownership lost after possible submission. Inspect before release")
                 (pichat-job-conversation-invalidation capture event (plist-get payload :command)))))))
         (kill (lambda () (pichat-job-executor--conversation-invalidated
                           executor id "Originating chat closed. Scheduled prompt not sent or completion uncertain"
                           '(:code "ownership" :event "chat-closed" :fields ["chat-owner"])))))
    (setf (plist-get capture :handlers) nil (plist-get capture :kill-hook) kill)
    (dolist (event '(rpc-input-sending rpc-event session-rebinding session-ended
                    session-state-changed transcript-synchronized))
      (push (cons event handler) (plist-get capture :handlers))
      (pichat-on event handler session))
    (with-current-buffer (plist-get capture :buffer) (add-hook 'kill-buffer-hook kill nil t))))

(defun pichat-job-executor-conversation-schedule (executor capture prompt due replace accepted failure &optional current)
  "Verify and schedule reviewed CAPTURE/PROMPT/DUE in EXECUTOR.
REPLACE is an explicitly confirmed exact pending record.  ACCEPTED gets the
committed ID; FAILURE receives a bounded reason.  CURRENT guards a UI
invocation.
Nothing is sent and no runtime is acquired while preparing the schedule.

An error or quit before the durable commit calls FAILURE once; a quit then
propagates.  After the commit the run stays authorized: ACCEPTED is called
once and the run is observed even if a later step exits non-locally.  A later
error only reaches FAILURE as a report; a quit propagates."
  (when (or (pichat-job-executor-schedules-closed executor)
            (pichat-job-executor-schedule-error executor))
    (user-error "Scheduling is stopped. Inspect storage and restart Emacs"))
  (unless (pichat-job--text-p prompt) (user-error "Enter a continuation prompt first"))
  (let ((session (plist-get capture :session)) (completing nil))
    (pichat-job-conversation-verify
     capture
     (lambda (type success failed)
       (let ((pichat-rpc-request-timeout pichat-jobs-control-timeout))
         (pichat-rpc-send
          session type nil
          (lambda (response _session)
            ;; Verification checks run in this RPC callback, after the
            ;; invoking command returned; retire them on error or quit.
            (condition-case err (funcall success response)
              ((error quit)
               (unless completing
                 (funcall failed "Cannot verify conversation. Prompt not sent"))
               (when (eq (car err) 'quit) (signal (car err) (cdr err))))))
          (lambda (_response _session) (funcall failed "Cannot verify conversation. Prompt not sent")))))
     (lambda ()
       (setq completing t)
       (let (id)
         (condition-case err
             (progn
               (unless (and (or (not current) (funcall current))
                            (pichat-job-conversation-current-p capture))
                 (user-error "Composer or conversation changed. Reopen scheduling"))
               (setq id (pichat-job-conversation-schedule
                         (pichat-job-executor-store executor)
                         (pichat-job-conversation-spec capture prompt)
                         (plist-get capture :destination) due replace)))
           ((error quit)
            (funcall failure (pichat-chat-diagnostics-safe-summary-text (error-message-string err)))
            (when (eq (car err) 'quit) (signal (car err) (cdr err)))))
         (when id
           (condition-case err
               ;; Durable authorization precedes observers/timers; any missed
               ;; mutation still invalidates the captured input generation.
               (unwind-protect
                   (unwind-protect
                       (progn
                         (puthash id capture (pichat-job-executor-conversations executor))
                         (when replace
                           (pichat-job-executor--conversation-forget executor (plist-get replace :id))))
                     (funcall accepted id))
                 (if (pichat-job-conversation-current-p capture)
                     (progn
                       (pichat-job-executor--conversation-observe executor id capture)
                       (pichat-job-executor-schedule-refresh executor)
                       (pichat-job-executor-notify-changed executor))
                   (pichat-job-executor--conversation-invalidated
                    executor id "Conversation changed after authorization. Scheduled prompt not sent")))
             (error (funcall failure (pichat-chat-diagnostics-safe-summary-text (error-message-string err))))))))
     failure)))

(defun pichat-job-executor--conversation-start (executor run)
  "Start admitted continuation RUN in its existing runtime for EXECUTOR."
  (let* ((id (plist-get run :id))
         (capture (gethash id (pichat-job-executor-conversations executor)))
         (session (plist-get capture :session))
         (execution (pichat-job-execution--create
                     :executor executor :id id :token (plist-get run :attempt)
                     :borrowed capture :session session :process (plist-get capture :process)
                     :generation (plist-get (plist-get run :destination) :process-generation)
                     :source (list (plist-get (plist-get run :destination) :session-id)
                                   (plist-get (plist-get run :destination) :session-file)))))
    (if (not (and capture (pichat-job-conversation-current-p capture)))
        (pichat-job-executor--conversation-invalidated executor id nil)
      (puthash id execution (pichat-job-executor-contexts executor))
      (setf (pichat-job-execution-previous-guard execution) (pichat-session-input-guard session)
            (pichat-job-execution-guard execution)
            (lambda (command)
              (unless (or (eq pichat-job-executor--input-owner execution)
                          (eq (pichat-rpc-command-intent command) 'inspection)
                          (equal command "extension_ui_response"))
                (user-error "A scheduled attempt owns this chat. Use Jobs to cancel or inspect it")))
            (pichat-session-input-guard session) (pichat-job-execution-guard execution))
      (with-current-buffer (plist-get capture :buffer)
        (setf (pichat-job-execution-previous-buffer-execution execution) pichat-job-executor--buffer-execution)
        (setq pichat-job-executor--buffer-execution execution)
        (add-hook 'kill-buffer-query-functions #'pichat-job-executor--guard-kill nil t))
      (pichat-job-executor--listen execution)
      (pichat-job-executor--deadline execution "Scheduled attempt could not verify current conversation")
      (pichat-job-conversation-verify
       capture (lambda (type success _failure) (pichat-job-executor--call execution type nil success))
       (lambda ()
         ;; Pin verified execution evidence before transition hooks can reenter.
         (setf (plist-get capture :execution-model) (plist-get capture :verified-model))
         (unless (pichat-job-conversation-current-p capture (pichat-job-execution-guard execution))
           (pichat-job-executor--conversation-invalidated executor id nil))
         (when (and (pichat-job-executor--owned-p execution)
                    (pichat-job-executor--advance
                     execution "running" (list :runtime-id (pichat-session-runtime-id session)
                                               :session-file (pichat-session-session-file session)
                                               :execution-model (plist-get capture :verified-model))))
           (if (not (pichat-job-conversation-current-p capture (pichat-job-execution-guard execution)))
               (pichat-job-executor--conversation-invalidated executor id nil)
             (pichat-job-executor--clear-timer execution)
             (setf (pichat-job-execution-submitted execution) t)
             (let ((pichat-job-executor--input-owner execution)
                   (pichat-rpc-request-timeout pichat-jobs-control-timeout))
               (condition-case nil
                   (pichat-backend-submit-prompt
                    session (pichat-job-prompt run) nil nil
                    (lambda (response _session)
                      (when (pichat-job-executor--owned-p execution)
                        (if (equal (plist-get (plist-get response :data) :disposition) "started")
                            (setf (pichat-job-execution-accepted execution) t)
                          (pichat-job-executor--uncertain execution "Scheduled prompt was handled or queued, not attributable agent work"))))
                    (lambda (_response _session)
                      (pichat-job-executor--uncertain execution "Scheduled prompt submission failed or was ambiguous")))
                 (error (pichat-job-executor--uncertain execution "Scheduled prompt submission failed or was ambiguous")))))))
       (lambda (reason) (pichat-job-executor--conversation-invalidated executor id reason))
       (pichat-job-execution-guard execution)))
    execution))

(defun pichat-job-executor--listen (execution)
  "Subscribe EXECUTION before any prompt can produce fast events."
  (dolist (event '(rpc-event transcript-synchronized transcript-sync-failed
                  session-rebinding session-ended user-input-pending-changed))
    (let ((handler (lambda (_session event payload) (pichat-job-executor--event execution event payload))))
      (push (cons event handler) (pichat-job-execution-handlers execution))
      (pichat-on event handler (pichat-job-execution-session execution)))))

(defun pichat-job-executor--start-validated (execution session command)
  "Start EXECUTION's prepared SESSION with the destination-validated COMMAND."
  (let ((non-essential t))
    (setf (pichat-job-execution-session execution) session
          (pichat-session-input-guard session)
          (lambda (command) (pichat-job-executor--guard execution command)))
    (let ((buffer (pichat-chat-ensure session)))
      (with-current-buffer buffer
        (setq-local pichat-chat-stop-session-on-kill nil)
        (setq-local pichat-job-executor--buffer-execution execution)
        (add-hook 'kill-buffer-query-functions #'pichat-job-executor--guard-kill nil t)))
    (pichat-job-executor--listen execution)
    (pichat-start-prepared-session session t command)
    (setf (pichat-job-execution-process execution) (pichat-session-process session)
          (pichat-job-execution-generation execution) (pichat-session-process-generation session))
    (when (pichat-job-executor--owned-p execution)
      (pichat-job-executor--deadline execution "Job startup did not become ready")
      (pichat-job-executor--call execution "get_state" nil
                                 (lambda (response) (pichat-job-executor--ready execution response))))))

(defun pichat-job-executor--launch-failed (execution reason)
  "Report a failure REASON before or during EXECUTION's runtime startup."
  (if (pichat-job-execution-session execution)
      (pichat-job-executor--failed execution reason)
    (pichat-job-executor--advance execution "finished"
                                 (list :result "failed" :safe-to-release t
                                       :reason (pichat-chat-diagnostics-safe-summary-text reason)))))

(defun pichat-job-executor--discover-mcp (execution session command)
  "Validate COMMAND on SESSION's captured destination before starting EXECUTION."
  (let* ((transport (pichat-session-transport session))
         (pichat-mcp-launch-catalogue nil) ; Never borrow an interactive check.
         (cancel
          (pichat-mcp-launch-start
           session command
           (lambda (argv error)
             ;; Never spawn inside a probe's sentinel or SSH teardown.
             (pichat-transport-defer
              transport
              (lambda ()
                (when (pichat-job-executor--owned-p execution)
                  (setf (pichat-job-execution-watch execution) nil)
                  (condition-case err
                      (if error
                          (pichat-job-executor--launch-failed execution error)
                        (pichat-job-executor--start-validated execution session argv))
                    ((error quit)
                     (pichat-job-executor--launch-failed execution (error-message-string err)))))))))))
    (if (pichat-job-executor--owned-p execution)
        (setf (pichat-job-execution-watch execution) cancel)
      (funcall cancel))))

(defun pichat-job-executor--start (executor run)
  "Start admitted RUN through EXECUTOR without displaying or selecting a chat."
  (let* ((non-essential t)
         (id (plist-get run :id))
         (execution (pichat-job-execution--create :executor executor :id id
                                                 :token (plist-get run :attempt))))
    (puthash id execution (pichat-job-executor-contexts executor))
    (condition-case err
        (pcase-let ((`(,session ,command) (pichat-job-launch-prepare (plist-get run :spec))))
          (if (plist-get (pichat-session-tool-selection session) :mcp)
              (pichat-job-executor--discover-mcp execution session command)
            (pichat-job-executor--start-validated execution session command)))
      ((error quit)
       (pichat-job-executor--launch-failed execution (error-message-string err))))
    execution))

(defun pichat-job-executor--cancel-launch-wait (executor id)
  "Retire the connection wait for queued run ID in EXECUTOR."
  (let ((waits (pichat-job-executor-launch-waits executor)))
    (when-let* ((cancel (gethash id waits)))
      (remhash id waits)
      (funcall cancel))))

(defun pichat-job-executor--launch-wait-p (executor run)
  "Return non-nil if RUN's target is busy and arrange to retry in EXECUTOR."
  (unless (pichat-job-conversation-p run)
    (let* ((id (plist-get run :id))
           (data (plist-get (plist-get (plist-get run :spec) :configuration)
                            :transport))
           ;; Invalid captures still go through normal startup failure handling.
           (transport (and data (ignore-errors (pichat-job-launch--untransport data))))
           (waits (pichat-job-executor-launch-waits executor)))
      (if (pichat-transport-busy-p transport)
          (or (gethash id waits)
              (puthash id (pichat-transport-defer
                           transport (lambda ()
                                       (remhash id waits)
                                       (pichat-job-executor-pump executor)))
                       waits))
        (pichat-job-executor--cancel-launch-wait executor id)
        nil))))

(defun pichat-job-executor-pump (executor)
  "Dispatch eligible queued work from EXECUTOR through the shared admission path."
  (unless (pichat-job-executor-pumping executor)
    (setf (pichat-job-executor-pumping executor) t)
    (unwind-protect
        (let ((progress t))
          ;; Synchronous transport setup may process a completion while a pump
          ;; is already active.  Revisit earlier waits after any dispatch so
          ;; the suppressed nested pump cannot leave eligible work stranded.
          (while progress
            (setq progress nil)
            (seq-doseq (run (pichat-job-records (pichat-job-executor-store executor) 'runs))
              (when (equal (plist-get run :state) "queued")
                ;; A busy/invalid destination is not polled until it becomes idle,
                ;; even when shared capacity would otherwise delay admission.
                (when (and (pichat-job-conversation-p run)
                           (not (pichat-job-conversation-current-p
                                 (gethash (plist-get run :id) (pichat-job-executor-conversations executor)))))
                  (pichat-job-executor--conversation-invalidated
                   executor (plist-get run :id) nil))
                (let* ((store (pichat-job-executor-store executor))
                       (id (plist-get run :id))
                       (admission (pichat-job-admission store id pichat-jobs-max-concurrency)))
                  (when (and (eq (plist-get admission :ready) t)
                             (not (pichat-job-executor--launch-wait-p executor run)))
                    (setq progress t)
                    (cond
                     ((pichat-job-conversation-p run)
                      (pichat-job-executor--conversation-start
                       executor (pichat-job-claim store id pichat-jobs-max-concurrency)))
                     ;; Recheck and claim with nothing in between: a run never
                     ;; starts in another workspace than the one it waited for.
                     ;; A work run on a task also asks its task adapter.
                     ((when-let* ((reason (or (pichat-job-launch-project-error (plist-get run :spec))
                                              (and (plist-get run :workspace)
                                                   (pichat-job-workspace-recheck store id))
                                              (pichat-job-task-recheck run))))
                        (pichat-job-refuse-queued store id reason pichat-jobs-queue-limit)
                        (pichat-job-executor-notify-changed executor)
                        t))
                     (t (pichat-job-executor--start
                         executor (pichat-job-claim store id pichat-jobs-max-concurrency))))))))))
      (setf (pichat-job-executor-pumping executor) nil))))

(defun pichat-job-executor-submit (executor spec &optional job-id repeat-of continue-of guidance capture accepted)
  "Persist manual SPEC or saved JOB-ID in EXECUTOR before dispatching it.
CONTINUE-OF, GUIDANCE and CAPTURE describe a reviewed background continuation.
Optional ACCEPTED receives the durable run ID before refresh or dispatch, so a
composer can retire its submission even if a later presentation/pump step fails.
Return the new run ID without selecting its runtime or displaying a chat."
  (pichat-job-executor-submit-options
   executor (list :spec spec :job-id job-id :repeat-of repeat-of
                  :continue-of continue-of :guidance guidance :capture capture)
   accepted))

(defun pichat-job-executor--task-options (store options)
  "Return OPTIONS for STORE with the task of a work run on a task.
A saved job that a task adapter names (see `pichat-job-task-define')
checks its task with the adapter on every start, also for Repeat and
Continue work, using the run input.  Callers never supply the task."
  (when (plist-get options :task)
    (user-error "A run's task comes from its task adapter"))
  (let* ((origin-id (or (plist-get options :repeat-of) (plist-get options :continue-of)))
         (origin (and origin-id (pichat-job-record store 'runs origin-id)))
         (job-id (or (plist-get options :job-id) (plist-get origin :job-id)))
         (saved (and job-id (seq-find (lambda (job) (equal job-id (plist-get job :id)))
                                      (pichat-job-records store 'jobs))))
         (project (if origin (plist-get (plist-get origin :spec) :project)
                    (plist-get options :project)))
         (job (and saved (pichat-job-bind saved project))))
    (when-let* ((caller (plist-get options :requested-by))
                (parent (pichat-job-record store 'runs caller))
                (binding (plist-get (plist-get parent :spec) :project)))
      (unless (equal project binding)
        (user-error "Start a job in the originating project")))
    (when (and job (pichat-job-task-adapter job "work"))
      (let* ((after-id (plist-get (plist-get job :spec) :after-job-id))
             (after (and after-id (pichat-job-record store 'jobs after-id))))
        (pichat-job-task-validate job after)
        (when (and project after)
          (pichat-job-launch-prepare (plist-get (pichat-job-bind after project) :spec)))))
    (when (and job project) (pichat-job-launch-prepare (plist-get job :spec)))
    (if (and job (pichat-job-task-adapter job "work")
             (not (equal (plist-get (plist-get origin :task) :role) "after-run")))
        (append (list :task (pichat-job-resolve-task
                             store job (or (plist-get options :input) (plist-get origin :input))
                             origin (plist-get options :requested-by)
                             (plist-get options :settled)))
                options)
      options)))

(defun pichat-job-executor-submit-options (executor options &optional accepted guard)
  "Persist OPTIONS before admission in EXECUTOR; notify ACCEPTED after commit.
A run on a task gets its task from its adapter first; another unfinished
run on the task signals `pichat-job-duplicate' (see
`pichat-job-enqueue-options').  GUARD may refuse the resolved options
right before enqueue, after any adapter calls."
  (let* ((store (pichat-job-executor-store executor))
         (resolved (pichat-job-executor--task-options store options))
         (_ (when guard (funcall guard resolved)))
         (id (pichat-job-enqueue-options
              store (plist-put (copy-sequence resolved) :queue-limit pichat-jobs-queue-limit))))
    (when accepted (funcall accepted id))
    (pichat-job-executor-notify-changed executor)
    (pichat-job-executor-pump executor)
    id))

(defun pichat-job-executor-dispatch-deferred (executor id)
  "Queue the deferred after-run job of finished run ID in EXECUTOR.
See `pichat-job-dispatch-deferred'.  Return the new run's ID."
  (let ((successor (pichat-job-dispatch-deferred (pichat-job-executor-store executor) id
                                                 pichat-jobs-queue-limit)))
    (pichat-job-executor-notify-changed executor)
    (pichat-job-executor-pump executor)
    successor))

(defun pichat-job-executor-delete-run (executor id)
  "Delete finished run ID from EXECUTOR without dispatching any work."
  (pichat-job-run-delete (pichat-job-executor-store executor) id)
  (when-let* ((execution (gethash id (pichat-job-executor-contexts executor))))
    (pichat-job-executor--retire execution)
    (remhash id (pichat-job-executor-contexts executor)))
  (pichat-job-executor-notify-changed executor))

(defun pichat-job-executor-delete-chain (executor id expected)
  "Delete the finished run chain of ID, confirmed as EXPECTED, from EXECUTOR.
Retire the members' executions only after the store commits."
  (dolist (member (pichat-job-chain-delete (pichat-job-executor-store executor) id expected))
    (when-let* ((execution (gethash member (pichat-job-executor-contexts executor))))
      (pichat-job-executor--retire execution)
      (remhash member (pichat-job-executor-contexts executor))))
  (pichat-job-executor-notify-changed executor))

(defun pichat-job-executor-delete-runs (executor ids)
  "Delete finished runs IDS from EXECUTOR in one store transaction; return IDS.
Retire the runs' executions only after the store commits."
  (let ((deleted (pichat-job-runs-delete (pichat-job-executor-store executor) ids)))
    (dolist (member deleted)
      (when-let* ((execution (gethash member (pichat-job-executor-contexts executor))))
        (pichat-job-executor--retire execution)
        (remhash member (pichat-job-executor-contexts executor))))
    (pichat-job-executor-notify-changed executor)
    deleted))

(defun pichat-job-executor-cancel (executor id)
  "Request cancellation of exact ID owned by EXECUTOR; never equate ack with exit."
  (let* ((run (pichat-job-record (pichat-job-executor-store executor) 'runs id))
         (execution (gethash id (pichat-job-executor-contexts executor))))
    (cond
     ((member (plist-get run :state) '("scheduled" "queued"))
      (pichat-job-cancel-queued (pichat-job-executor-store executor) id pichat-jobs-queue-limit)
      (pichat-job-executor--cancel-launch-wait executor id)
      (pichat-job-executor--conversation-forget executor id)
      (pichat-job-executor-schedule-refresh executor)
      (pichat-job-executor-notify-changed executor)
      (pichat-job-executor-pump executor))
     ((and execution (pichat-job-execution-cleanup execution)
           (pichat-job-executor--owned-p execution))
      (user-error "Completion captured. Runtime cleanup is in progress"))
     ((and execution (pichat-job-executor--owned-p execution))
      (when (and (pichat-job-execution-borrowed execution)
                 (not (pichat-job-executor--source-p execution)))
        (user-error "Captured conversation changed. Abort will not target another source"))
      (cond
       ((not (pichat-job-execution-session execution))
        (pichat-job-executor--advance execution "finished"
                                      '(:result "cancelled" :safe-to-release t
                                        :reason "Cancelled before runtime startup")))
       ((not (pichat-job-execution-submitted execution))
        (pichat-job-executor--stop-before-prompt execution "cancelled" "Cancelled before prompt"))
       (t
        (setf (pichat-job-execution-cancelling execution) t)
        (pichat-job-executor--deadline execution "Cancellation did not establish settled execution")
        (pichat-job-executor--call execution "abort" nil (lambda (_ack) nil))
        (pichat-job-executor-notify-changed executor))))
     (t (user-error "This run is not cancellable. Inspect its recorded state")))))

(defun pichat-job-executor-session-run (executor session)
  "Return the ID of EXECUTOR's job run now executing in SESSION, or nil.
Retired executions (finished or uncertain runs) do not count."
  (when session
    (catch 'found
      (maphash (lambda (id execution)
                 (when (and (eq session (pichat-job-execution-session execution))
                            (not (pichat-job-execution-retired execution)))
                   (throw 'found id)))
               (pichat-job-executor-contexts executor))
      nil)))

(defun pichat-job-executor-run-session (executor run)
  "Return the retained runtime session that executed RUN for EXECUTOR, or nil.
Runtime IDs restart with each Emacs session, so a recorded ID alone may name
an unrelated runtime.  The session must still be the run's execution session
or still be bound to the run's recorded session file."
  (when-let* ((session (pichat-session-by-runtime-id (plist-get run :runtime-id))))
    (let ((execution (gethash (plist-get run :id) (pichat-job-executor-contexts executor)))
          (file (plist-get run :session-file)))
      (and (or (and execution (eq session (pichat-job-execution-session execution)))
               (and file (equal file (pichat-session-session-file session))))
           session))))

(defun pichat-job-executor-session-last-run (executor session)
  "Return the ID of EXECUTOR's latest job run executed in retained SESSION, or nil.
A run executing in SESSION comes first; otherwise the most recently created
run for which `pichat-job-executor-run-session' returns SESSION."
  (when session
    (or (pichat-job-executor-session-run executor session)
        (let ((runtime (pichat-session-runtime-id session))
              latest)
          (mapc (lambda (run)
                  (when (and (equal runtime (plist-get run :runtime-id))
                             (or (null latest)
                                 (string< (plist-get latest :created-at)
                                          (plist-get run :created-at)))
                             (eq session (pichat-job-executor-run-session executor run)))
                    (setq latest run)))
                (pichat-job-records (pichat-job-executor-store executor) 'runs))
          (plist-get latest :id)))))

(defun pichat-job-executor-recheck-exit (executor id callback)
  "Recheck whether the SSH runtime for uncertain job run ID in EXECUTOR exited.
Call CALLBACK with (SUCCESS REASON).  Do not release the slot: runtime
exit does not establish that its tool processes have stopped."
  (let* ((execution (gethash id (pichat-job-executor-contexts executor)))
         (session (and execution (pichat-job-execution-session execution)))
         (process (and execution (pichat-job-execution-process execution))))
    (unless (and session (equal (plist-get (pichat-job-executor--run execution) :state) "uncertain")
                 (eq (pichat-transport-kind (pichat-session-transport session)) 'ssh)
                 (pichat-process-lifetime-supported-p process))
      (user-error "No retained verified SSH lifetime is available for this run"))
    (pichat-process-lifetime-watch
     (pichat-session-transport session) (pichat-session-runtime-cwd session)
     process pichat-jobs-control-timeout nil #'ignore
     (lambda (success reason)
       (when success (pichat-process-lifetime-confirm process)
             (pichat-process-lifetime-cleanup process))
       (funcall callback success reason)))))

(defun pichat-job-executor-resolve (executor id acknowledgement)
  "Release uncertain job run ID's slot in EXECUTOR after inspection.
ACKNOWLEDGEMENT is the user's inspection note.  This does not stop or
resume remote work or confirm that it has stopped."
  (unless (equal (plist-get (pichat-job-record (pichat-job-executor-store executor)
                                               'runs id) :state) "uncertain")
    (user-error "Only uncertain executions can be manually resolved"))
  (when-let* ((execution (gethash id (pichat-job-executor-contexts executor))))
    (pichat-job-executor--retire execution))
  (pichat-job-resolve-uncertain (pichat-job-executor-store executor) id acknowledgement)
  (when-let* ((execution (gethash id (pichat-job-executor-contexts executor))))
    (pichat-job-executor--retire execution t))
  (pichat-job-executor-notify-changed executor)
  (pichat-job-executor-pump executor))

(provide 'pichat-job-executor)
;;; pichat-job-executor.el ends here
