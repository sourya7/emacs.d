;;; pichat-job-import.el --- Reviewed authored job import -*- lexical-binding: t; -*-

;;; Commentary:
;; Explicit preparation and commit against a caller-supplied owning store.
;; No executor initialization, reconciliation, timer ownership or UI policy.
;; Preparation captures settings without registering/spawning Pi; commit saves
;; without submitting work.

;;; Code:
(require 'pichat-job-definition)
(require 'pichat-job-launch)

(cl-defstruct (pichat-job-import-review (:constructor pichat-job-import--review))
  "Prepared import.  Treat as immutable; commit rejects stale store/source data."
  store baseline bytes record job-id previous spec source action diverged
  after-job warnings)

(defun pichat-job-import--current (record)
  "Reread RECORD's exact scope/file and reject changed or conflicting data."
  (let* ((scope (plist-get record :scope))
         (root (plist-get record :root))
         (file (plist-get record :file)))
    (unless (and (member scope '("global" "project")) (stringp root) (stringp file))
      (pichat-job-definition--fail "Invalid source record. Discover definitions again"))
    (let* ((scan (pichat-job-definition-discover
                  (when (equal scope "global") root)
                  (when (equal scope "project") root)))
           (diagnostic (seq-find (lambda (item)
                                   (member (plist-get item :file)
                                           (list file (file-name-directory file) root)))
                                 (plist-get scan :diagnostics)))
           (current (seq-find (lambda (item) (equal (plist-get item :file) file))
                              (plist-get scan :definitions))))
      (unless (equal current record)
        (pichat-job-definition--fail
         "%s: %s" file (if diagnostic (plist-get diagnostic :message)
                        "Source missing, changed or unavailable. Discover and review again")))
      current)))

(defun pichat-job-import--job (store identity)
  "Find the unique saved job in STORE with authored IDENTITY."
  (let ((matches (seq-filter (lambda (job)
                               (equal (plist-get (plist-get job :source) :identity) identity))
                             (pichat-job-records store 'jobs))))
    (when (> (length matches) 1)
      (pichat-job--fail "Conflicting saved source identities. Inspect the store"))
    (car matches)))

(defun pichat-job-import--authored-digest (record)
  "Hash RECORD's semantic fields, normalizing omitted cwd/target defaults.
Optional fields enter only when declared, so older imports keep their digest."
  (let ((data (plist-get record :definition)))
    (pichat-job-data-digest
     (append (cl-loop for key in '(:version :id :title :instructions :model :preset)
                      append (list key (plist-get data key)))
             (list :directory (plist-get record :directory)
                   :target (or (plist-get (plist-get data :target) :name) "local"))
             (cl-loop for key in '(:input :after-job :concurrency :thinking)
                      when (plist-get data key) append (list key (plist-get data key)))))))

(defun pichat-job-import--after-job (store record self)
  "Resolve RECORD's authored after_job to exactly one saved job in STORE.
A project link names the same repository's imported job; a global link names an
imported global job.  Scopes never fall back to one another.  SELF is the saved
job being updated, which cannot follow itself."
  (when-let* ((link (plist-get (plist-get record :definition) :after-job)))
    (let* ((scope (plist-get link :scope)) (id (plist-get link :id))
           (matches (seq-filter
                     (lambda (job)
                       (let ((identity (plist-get (plist-get job :source) :identity)))
                         (and identity (equal (aref identity 0) scope)
                              (equal (aref identity 2) id)
                              (or (and (equal scope "global") (equal (plist-get record :scope) "project"))
                                  (equal (aref identity 1) (plist-get record :root))))))
                     (pichat-job-records store 'jobs))))
      (cond
       ((null matches)
        (pichat-job-definition--fail
         "after_job: no imported %s job with ID %s. Import it first" scope id))
       ((cdr matches)
        (pichat-job-definition--fail
         "after_job: several imported %s jobs have ID %s. Delete the extra ones" scope id))
       ((equal (plist-get (car matches) :id) self)
        (pichat-job-definition--fail "after_job cannot name this job itself"))
       (t (car matches))))))

(defun pichat-job-import--capture (record previous after-job)
  "Capture RECORD through ordinary launch APIs, retaining PREVIOUS add-ons.
The authored AFTER-JOB, when declared, replaces the after-run default; a native
default is kept only while no import has set it."
  (let* ((data (plist-get record :definition))
         (preset-name (plist-get data :preset))
         (target-name (or (plist-get (plist-get data :target) :name) "local"))
         (preset (seq-find (lambda (name) (equal (symbol-name name) preset-name))
                           (pichat-presets-names)))
         (target (if (equal target-name "local") 'local
                   (car (seq-find (lambda (entry) (equal (symbol-name (car entry)) target-name))
                                  pichat-targets)))))
    (unless preset (user-error "Unknown named preset: %s" preset-name))
    (unless target (user-error "Unknown named target: %s (no local fallback)" target-name))
    (let* ((profile (append (list :preset preset :model (plist-get data :model) :target target)
                            (when-let* ((level (plist-get data :thinking)))
                              (list :thinking level))))
           (spec (funcall (if (equal (plist-get record :scope) "global")
                              #'pichat-job-launch-capture-global
                            #'pichat-job-launch-capture)
                          (plist-get data :title) (plist-get data :instructions)
                          (or (plist-get record :directory) (plist-get record :root))
                          profile)))
      (when (plist-member (plist-get previous :spec) :resources)
        (setq spec (plist-put spec :resources (plist-get (plist-get previous :spec) :resources))))
      (cond (after-job (setq spec (plist-put spec :after-job-id (plist-get after-job :id))))
            ((and (plist-get (plist-get previous :spec) :after-job-id)
                  (not (plist-get (plist-get previous :source) :after-job)))
             (setq spec (plist-put spec :after-job-id
                                   (plist-get (plist-get previous :spec) :after-job-id)))))
      (when-let* ((prompt (plist-get data :input)))
        (setq spec (plist-put spec :input prompt)))
      (when-let* ((concurrency (plist-get data :concurrency)))
        (setq spec (pichat-job--validate-spec (plist-put spec :concurrency concurrency))))
      spec)))

(defun pichat-job-import--warnings (after-job &optional spec)
  "Return review warnings about resolved AFTER-JOB and captured SPEC.
A job with one run per workspace whose directory is not a verified jj
workspace yet is saved, but cannot run until it is."
  (append
   (when (plist-get (plist-get after-job :spec) :after-job-id)
     (list "The after-run job has its own after-run job. It is ignored when that job runs as a follow-up"))
   (when (and (plist-get spec :directory) (equal (pichat-job-concurrency spec) "workspace"))
     (condition-case err
         (progn (pichat-job-workspace-identity (plist-get spec :directory)) nil)
       (pichat-job-workspace-error
        (list (concat (cadr err) ". The job cannot run until it is fixed")))
       (file-error (list (error-message-string err)))))))

(defun pichat-job-import-prepare (store record &optional refresh)
  "Prepare importing discovered RECORD into its owning STORE, without saving.
Return an immutable-by-convention review with action create/update/refresh or
unchanged.  Unchanged semantic data does not recapture settings unless REFRESH
is non-nil.  Native divergence is flagged for explicit replacement confirmation.
Never initializes an executor, starts a runtime, enables timing or submits
work."
  (condition-case err
      (progn
        (pichat-job-store-check store)
        (pichat-job-import--current record)
        (let* ((baseline (pichat-job--copy (pichat-job-store-data store)))
               (bytes (pichat-job-store-bytes store))
               (previous (pichat-job-import--job store (plist-get record :identity)))
               (digest (pichat-job-import--authored-digest record))
               (after-job (pichat-job-import--after-job store record (plist-get previous :id)))
               ;; The spec digest excludes native after-run defaults.  Protect
               ;; an edited global link when the file would replace it.
               (diverged (or (pichat-job-source-diverged-p previous)
                             (and previous after-job (equal (plist-get record :scope) "global")
                                  (equal (plist-get (plist-get previous :source) :after-job)
                                         (plist-get (plist-get record :definition) :after-job))
                                  (not (equal (plist-get after-job :id)
                                              (plist-get (plist-get previous :spec) :after-job-id))))))
               (unchanged (and previous (not refresh) (not diverged)
                               (equal digest (plist-get (plist-get previous :source) :authored-digest))
                               ;; A relinked target (deleted and imported again) is an update.
                               (or (not after-job)
                                   (equal (plist-get after-job :id)
                                          (plist-get (plist-get previous :spec) :after-job-id)))))
               (spec (unless unchanged (pichat-job-import--capture record previous after-job)))
               (link (plist-get (plist-get record :definition) :after-job))
               (source (unless unchanged
                         (append (list :version 1 :identity (plist-get record :identity)
                                       :file (plist-get record :file) :authored-digest digest
                                       :spec-digest (pichat-job-spec-digest spec))
                                 (when link (list :after-job (pichat-job--copy link)))))))
          (pichat-job-import--review
           :store store :baseline baseline :bytes bytes :record (pichat-job--copy record)
           :job-id (plist-get previous :id) :previous previous :spec spec :source source
           :action (cond (unchanged "unchanged") ((not previous) "create")
                         (refresh "refresh") (t "update"))
           :diverged diverged :after-job (pichat-job--copy after-job)
           :warnings (pichat-job-import--warnings after-job spec))))
    (error (pichat-job-definition--fail "%s: %.500s" (plist-get record :file)
                                          (error-message-string err)))))

(defun pichat-job-import-commit (review &optional replace-native-edits)
  "Save prepared REVIEW into its exact owning store; return the saved job ID.
Require REPLACE-NATIVE-EDITS to replace reviewed native divergence.  Reread the
source scope and reject stale source/store state, including on no-op imports.
Unchanged imports perform no capture, timestamp update, write or path relink.
The source path records the last modifying import, not each observed rename."
  (let ((store (pichat-job-import-review-store review)))
    (condition-case err
        (progn
          (pichat-job-import--current (pichat-job-import-review-record review))
          (pichat-job-store-check store)
          (unless (and (equal (pichat-job-store-data store) (pichat-job-import-review-baseline review))
                       (equal (pichat-job-store-bytes store) (pichat-job-import-review-bytes review)))
            (pichat-job--fail "Store changed since import review. Prepare and review again"))
          (when (and (pichat-job-import-review-diverged review) (not replace-native-edits))
            (user-error "Saved job has native edits. Confirm their reviewed replacement"))
          (if (equal (pichat-job-import-review-action review) "unchanged")
              (pichat-job-import-review-job-id review)
            (pichat-job-save store (pichat-job-import-review-spec review)
                             (pichat-job-import-review-job-id review)
                             (pichat-job-import-review-source review))))
      (error (pichat-job-definition--fail
              "%s: %.500s" (plist-get (pichat-job-import-review-record review) :file)
              (error-message-string err))))))

(provide 'pichat-job-import)
;;; pichat-job-import.el ends here
