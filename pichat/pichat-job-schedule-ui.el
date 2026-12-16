;;; pichat-job-schedule-ui.el --- Saved-job timing controls -*- lexical-binding: t; -*-

;;; Commentary:
;; One compact timing Transient, reached from saved-job Actions.
;; Picks stage privately; Save changes timing only, Enable authorizes submission.

;;; Code:
(require 'pichat-job-executor)
(require 'transient)
(require 'pichat-transient)
(require 'org)
(require 'subr-x)
(defvar org-time-was-given)
(defvar org-end-time-was-given)
(declare-function pichat-jobs--display "pichat-jobs")
(defvar-local pichat-job-schedule-ui--scope nil)

(cl-defstruct (pichat-job-schedule-ui--draft
               (:constructor pichat-job-schedule-ui--make-draft))
  target rule)

(defun pichat-job-schedule-ui--read-draft ()
  "Return the timing draft or ask the user to open one."
  (pichat-transient-check-target
   (pichat-transient-draft 'pichat-job-schedule-menu)
   "Schedule editor closed. Reopen it from job details"))

(defun pichat-job-schedule-ui-time (instant)
  "Format INSTANT explicitly in the Emacs host's local timezone."
  (format-time-string "%Y-%m-%d %H:%M %Z (%z)" (seconds-to-time instant)))

(defun pichat-job-schedule-ui-rule-label (rule)
  "Return compact human-readable timing for RULE."
  (if (equal (plist-get rule :kind) "once") "Once"
    (let* ((seconds (plist-get rule :seconds))
           (unit (cond ((zerop (% seconds 86400)) '(86400 . "day"))
                       ((zerop (% seconds 3600)) '(3600 . "hour"))
                       ((zerop (% seconds 60)) '(60 . "minute"))
                       (t '(1 . "second"))))
           (count (/ seconds (car unit))))
      (format "Every %s %s%s" count (cdr unit) (if (= count 1) "" "s")))))

(defun pichat-job-schedule-ui-status (schedule)
  "Return compact SCHEDULE status, distinct from any worker outcome."
  (if (not schedule) "None"
    (concat
     (pichat-job-schedule-ui-rule-label (plist-get schedule :rule)) " · "
     (cond ((eq (plist-get schedule :enabled) t) "Enabled")
           ((equal (plist-get (plist-get schedule :rule) :kind) "interval") "Disabled")
           (t (pcase (plist-get (plist-get schedule :last) :state)
                ("missed" "Missed") ("skipped" "Not submitted")
                ("submitted" "Dispatched") (_ "Disabled")))))))

(defun pichat-job-schedule-ui--current (scope)
  "Return the current definition only while SCOPE owns its unchanged origin."
  (let ((origin (plist-get scope :origin)))
    (pichat-transient-check-target
     (and (buffer-live-p origin) (not (plist-get scope :closed))
          (eq scope (buffer-local-value 'pichat-job-schedule-ui--scope origin)))
     "Schedule editor closed. Reopen it from job details")
    (let ((job (condition-case nil
                   (pichat-job-record
                    (pichat-job-executor-store (plist-get scope :owner))
                    'jobs (plist-get scope :id))
                 (pichat-job-error nil))))
      (pichat-transient-check-target
       (and (equal job (plist-get scope :original)) job)
       (if job "Job changed. Reopen Schedule" "Job deleted. Reopen Jobs")))))

(defun pichat-job-schedule-ui--show (draft)
  "Redisplay the staged editor for valid DRAFT."
  (let ((target (pichat-job-schedule-ui--draft-target draft)))
    (pichat-job-schedule-ui--current target)
    (with-current-buffer (plist-get target :origin)
      (transient-setup 'pichat-job-schedule-menu nil nil :scope target :draft draft))))

(defun pichat-job-schedule-ui-open (owner id)
  "Stage timing for saved ID in OWNER without enabling or submitting it."
  (let* ((job (pichat-job-record (pichat-job-executor-store owner) 'jobs id))
         (rule (plist-get (plist-get job :schedule) :rule)))
    (setq pichat-job-schedule-ui--scope
          (list :origin (current-buffer) :owner owner :id id :original job :closed nil))
    (pichat-job-schedule-ui--show
     (pichat-job-schedule-ui--make-draft
      :target pichat-job-schedule-ui--scope
      :rule (copy-tree (or rule (list :kind "once" :start
                                     (* 60 (1+ (floor (float-time) 60))))))))))

(defun pichat-job-schedule-ui--local-candidates (text)
  "Return local instants matching exact YYYY-MM-DD HH:MM TEXT.
Reject nonexistent dates/times.  Preserve both DST-fold choices."
  (unless (string-match
           "\\`\\([0-9]\\{4\\}\\)-\\([0-9]\\{2\\}\\)-\\([0-9]\\{2\\}\\) \\([0-9]\\{2\\}\\):\\([0-9]\\{2\\}\\)\\'" text)
    (user-error "Use YYYY-MM-DD HH:MM in the displayed local timezone"))
  (let ((year (string-to-number (match-string 1 text)))
        (month (string-to-number (match-string 2 text)))
        (day (string-to-number (match-string 3 text)))
        (hour (string-to-number (match-string 4 text)))
        (minute (string-to-number (match-string 5 text))) candidates)
    (dolist (dst '(nil t))
      (let ((time (encode-time (list 0 minute hour day month year nil dst nil))))
        (when (equal text (format-time-string "%Y-%m-%d %H:%M" time))
          (cl-pushnew (float-time time) candidates :test #'=))))
    (or (sort candidates #'<) (user-error "That local date/time does not exist"))))

(defun pichat-job-schedule-ui-read-time (&optional instant)
  "Pick a local date/time with Org's calendar and short date input.
INSTANT supplies the default; otherwise suggest about five minutes ahead.
Accept a time such as 15:30 or Org relative input such as +1d 09:00.
Repeated DST times require an explicit offset choice; nonexistent local
times are rejected.  Returning a time stages it, never schedules work."
  (let* ((default (seconds-to-time
                   (or instant (* 60 (ceiling (+ (float-time) 300) 60)))))
         (org-overriding-default-time nil)
         (org-read-date-final-answer nil)
         (org-time-was-given nil)
         (org-end-time-was-given nil)
         (_ (org-read-date t nil nil
                           (format "Local time (%s)" (format-time-string "%Z (%z)"))
                           default))
         ;; Org's returned timestamp has already normalized invalid dates and
         ;; DST gaps.  Validate the requested wall time, not that round-trip.
         (decoded (org-read-date-analyze org-read-date-final-answer default (decode-time default)))
         (text (format "%04d-%02d-%02d %02d:%02d"
                       (nth 5 decoded) (nth 4 decoded) (nth 3 decoded)
                       (nth 2 decoded) (nth 1 decoded)))
         (candidates (pichat-job-schedule-ui--local-candidates text)))
    (when org-end-time-was-given (user-error "Choose a single time, not a range"))
    (if (= (length candidates) 1) (car candidates)
      (let* ((choices (mapcar (lambda (time) (cons (pichat-job-schedule-ui-time time) time)) candidates))
             (choice (completing-read "Repeated local time (choose offset): " choices nil t)))
        (cdr (assoc choice choices))))))

(defun pichat-job-schedule-ui--edit (draft field)
  "Edit FIELD in timing DRAFT, never the saved definition."
  (let* ((scope (pichat-job-schedule-ui--draft-target draft))
         (_ (pichat-job-schedule-ui--current scope))
         (rule (copy-tree (pichat-job-schedule-ui--draft-rule draft))))
    (condition-case err
        (progn
          (pcase field
            ('kind
             (let ((kind (completing-read "Timing: " '("Once" "Every") nil t))
                   (seconds (plist-get rule :seconds)))
               (setq rule (list :kind (if (equal kind "Once") "once" "interval")
                                :start (or (plist-get rule :start)
                                           (* 60 (1+ (floor (float-time) 60))))))
               (when (equal kind "Every")
                 (setq rule (plist-put rule :seconds (or seconds 3600))))))
            ('start
             (unless rule (user-error "Choose Timing first"))
             (setf (plist-get rule :start) (pichat-job-schedule-ui-read-time (plist-get rule :start))))
            ('interval
             (unless (equal (plist-get rule :kind) "interval") (user-error "Choose Every first"))
             (let* ((unit (completing-read "Interval unit (elapsed): " '("minutes" "hours" "days") nil t))
                    (count (read-number (concat "Every how many " unit "? ") 1)))
               (unless (and (integerp count) (> count 0)) (user-error "Choose a positive whole number"))
               (setf (plist-get rule :seconds)
                     (* count (pcase unit ("minutes" 60) ("hours" 3600) (_ 86400))))))
            ('remove (setq rule nil)))
          ;; The minibuffer may have processed timers or definition edits.
          (pichat-job-schedule-ui--current scope)
          (setf (pichat-job-schedule-ui--draft-rule draft) rule)
          (pichat-job-schedule-ui--show draft))
      ((error quit)
       (when (and (buffer-live-p (plist-get scope :origin)) (not (plist-get scope :closed)))
         (ignore-errors (pichat-job-schedule-ui--show draft)))
       (signal (car err) (cdr err))))))

(defun pichat-job-schedule-ui--description (field)
  "Describe staged timing FIELD inline."
  (let ((rule (pichat-job-schedule-ui--draft-rule (pichat-job-schedule-ui--read-draft))))
    (pcase field
      ('kind (concat "Timing: " (if rule (pichat-job-schedule-ui-rule-label rule) "Remove schedule")))
      ('start (concat (if (equal (plist-get rule :kind) "once") "When: " "Start: ")
                      (if rule (pichat-job-schedule-ui-time (plist-get rule :start)) "—")))
      ('interval (if (equal (plist-get rule :kind) "interval")
                     (concat "Interval: " (pichat-job-schedule-ui-rule-label rule))
                   "Interval (choose Every)")))))

(transient-define-suffix pichat-job-schedule-kind (draft)
  "Choose Once or Every for timing DRAFT."
  (interactive (list (pichat-job-schedule-ui--read-draft)))
  (pichat-job-schedule-ui--edit draft 'kind))
(transient-define-suffix pichat-job-schedule-start (draft)
  "Pick the local date/time of DRAFT with Org's calendar.
Enter a time such as 15:30, or +1d 09:00 for tomorrow morning.
The current selection is the default.  This stages timing only."
  (interactive (list (pichat-job-schedule-ui--read-draft)))
  (pichat-job-schedule-ui--edit draft 'start))
(transient-define-suffix pichat-job-schedule-interval (draft)
  "Set an elapsed interval in timing DRAFT."
  (interactive (list (pichat-job-schedule-ui--read-draft)))
  (pichat-job-schedule-ui--edit draft 'interval))
(transient-define-suffix pichat-job-schedule-remove (draft)
  "Stage schedule removal in timing DRAFT."
  (interactive (list (pichat-job-schedule-ui--read-draft)))
  (pichat-job-schedule-ui--edit draft 'remove))
(transient-define-suffix pichat-job-schedule-cancel (draft)
  "Close timing DRAFT without saving."
  (interactive (list (pichat-job-schedule-ui--read-draft)))
  (let ((target (pichat-job-schedule-ui--draft-target draft)))
    (setf (plist-get target :closed) t)))
(transient-define-suffix pichat-job-schedule-apply (draft)
  "Save DRAFT without enabling the schedule or running the job."
  (interactive (list (pichat-job-schedule-ui--read-draft)))
  (let* ((scope (pichat-job-schedule-ui--draft-target draft))
         (job (pichat-job-schedule-ui--current scope))
         (rule (pichat-job-schedule-ui--draft-rule draft)))
    (unless (equal rule (plist-get (plist-get job :schedule) :rule))
      (when (and rule (equal (plist-get rule :kind) "once")
                 (<= (plist-get rule :start) (float-time)))
        (user-error "Choose a future time for this one-shot"))
      (let ((project (when (and rule (plist-get (plist-get (plist-get job :spec) :configuration) :portable))
                       (pichat-job-project (project-prompt-project-dir)))))
        (pichat-job-schedule-ui--current scope)
        (pichat-job-executor-schedule-change (plist-get scope :owner) (plist-get scope :id) rule project)))
    (setf (plist-get scope :closed) t)))

(defun pichat-job-schedule-ui--heading ()
  "Name the job whose schedule is being edited."
  (let* ((job (plist-get (transient-scope) :original))
         (title (pichat-jobs--display (plist-get (plist-get job :spec) :title))))
    (pichat-transient-fill (concat "Schedule · " title))))

(transient-define-prefix pichat-job-schedule-menu ()
  "Edit when a saved job is scheduled to run."
  :class pichat-transient-draft-prefix
  [[:description pichat-job-schedule-ui--heading
    ("k" pichat-job-schedule-kind :description (lambda () (pichat-job-schedule-ui--description 'kind)))
    ("s" pichat-job-schedule-start :description (lambda () (pichat-job-schedule-ui--description 'start)))
    ("i" pichat-job-schedule-interval :description (lambda () (pichat-job-schedule-ui--description 'interval)))]]
  [["Action"
    ("RET" "Save disabled" pichat-job-schedule-apply)]
   ["More" ("d" "Remove schedule (staged)" pichat-job-schedule-remove)]])

(defun pichat-job-schedule-ui--enable (owner id expected)
  "Ask to enable the schedule for saved job ID in OWNER.
EXPECTED is the reviewed job definition; refuse if it has changed."
  (let* ((schedule (plist-get expected :schedule))
         (rule (plist-get schedule :rule))
         (next (or (pichat-job-schedule-next rule (float-time))
                   (user-error "Time has passed. Reschedule this one-shot"))))
    ;; Pure preparation checks captured configuration; do not launch or discover.
    (pichat-job-launch-prepare
     (plist-get (pichat-job-bind expected (plist-get schedule :project)) :spec))
    (when (yes-or-no-p
           (format "Enable%s, next %s? "
                   (if-let* ((root (plist-get (plist-get schedule :project) :root)))
                       (concat " in " root) "") (pichat-job-schedule-ui-time next)))
      (unless (equal expected (pichat-job-record (pichat-job-executor-store owner) 'jobs id))
        (user-error "Job changed. Review its schedule again"))
      (pichat-job-executor-schedule-enable owner id t))))

(defun pichat-job-schedule-ui-missed-p (schedule)
  "Return non-nil if SCHEDULE is a disabled, missed or skipped one-shot."
  (and (not (eq (plist-get schedule :enabled) t))
       (equal (plist-get (plist-get schedule :rule) :kind) "once")
       (member (plist-get (plist-get schedule :last) :state) '("missed" "skipped"))))

(defun pichat-job-schedule-ui-insert (owner job &optional details)
  "Insert JOB timing in OWNER, or occurrence history when DETAILS is non-nil.
Commands live in Actions; disabled timing never advertises an authorized
next run."
  (let* ((schedule (plist-get job :schedule))
         (last (plist-get schedule :last)))
    (if details
        (when schedule
          (let ((rule (plist-get schedule :rule)))
            (insert (if (equal (plist-get rule :kind) "once") "When: " "First run: ")
                    (pichat-job-schedule-ui-time (plist-get rule :start)) "\n"))
          (when last
            ;; Actions' Navigate group opens the occurrence's run.
            (insert (format "Last occurrence: %s at %s%s\n"
                            (capitalize (plist-get last :state))
                            (pichat-job-schedule-ui-time (plist-get last :due))
                            (if (plist-get last :reason) (concat " — " (plist-get last :reason)) "")))))
      (insert "Schedule: " (pichat-job-schedule-ui-status schedule) "\n")
      (when (eq (plist-get schedule :enabled) t)
        (when-let* ((next (plist-get schedule :next)))
          (insert "Next: " (pichat-job-schedule-ui-time next) "\n")))
      (when (and (pichat-job-schedule-ui-missed-p schedule) (plist-get last :reason))
        (insert (plist-get last :reason) "\n"))
      (when-let* ((error (pichat-job-executor-schedule-error owner)))
        (insert error "\n")))))

(provide 'pichat-job-schedule-ui)
;;; pichat-job-schedule-ui.el ends here
