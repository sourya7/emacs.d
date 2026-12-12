;;; pichat-job-workspace.el --- Verified jj workspace identity for Jobs -*- lexical-binding: t; -*-

;;; Commentary:
;; Resolve which local jj workspace a job run's directory belongs to, from
;; jj's own metadata: the nearest `.jj' directory, the repository it names,
;; the working copy's workspace name and the repository's current
;; operation, which must still list that workspace.  Display names, the
;; subdirectory, symlink spelling, revisions, labels and prompts never enter
;; the identity.  Reads local files only, with file name handlers disabled,
;; so no remote access or prompt can happen; runs no process and owns no
;; store.  An identity is not a lock: the job store decides which runs may
;; share a workspace.
;;
;; The jj files read are protocol buffers written by jj's local working
;; copy (`working_copy/checkout': workspace name) and simple operation
;; store (`op_heads/heads/', `op_store/operations/', `op_store/views/': the
;; workspaces of the current view) and its workspace store
;; (`workspace_store/index': each workspace's path).

;;; Code:
(require 'cl-lib)
(require 'seq)
(require 'subr-x)

(define-error 'pichat-job-workspace-error "PiChat job workspace error")

(defconst pichat-job-workspace--pointer-max-bytes 4096
  "Largest `.jj/repo' pointer, type or checkout file read.")

(defconst pichat-job-workspace--metadata-max-bytes (* 64 1024 1024)
  "Largest jj operation, view or workspace index file read.")

(defun pichat-job-workspace--fail (format-string &rest arguments)
  "Signal a workspace error using FORMAT-STRING and ARGUMENTS.
The message always starts with \"Workspace\", so reports can show it."
  (signal 'pichat-job-workspace-error (list (apply #'format format-string arguments))))

(defun pichat-job-workspace--bytes (file &optional limit)
  "Return the bytes of regular FILE as a unibyte string, or nil.
Return nil when FILE is missing, not a regular file or larger than
LIMIT bytes (default `pichat-job-workspace--pointer-max-bytes')."
  (let ((attributes (file-attributes file)))
    (when (and attributes (not (file-attribute-type attributes))
               (<= (file-attribute-size attributes)
                   (or limit pichat-job-workspace--pointer-max-bytes)))
      (with-temp-buffer
        (set-buffer-multibyte nil)
        (insert-file-contents-literally file)
        (buffer-string)))))

(defun pichat-job-workspace--text (file)
  "Return the one-line text of small FILE without its final newline, or nil."
  (when-let* ((bytes (pichat-job-workspace--bytes file)))
    (let ((text (string-trim-right (decode-coding-string bytes 'utf-8) "[\n\r]+")))
      (unless (or (string-empty-p text) (string-match-p "[\n\r\0]" text))
        text))))

(defun pichat-job-workspace--fields (bytes)
  "Return the length-delimited fields of protocol buffer BYTES.
The value is a list of (NUMBER . VALUE) in order, VALUE a unibyte
string; other wire types are skipped.  Return :malformed when BYTES is
not a well-formed message."
  (let ((position 0) (end (length bytes)) fields)
    (cl-labels ((varint ()
                  (let ((value 0) (shift 0) byte)
                    (while (progn
                             (when (or (>= position end) (> shift 63))
                               (throw 'malformed :malformed))
                             (setq byte (aref bytes position)
                                   position (1+ position)
                                   value (logior value (ash (logand byte #x7f) shift))
                                   shift (+ shift 7))
                             (>= byte #x80)))
                    value)))
      (catch 'malformed
        (while (< position end)
          (let* ((key (varint)) (number (ash key -3)))
            (when (zerop number) (throw 'malformed :malformed))
            (pcase (logand key 7)
              (0 (varint))
              (1 (setq position (+ position 8)))
              (5 (setq position (+ position 4)))
              (2 (let ((length (varint)))
                   (when (> (+ position length) end) (throw 'malformed :malformed))
                   (push (cons number (substring bytes position (+ position length))) fields)
                   (setq position (+ position length))))
              (_ (throw 'malformed :malformed)))
            (when (> position end) (throw 'malformed :malformed))))
        (nreverse fields)))))

(defun pichat-job-workspace--field-values (fields number)
  "Return the values of field NUMBER in FIELDS, in order."
  (unless (eq fields :malformed)
    (delq nil (mapcar (lambda (field) (and (eql (car field) number) (cdr field))) fields))))

(defun pichat-job-workspace--hex (bytes)
  "Return unibyte BYTES as lowercase hexadecimal."
  (mapconcat (lambda (byte) (format "%02x" byte)) bytes ""))

(defun pichat-job-workspace--view-names (repository)
  "Return the workspace names in every current view of REPOSITORY.
REPOSITORY is a jj repository directory using the simple operation store.
Return :malformed when its operation metadata cannot be read.  A
workspace is listed only when every current operation head lists it, so
a concurrent `jj workspace forget' counts as forgotten."
  (let* ((heads (expand-file-name "op_heads/heads/" repository))
         (store (expand-file-name "op_store/" repository))
         (limit pichat-job-workspace--metadata-max-bytes)
         (ids (and (file-directory-p heads)
                   (directory-files heads nil "\\`[0-9a-f]+\\'" t)))
         (result :unset))
    (if (not (and ids
                  (equal (pichat-job-workspace--text (expand-file-name "type" store))
                         "simple_op_store")
                  (equal (pichat-job-workspace--text
                          (expand-file-name "op_heads/type" repository))
                         "simple_op_heads_store")))
        :malformed
      (catch 'done
        (dolist (id ids)
          (let* ((operation (pichat-job-workspace--bytes
                             (expand-file-name id (expand-file-name "operations/" store)) limit))
                 (view-id (car (pichat-job-workspace--field-values
                                (and operation (pichat-job-workspace--fields operation)) 1)))
                 (view (and view-id (> (length view-id) 0)
                            (pichat-job-workspace--bytes
                             (expand-file-name (pichat-job-workspace--hex view-id)
                                               (expand-file-name "views/" store))
                             limit)))
                 (fields (and view (pichat-job-workspace--fields view))))
            (when (or (null fields) (eq fields :malformed))
              (throw 'done :malformed))
            (let ((names (delq nil (mapcar (lambda (entry)
                                             (car (pichat-job-workspace--field-values
                                                   (pichat-job-workspace--fields entry) 1)))
                                           (pichat-job-workspace--field-values fields 8)))))
              (setq result (if (eq result :unset) names
                             (seq-intersection result names))))))
        result))))

(defun pichat-job-workspace--registered-path (repository name)
  "Return where REPOSITORY's workspace store says workspace NAME is.
The value is an absolute directory name, :unregistered when the store
does not list NAME (older jj versions keep no store), or :malformed."
  (let ((index (expand-file-name "workspace_store/index" repository)))
    (if (not (file-exists-p index))
        :unregistered
      (let* ((bytes (pichat-job-workspace--bytes
                     index pichat-job-workspace--metadata-max-bytes))
             (fields (if bytes (pichat-job-workspace--fields bytes) :malformed))
             (path :unregistered))
        (if (eq fields :malformed)
            :malformed
          (dolist (entry (pichat-job-workspace--field-values fields 1) path)
            (let ((entry-fields (pichat-job-workspace--fields entry)))
              (when (equal (car (pichat-job-workspace--field-values entry-fields 1)) name)
                (let ((relative (car (pichat-job-workspace--field-values entry-fields 2))))
                  (setq path (if relative
                                 (file-name-as-directory
                                  (expand-file-name (decode-coding-string relative 'utf-8)
                                                    repository))
                               :malformed)))))))))))

(defun pichat-job-workspace--instance (dot)
  "Return a string identifying the working copy created in `.jj' DOT.
It is the device, inode and modification time of the working copy's
type file, which jj writes once when the workspace is created, so a
workspace forgotten and created again at the same path differs."
  (let ((attributes (file-attributes (expand-file-name "working_copy/type" dot))))
    (format "%s:%s:%s"
            (file-attribute-device-number attributes)
            (file-attribute-inode-number attributes)
            (format-time-string "%s.%N" (file-attribute-modification-time attributes) t))))

(defun pichat-job-workspace--remote-p (name handlers)
  "Return non-nil if NAME is remote under file name HANDLERS.
Only parses NAME; never connects."
  (let ((file-name-handler-alist handlers))
    (file-remote-p name)))

(defun pichat-job-workspace--local-identity (directory handlers)
  "Return the identity of local DIRECTORY; see `pichat-job-workspace-identity'.
Call with file name handlers disabled.  HANDLERS are the caller's, used
only to recognize remote names in jj metadata."
  (unless (file-directory-p directory)
    (pichat-job-workspace--fail
     "Workspace %s does not exist; create it or choose another" directory))
  (let* ((true (file-name-as-directory (file-truename directory)))
         (root (locate-dominating-file
                true (lambda (dir) (file-directory-p (expand-file-name ".jj" dir))))))
    (unless root
      (pichat-job-workspace--fail
       "Workspace %s is not in a jj workspace; choose one, or let runs of this job overlap"
       directory))
    (setq root (file-name-as-directory (file-truename root)))
    (let* ((dot (expand-file-name ".jj/" root))
           (link (expand-file-name "repo" dot))
           (incomplete
            (lambda (detail)
              (pichat-job-workspace--fail
               "Workspace %s has incomplete jj metadata (%s); check it with jj workspace list"
               root detail)))
           (repository
            (if (file-directory-p link)
                link
              ;; A workspace other than the default names its repository
              ;; in a file.  Read it once and refuse a remote name before
              ;; anything else touches it.
              (let ((pointer (pichat-job-workspace--text link)))
                (unless pointer (funcall incomplete "no repository pointer"))
                (let ((expanded (expand-file-name pointer dot)))
                  (when (or (pichat-job-workspace--remote-p pointer handlers)
                            (pichat-job-workspace--remote-p expanded handlers))
                    (pichat-job-workspace--fail
                     "Workspace %s names a remote repository; one run per workspace works only on this machine"
                     root))
                  expanded)))))
      (unless (and (file-directory-p repository)
                   (file-directory-p (expand-file-name "store" repository)))
        (pichat-job-workspace--fail
         "Workspace %s names a missing repository; check it with jj workspace list"
         root))
      (setq repository (file-name-as-directory (file-truename repository)))
      (unless (pichat-job-workspace--text (expand-file-name "store/type" repository))
        (funcall incomplete "no repository store"))
      (unless (equal (pichat-job-workspace--text (expand-file-name "working_copy/type" dot))
                     "local")
        (funcall incomplete "no local working copy"))
      (let* ((checkout (pichat-job-workspace--bytes
                        (expand-file-name "working_copy/checkout" dot)))
             (name (car (pichat-job-workspace--field-values
                         (and checkout (pichat-job-workspace--fields checkout)) 3)))
             (names (pichat-job-workspace--view-names repository)))
        (unless (and name (> (length name) 0))
          (funcall incomplete "no workspace name in the working copy"))
        (when (eq names :malformed)
          (funcall incomplete "unreadable repository operations"))
        (let ((label (decode-coding-string name 'utf-8)))
          (unless (member name names)
            (pichat-job-workspace--fail
             "Workspace %s (%s) is no longer a workspace of its repository; it was forgotten.  Add it again with jj workspace add, or choose another"
             root label))
          (let ((registered (pichat-job-workspace--registered-path repository name)))
            (when (eq registered :malformed)
              (funcall incomplete "unreadable workspace store"))
            (unless (or (eq registered :unregistered)
                        (and (file-directory-p registered)
                             (equal (file-name-as-directory (file-truename registered)) root)))
              (pichat-job-workspace--fail
               "Workspace %s claims to be %s, which its repository keeps at %s; it is a copy or was moved.  Use the workspace jj lists"
               root label registered)))
          (list :root root :repository repository :name label
                :instance (pichat-job-workspace--instance dot)
                :directory true))))))

(defun pichat-job-workspace-identity (directory)
  "Return the verified local jj workspace identity of DIRECTORY.
The value is a plist: :root, the workspace root, and :repository, the
repository it belongs to, both true names ending in a slash; :name, the
workspace's name in the repository; :instance, which differs once the
workspace is forgotten and created again at the same path; and
:directory, the true name of DIRECTORY itself.  Two directories belong
to the same workspace exactly when all but :directory are equal (see
`pichat-job-workspace-same-p').

Signal `pichat-job-workspace-error', saying how to fix it, when
DIRECTORY is remote, missing or not in a jj workspace, when its jj
metadata is incomplete or names a remote or missing repository, or when
the repository no longer lists the workspace at this path.  Only local
files are read: remote names are refused before any file access."
  (unless (and (stringp directory) (file-name-absolute-p directory))
    (pichat-job-workspace--fail "Workspace must be an absolute directory"))
  (when (file-remote-p directory)
    (pichat-job-workspace--fail
     "Workspace %s is remote; one run per workspace works only on this machine"
     directory))
  (let ((handlers file-name-handler-alist)
        (file-name-handler-alist nil))
    (pichat-job-workspace--local-identity directory handlers)))

(defun pichat-job-workspace-same-p (a b)
  "Return non-nil if workspace identities A and B name the same workspace.
This is the strict check that a queued run's workspace is unchanged.
For turn-taking, use `pichat-job-workspace-overlap-p'."
  (and a b
       (cl-every (lambda (key) (equal (plist-get a key) (plist-get b key)))
                 '(:root :repository :name :instance))))

(defun pichat-job-workspace-overlap-p (a b)
  "Return non-nil if runs in workspaces A and B must take turns.
A and B are workspace identities or stored keys.  They overlap when
they share a root, or a repository and a workspace name, even when
anything else differs: renaming the workspace, or touching or
recreating its metadata, never frees a directory that a run still
holds.  Compare with the strict `pichat-job-workspace-same-p'."
  (and a b
       (or (equal (plist-get a :root) (plist-get b :root))
           (and (equal (plist-get a :repository) (plist-get b :repository))
                (equal (plist-get a :name) (plist-get b :name))))))

(defun pichat-job-workspace-key (identity)
  "Return the stored form of workspace IDENTITY, without its :directory."
  (list :root (plist-get identity :root) :repository (plist-get identity :repository)
        :name (plist-get identity :name) :instance (plist-get identity :instance)))

(defun pichat-job-workspace-key-p (value)
  "Return non-nil if VALUE is a stored workspace key."
  (and (listp value)
       (equal (seq-filter #'keywordp value) '(:root :repository :name :instance))
       (cl-every (lambda (key)
                   (let ((path (plist-get value key)))
                     (and (stringp path) (file-name-absolute-p path)
                          (not (file-remote-p path))
                          (string-suffix-p "/" path))))
                 '(:root :repository))
       (cl-every (lambda (key)
                   (let ((text (plist-get value key)))
                     (and (stringp text) (not (string-empty-p text)))))
                 '(:name :instance))))

(defun pichat-job-workspace-in (identity workspace)
  "Return the directory in WORKSPACE that matches IDENTITY's directory.
IDENTITY is a verified identity; WORKSPACE another one of the same
repository.  The relative path below the root is kept, so a job set to a
subdirectory runs in the same subdirectory of another workspace.  The
result is not verified: it may lead out of WORKSPACE through a symlink."
  (file-name-as-directory
   (expand-file-name (file-relative-name (plist-get identity :directory)
                                         (plist-get identity :root))
                     (plist-get workspace :root))))

(provide 'pichat-job-workspace)
;;; pichat-job-workspace.el ends here
