;;; pichat-job-task.el --- Task adapters for saved jobs -*- lexical-binding: t; -*-

;;; Commentary:

;; A task adapter lets each run of a saved job work on one task that the
;; adapter knows, in a jj workspace that the adapter names, while the run
;; itself keeps the job's own directory.  For example, a plan adapter in
;; the user's configuration turns "plan: my-plan; scope: Phase 2" into the
;; plan's dedicated workspace.  Jobs stores only what the adapter returns:
;; an opaque task key, a short label, string data for the recheck before
;; the run starts, and the workspace the run reserves.  Nothing here knows
;; about plans.
;;
;; Adapters are configured by authored job ID (the "id" of a job file), so
;; a job definition needs no change.  An adapter names the jobs whose runs
;; start work on a task and the after-run jobs that continue it (for
;; example a reviewer); see `pichat-job-task-define'.
;;
;; This module is a pure registry and calls adapter functions only when
;; asked; job records and admission live in `pichat-job-core'.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)

(defconst pichat-job-task-roles '("work" "after-run")
  "Roles of a run on a task.
\"work\" runs change the task's workspace, one at a time.  \"after-run\"
runs are after-run jobs of a work run that continue its task, for
example a review; they keep the workspace reserved for their run chain.")

(defconst pichat-job-task-label-max-length 60
  "Maximum characters of a task label.")

(defconst pichat-job-task-key-max-length 1000
  "Maximum characters of a task key.")

(defvar pichat-job-task-adapters nil
  "Task adapters, a list of (NAME . PROPERTIES).
Define them with `pichat-job-task-define'.")

(defun pichat-job-task--fail (format-string &rest arguments)
  "Signal a user error using FORMAT-STRING and ARGUMENTS."
  (signal 'user-error (list (apply #'format format-string arguments))))

(defun pichat-job-task-text-p (value &optional limit)
  "Return non-nil if VALUE is one nonblank line of at most LIMIT characters."
  (and (stringp value) (not (string-blank-p value))
       (or (null limit) (<= (length value) limit))
       (not (string-match-p "[\n\r\0]" value))))

(defun pichat-job-task-define (name &rest properties)
  "Define task adapter NAME with PROPERTIES, replacing an earlier definition.
NAME is a short string.  PROPERTIES:

:jobs       authored job IDs (the \"id\" of job files, in any project)
            whose runs need a task.
:after-run  authored job IDs of after-run jobs that continue the task of
            the run that started them.  Other after-run jobs of those
            runs get no task and reserve nothing.
:resolve    function called with the job's DIRECTORY and the run INPUT.
            It checks the task with its own source of truth and returns
            a plist: :key (stable identity of the task; two unfinished
            runs with one key are duplicates), :workspace (root of the
            jj workspace the run changes, in the job's repository),
            :label (short name for lists) and :data (a plist of keyword
            and string pairs kept with the run).  It signals `user-error'
            with the next safe action when the task cannot start.  It may
            prepare the task (for example create its workspace) but must
            not claim or start anything.
:lookup     if non-nil, :resolve also receives LOOKUP.  Call it with
            the task key before preparing a workspace.  It signals a
            duplicate or returns the review requesting corrections, the
            run being retried, or nil for new work.
:recheck    function called with DIRECTORY and the run's :data right
            before a queued work run starts.  It returns nil when the
            run may start, else why not; the run then fails unstarted.
:validate   optional function called with the worker and its saved after-run
            job before resolution.  Signal if the pair cannot handle tasks.
:read       optional function called with DIRECTORY that asks the user
            for the task and returns the run input, used by Run job."
  (unless (pichat-job-task-text-p name 40)
    (error "Task adapter name must be one short line"))
  (dolist (key '(:jobs :after-run))
    (unless (and (listp (plist-get properties key))
                 (seq-every-p (lambda (id) (pichat-job-task-text-p id 200))
                              (plist-get properties key)))
      (error "Task adapter %s: %s must be a list of job IDs" name key)))
  (unless (plist-get properties :jobs)
    (error "Task adapter %s names no jobs" name))
  (dolist (key '(:resolve :recheck))
    (unless (functionp (plist-get properties key))
      (error "Task adapter %s needs a %s function" name key)))
  (when-let* ((read (plist-get properties :read)))
    (unless (functionp read) (error "Task adapter %s: :read must be a function" name)))
  (setf (alist-get name pichat-job-task-adapters nil nil #'equal)
        (copy-sequence properties))
  name)

(defun pichat-job-task-undefine (name)
  "Remove task adapter NAME."
  (setf (alist-get name pichat-job-task-adapters nil t #'equal) nil))

(defun pichat-job-task--authored-id (job)
  "Return saved JOB's authored ID, or nil for a job saved in Jobs."
  (let ((identity (plist-get (plist-get job :source) :identity)))
    (and (vectorp identity) (= (length identity) 3) (aref identity 2))))

(defun pichat-job-task-adapter (job role)
  "Return the name of the task adapter for saved JOB in ROLE, or nil.
ROLE is \"work\" (JOB is in the adapter's :jobs) or \"after-run\" (in
its :after-run)."
  (when-let* ((id (pichat-job-task--authored-id job)))
    (car (seq-find (lambda (entry)
                     (member id (plist-get (cdr entry)
                                           (if (equal role "work") :jobs :after-run))))
                   pichat-job-task-adapters))))

(defun pichat-job-task--properties (name)
  "Return the properties of task adapter NAME, or signal that it is missing."
  (or (cdr (assoc name pichat-job-task-adapters))
      (pichat-job-task--fail "Task adapter %s is not configured. Check your PiChat setup" name)))

(defun pichat-job-task-validate (job after)
  "Check JOB and AFTER before the adapter can create a workspace."
  (when-let* ((name (pichat-job-task-adapter job "work"))
              (check (plist-get (pichat-job-task--properties name) :validate)))
    (funcall check job after)))

(defun pichat-job-task-data-p (data)
  "Return non-nil if DATA is a small plist of keywords and one-line strings."
  (and (listp data) (cl-evenp (length data)) (<= (length data) 32)
       (cl-loop for (key value) on data by #'cddr
                always (and (keywordp key) (pichat-job-task-text-p value 2000)))))

(defun pichat-job-task-resolve (job input &optional lookup)
  "Return the task of a work run of saved JOB with INPUT, or signal why not.
The value is (:adapter NAME :key KEY :workspace ROOT :label LABEL :data
DATA), checked for shape; the caller verifies the workspace.
LOOKUP checks the key against the store for adapters requesting it."
  (let* ((name (or (pichat-job-task-adapter job "work")
                   (pichat-job-task--fail "This job has no task adapter")))
         (directory (plist-get (plist-get job :spec) :directory))
         (adapter (pichat-job-task--properties name))
         (task (apply (plist-get adapter :resolve) directory input
                      (and (plist-get adapter :lookup) (list lookup)))))
    (unless (and (listp task)
                 (pichat-job-task-text-p (plist-get task :key)
                                          pichat-job-task-key-max-length)
                 (pichat-job-task-text-p (plist-get task :workspace))
                 (file-name-absolute-p (plist-get task :workspace))
                 (pichat-job-task-text-p (plist-get task :label)
                                          pichat-job-task-label-max-length)
                 (pichat-job-task-data-p (plist-get task :data)))
      (pichat-job-task--fail "Task adapter %s returned an invalid task" name))
    (list :adapter name :key (plist-get task :key)
          :workspace (file-name-as-directory (expand-file-name (plist-get task :workspace)))
          :label (plist-get task :label) :data (copy-tree (plist-get task :data)))))

(defun pichat-job-task-recheck (run)
  "Return why queued work RUN can no longer start on its task, or nil.
Only work runs are rechecked; an after-run run reports on its task
whatever its state.  Adapter errors are reasons, not signals."
  (let ((task (plist-get run :task)))
    (when (equal (plist-get task :role) "work")
      (condition-case err
          (let ((reason (funcall (plist-get (pichat-job-task--properties
                                              (plist-get task :adapter))
                                             :recheck)
                                 (plist-get (plist-get run :spec) :directory)
                                 (plist-get task :data))))
            (when reason
              (if (stringp reason) reason "Task changed after the run was queued")))
        (error (format "Task check failed: %s" (error-message-string err)))))))

(defun pichat-job-task-read (job)
  "Ask for the task of a work run of saved JOB; return the run input, or nil.
Nil means the adapter has no reader; ask for plain input instead."
  (when-let* ((name (pichat-job-task-adapter job "work"))
              (read (plist-get (pichat-job-task--properties name) :read)))
    (funcall read (plist-get (plist-get job :spec) :directory))))

(provide 'pichat-job-task)
;;; pichat-job-task.el ends here
