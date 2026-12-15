;;; pichat-changes.el --- A repository's changes as one bounded diff -*- lexical-binding: t; -*-

;;; Commentary:

;; Capture the changes of a jj or Git repository as one diff in Git's
;; format, for a question about them.  There are two scopes:
;;
;; - `working': the change being worked on.  In jj, the working-copy
;;   commit @ against its parent; in Git, the working tree and index
;;   against HEAD.  Untracked Git files are not in it; jj tracks new
;;   files itself.
;; - `branch': everything since the fork point with trunk, the working
;;   change included.  In jj, from fork_point(trunk() | @) to @, where
;;   `trunk()' is jj's revset alias; in Git, from the merge base of HEAD
;;   and origin/HEAD (else a local main, master or trunk) to the working
;;   tree.
;;
;; A directory whose nearest repository is jj's, also when it is
;; colocated with Git, is read with jj.  jj records the working copy
;; once, as every jj command does, and the later commands read that
;; record, so the diff, its files and the commit named in its
;; description agree.  Nothing else is written.
;;
;; The base is never substituted: a missing commit or trunk, a failed
;; command or a diff that is empty, not UTF-8 text or larger than
;; `pichat-changes-max-diff' is a `user-error' before anything uses it.
;; Each command runs in the repository root.  Only its own output is
;; read, up to a bound and a timeout, and it is killed past either, so a
;; capture may run from another process's output, as a tool call does.
;; Remote directories are refused.
;;
;; `pichat-changes-workspace-add' gives a jj capture a checkout of its
;; own: a new jj workspace with the files of the recorded commit, for
;; work that must read them while the user goes on editing.  Its
;; working-copy commit is a new change on the recorded commit's parents,
;; so the user's change gains no child and never diverges.
;; `pichat-changes-workspace-remove' forgets such a workspace and deletes
;; its directory only while it still holds exactly those files.
;;
;; An editable workspace, for trying a change, has two commits: a base
;; with the recorded files and a child that collects the edits, so the
;; edits are that child's own diff.  `pichat-changes-workspace-trial'
;; duplicates the child onto the user's working-copy commit, where jj
;; merges the edits with what the user did since; the trial shows that
;; merge with its conflicts and changes no file of the checkout.
;; `pichat-changes-workspace-take' then squashes the trial, or some of
;; its files, into the working-copy commit, and the workspace keeps its
;; edits.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)

(defcustom pichat-changes-max-diff 100000
  "Largest diff, in characters, that a question about changes shares.
A larger diff is refused before anything starts; choose fewer files."
  :type 'natnum
  :group 'pichat)

(defconst pichat-changes--timeout 30
  "Seconds a version control command may take before it is stopped.")

(defconst pichat-changes--list-limit (* 1024 1024)
  "Largest output, in bytes, of a command that lists files or commits.")

(defconst pichat-changes--git-trunks '("main" "master" "trunk")
  "Local Git branches taken as trunk, in order, when origin/HEAD is not set.")

;;; Running commands

(defun pichat-changes--first-line (text)
  "Return the first nonblank line of TEXT, shortened, or nil."
  (when-let* ((line (seq-find (lambda (line) (not (string-blank-p line)))
                              (split-string (or text "") "\n"))))
    (truncate-string-to-width (string-trim line) 200 nil nil "…")))

(defun pichat-changes--read (process errors deadline)
  "Read PROCESS and its ERRORS pipe until PROCESS ends or DEADLINE passes.
Read only these two, so a caller's own process output is not read here."
  (while (and (process-live-p process) (< (float-time) deadline))
    (accept-process-output process 0.05 nil t)
    (accept-process-output errors 0 nil t))
  ;; Output can still be pending after the process ended.
  (while (accept-process-output process 0 nil t))
  (while (accept-process-output errors 0 nil t)))

(defun pichat-changes--run (repository arguments &optional limit)
  "Run REPOSITORY's program with ARGUMENTS in its root; return the output.
Return the symbol `too-large' when the output exceeds LIMIT bytes,
by default `pichat-changes--list-limit'.  Signal a `user-error' when
the program is missing, fails or takes longer than
`pichat-changes--timeout' seconds."
  (let* ((name (symbol-name (plist-get repository :vcs)))
         (program (or (executable-find name)
                      (user-error "Install %s to share this repository's changes" name)))
         (default-directory (plist-get repository :root))
         (process-environment (append '("GIT_PAGER=cat" "PAGER=cat" "GIT_OPTIONAL_LOCKS=0"
                                        "GIT_TERMINAL_PROMPT=0")
                                      process-environment))
         (limit (or limit pichat-changes--list-limit))
         (chunks nil) (size 0) (overflow nil)
         (errors-buffer (generate-new-buffer " *pichat-changes errors*" t))
         errors process)
    (unwind-protect
        (progn
          (setq errors (make-pipe-process :name "pichat-changes errors"
                                          :buffer errors-buffer :noquery t
                                          :coding 'utf-8 :sentinel #'ignore))
          (setq process
                (make-process
                 :name "pichat-changes" :command (cons program arguments)
                 :connection-type 'pipe :coding 'binary :noquery t
                 :stderr errors :sentinel #'ignore
                 :filter (lambda (proc string)
                           (setq size (+ size (length string)))
                           (if (<= size limit)
                               (push string chunks)
                             (setq overflow t)
                             (delete-process proc)))))
          (pichat-changes--read process errors (+ (float-time) pichat-changes--timeout))
          (cond
           (overflow 'too-large)
           ((process-live-p process)
            (user-error "%s did not finish within %d seconds; try again"
                        name pichat-changes--timeout))
           ((not (eql 0 (process-exit-status process)))
            (user-error "%s %s failed: %s" name
                        (seq-find (lambda (argument) (not (string-prefix-p "-" argument)))
                                  arguments)
                        (or (pichat-changes--first-line
                             (with-current-buffer errors-buffer (buffer-string)))
                            (format "exit status %s" (process-exit-status process)))))
           (t (decode-coding-string (apply #'concat (nreverse chunks)) 'utf-8-unix))))
      (when (processp process) (delete-process process))
      (when (processp errors) (delete-process errors))
      (kill-buffer errors-buffer))))

(defun pichat-changes--output (repository arguments)
  "Return REPOSITORY's trimmed output for ARGUMENTS; refuse a long one."
  (let ((output (pichat-changes--run repository arguments)))
    (when (eq output 'too-large)
      (user-error "%s printed more than %d bytes" (plist-get repository :vcs)
                  pichat-changes--list-limit))
    (string-trim output)))

(defun pichat-changes--command (repository &rest arguments)
  "Return the full arguments of REPOSITORY's program for ARGUMENTS.
For jj, a first argument :snapshot lets jj record the working copy;
other jj commands read the last record.  Git gets settings that keep
its output plain and file names literal."
  (if (eq (plist-get repository :vcs) 'jj)
      (append '("--no-pager" "--color=never")
              (if (eq (car arguments) :snapshot) (cdr arguments)
                (cons "--ignore-working-copy" arguments)))
    (append '("--no-pager" "--literal-pathspecs" "-c" "core.quotepath=off"
              "-c" "color.ui=false" "-c" "diff.noprefix=false"
              "-c" "diff.mnemonicPrefix=false")
            arguments)))

(defun pichat-changes--call (repository &rest arguments)
  "Return REPOSITORY's trimmed output for its program's ARGUMENTS."
  (pichat-changes--output repository (apply #'pichat-changes--command repository arguments)))

;;; Repository and scope

(defun pichat-changes-repository (directory)
  "Return the repository DIRECTORY belongs to, or nil.
The value is a plist with :vcs, `jj' or `git', and :root.  The nearest
repository wins; a jj repository colocated with Git is jj's.  A remote
DIRECTORY has none."
  (unless (file-remote-p directory)
    (let* ((directory (file-name-as-directory (expand-file-name directory)))
           (root (lambda (marker)
                   (when-let* ((found (locate-dominating-file directory marker)))
                     (file-name-as-directory (expand-file-name found)))))
           (jj (funcall root (lambda (dir) (file-directory-p (expand-file-name ".jj" dir)))))
           (git (funcall root ".git")))
      (cond ((and jj (or (null git) (>= (length jj) (length git))))
             (list :vcs 'jj :root jj))
            (git (list :vcs 'git :root git))))))

(defun pichat-changes--repository (directory)
  "Return DIRECTORY's repository, or signal a `user-error'."
  (when (file-remote-p directory)
    (user-error "Changes of a remote project cannot be shared; ask without them"))
  (or (pichat-changes-repository directory)
      (user-error "%s is in no jj or Git repository" (abbreviate-file-name directory))))

(defun pichat-changes--jj-commit (repository revision &optional snapshot)
  "Return (COMMIT-ID CHANGE-ID BOOKMARKS ROOTP) of jj REVISION in REPOSITORY.
SNAPSHOT non-nil lets jj record the working copy first."
  (let ((line (apply #'pichat-changes--call repository
                     (append (when snapshot '(:snapshot))
                             (list "log" "--no-graph" "-r" revision "-T"
                                   (concat "commit_id ++ \" \" ++ change_id.short(8)"
                                           " ++ \" \" ++ if(root, \"root\", \"-\")"
                                           " ++ \" \" ++ bookmarks.join(\",\") ++ \"\\n\""))))))
    (when (or (string-empty-p line) (string-search "\n" line))
      (user-error "The jj revision %s names %s" revision
                  (if (string-empty-p line) "no commit" "several commits")))
    (let ((fields (split-string line " ")))
      (list (nth 0 fields) (nth 1 fields) (or (nth 3 fields) "")
            (equal (nth 2 fields) "root")))))

(defun pichat-changes--git-commit (repository revision)
  "Return the commit ID of Git REVISION in REPOSITORY, or nil."
  (condition-case nil
      (let ((id (pichat-changes--call repository "rev-parse" "--verify" "--quiet"
                                      (concat revision "^{commit}"))))
        (unless (string-empty-p id) id))
    (user-error nil)))

(defun pichat-changes--git-trunk (repository)
  "Return the name of the Git trunk branch of REPOSITORY.
That is origin/HEAD's branch, else the first of
`pichat-changes--git-trunks' that exists locally."
  (or (condition-case nil
          (let ((name (pichat-changes--call repository "rev-parse" "--abbrev-ref"
                                            "origin/HEAD")))
            (and (not (member name '("" "origin/HEAD"))) name))
        (user-error nil))
      (seq-find (lambda (name) (pichat-changes--git-commit repository (concat "refs/heads/" name)))
                pichat-changes--git-trunks)
      (user-error "Found no trunk: origin/HEAD is not set and there is no branch %s"
                  (string-join pichat-changes--git-trunks ", "))))

(defun pichat-changes--short (id)
  "Return the first 12 characters of commit ID."
  (substring id 0 (min 12 (length id))))

(defun pichat-changes--git-head (repository)
  "Return the commit ID of Git HEAD in REPOSITORY, or signal a `user-error'."
  (or (pichat-changes--git-commit repository "HEAD")
      (user-error "The Git repository has no commit yet")))

(defun pichat-changes--resolve (repository scope)
  "Return REPOSITORY with what SCOPE compares, as a plist.
Add :scope, :from and :to (commits; a nil :from means the parent of
:to, a nil :to the Git working tree) and :description."
  (pcase (cons (plist-get repository :vcs) scope)
    (`(jj . working)
     (let ((at (pichat-changes--jj-commit repository "@" t)))
       (append repository
               (list :scope scope :from nil :to (nth 0 at)
                     :description (format "the jj working change %s (commit %s)"
                                          (nth 1 at) (pichat-changes--short (nth 0 at)))))))
    (`(jj . branch)
     (let* ((at (pichat-changes--jj-commit repository "@" t))
            (trunk (pichat-changes--jj-commit repository "trunk()")))
       (when (nth 3 trunk)
         (user-error "The jj revset trunk() names no bookmark here; set revset-aliases.\"trunk()\" in the repository's jj config"))
       (let ((fork (pichat-changes--jj-commit
                    repository (format "fork_point(%s | %s)" (nth 0 trunk) (nth 0 at)))))
         (append repository
                 (list :scope scope :from (nth 0 fork) :to (nth 0 at)
                       :description
                       (format "the jj changes since %s (fork point %s) up to the working change %s"
                               (if (string-empty-p (nth 2 trunk)) "trunk()" (nth 2 trunk))
                               (pichat-changes--short (nth 0 fork)) (nth 1 at)))))))
    (`(git . working)
     (let ((head (pichat-changes--git-head repository)))
       (append repository
               (list :scope scope :from head :to nil
                     :description (format "the uncommitted Git changes against HEAD (%s)"
                                          (pichat-changes--short head))))))
    (`(git . branch)
     (let* ((trunk (pichat-changes--git-trunk repository))
            (_ (pichat-changes--git-head repository))
            (fork (pichat-changes--call repository "merge-base" "HEAD" trunk)))
       (append repository
               (list :scope scope :from fork :to nil
                     :description (format "the Git changes since %s (fork point %s), uncommitted included"
                                          trunk (pichat-changes--short fork))))))
    (_ (error "Unknown scope of changes: %S" scope))))

(defun pichat-changes--jj-file (file)
  "Return a jj fileset that matches only repository-relative FILE."
  (format "root-file:\"%s\"" (replace-regexp-in-string "[\"\\]" "\\\\\\&" file)))

(defun pichat-changes--arguments (resolved format files)
  "Return the arguments that show RESOLVED changes in FORMAT for FILES.
FORMAT is `diff' or `names'; FILES nil means every changed file."
  (if (eq (plist-get resolved :vcs) 'jj)
      (apply #'pichat-changes--command resolved
             (append (list "diff" (if (eq format 'diff) "--git" "--name-only"))
                     (if (plist-get resolved :from)
                         (list "--from" (plist-get resolved :from)
                               "--to" (plist-get resolved :to))
                       (list "-r" (plist-get resolved :to)))
                     (when files (cons "--" (mapcar #'pichat-changes--jj-file files)))))
    (apply #'pichat-changes--command resolved
           (append (list "diff" "--no-color" "--no-ext-diff" "--no-textconv" "--no-relative")
                   (when (eq format 'names) (list "--name-only"))
                   (list (plist-get resolved :from) "--")
                   files))))

(defun pichat-changes--names (resolved files)
  "Return the files RESOLVED changes, limited to FILES when non-nil."
  (split-string (pichat-changes--output resolved (pichat-changes--arguments resolved 'names files))
                "\n" t))

(defun pichat-changes--untracked (resolved)
  "Return how many untracked files RESOLVED Git changes leave out."
  (if (eq (plist-get resolved :vcs) 'git)
      (length (split-string (pichat-changes--call resolved "ls-files" "--others"
                                                  "--exclude-standard")
                            "\n" t))
    0))

(defun pichat-changes--binary (diff)
  "Return how many files DIFF shows by name only, as binary."
  (let ((count 0) (start 0))
    (while (string-match "^Binary files .* differ$" diff start)
      (setq count (1+ count) start (match-end 0)))
    count))

;;; Public functions

(defun pichat-changes-files (directory scope)
  "Return the files that SCOPE changed in DIRECTORY's repository.
SCOPE is `working' or `branch', as for `pichat-changes-capture'.  The
names are relative to the repository root.  Signal a `user-error' when
there are none."
  (let* ((resolved (pichat-changes--resolve (pichat-changes--repository directory) scope))
         (files (pichat-changes--names resolved nil)))
    (or files (user-error "Nothing changed in %s" (plist-get resolved :description)))))

(defun pichat-changes-capture (directory scope &optional files)
  "Return the changes of SCOPE in DIRECTORY's repository as one diff.
SCOPE is `working', the change being worked on, or `branch', everything
since the fork point with trunk.  FILES, names relative to the
repository root, limit the diff to them.

The value is a plist: :vcs (`jj' or `git'), :root, :scope,
:description (what was compared, with commits), :commit (in jj, the
recorded working-copy commit the diff leads to; nil in Git, whose diff
leads to the working tree), :files (the changed files in the diff),
:chosen (non-nil when FILES limited it),
:untracked (the number of untracked Git files left out), :binary (the
number of files shown by name only) and :diff.  Signal a `user-error'
when there is no repository, commit or trunk, a command fails, or the
diff is empty, not UTF-8 text or longer than `pichat-changes-max-diff'."
  (let* ((resolved (pichat-changes--resolve (pichat-changes--repository directory) scope))
         (description (plist-get resolved :description))
         (diff (pichat-changes--run resolved (pichat-changes--arguments resolved 'diff files)
                                    (* 4 pichat-changes-max-diff))))
    (when (or (eq diff 'too-large) (> (length diff) pichat-changes-max-diff))
      (user-error "The diff of %s has more than %d characters (`pichat-changes-max-diff'); choose fewer files"
                  description pichat-changes-max-diff))
    (when (string-empty-p diff)
      (user-error "Nothing changed in %s%s" description (if files " in the chosen files" "")))
    (when (string-search "\0" diff)
      (user-error "The diff of %s holds binary data; choose other files" description))
    (when (memq 'eight-bit (find-charset-string diff))
      (user-error "The diff of %s is not UTF-8 text; choose other files" description))
    (list :vcs (plist-get resolved :vcs) :root (plist-get resolved :root)
          :scope scope :description description
          :commit (and (eq (plist-get resolved :vcs) 'jj) (plist-get resolved :to))
          :files (pichat-changes--names resolved files)
          :chosen (and files t)
          :untracked (pichat-changes--untracked resolved)
          :binary (pichat-changes--binary diff)
          :diff diff)))

(defun pichat-changes-working-copy (directory)
  "Return the working change of DIRECTORY's jj repository.
jj records the working copy first.  The value is a plist like that of
`pichat-changes-capture', without a diff: :vcs, :root, :scope,
:description and :commit, the recorded working-copy commit.  Signal a
`user-error' outside jj repositories, also in Git: only jj gives work
a checkout of its own."
  (let ((repository (pichat-changes--repository directory)))
    (unless (eq (plist-get repository :vcs) 'jj)
      (user-error "%s is a Git repository; trying changes needs jj, which gives each try a workspace of its own"
                  (abbreviate-file-name (plist-get repository :root))))
    (let ((resolved (pichat-changes--resolve repository 'working)))
      (list :vcs 'jj :root (plist-get resolved :root) :scope 'working
            :description (plist-get resolved :description)
            :commit (plist-get resolved :to)))))

(defun pichat-changes-description (changes)
  "Return a short description of CHANGES for prompts and messages.
CHANGES comes from `pichat-changes-capture'."
  (let ((count (length (plist-get changes :files))))
    (format "%s, %d %s%s" (plist-get changes :description) count
            (if (= count 1) "file" "files")
            (if (plist-get changes :chosen) " chosen" ""))))

;;; Separate workspaces

(defconst pichat-changes--workspace-message "PiChat review workspace"
  "Description of the working-copy commit of a workspace PiChat adds.")

(defconst pichat-changes--base-message "PiChat try base"
  "Description of the base commit of an editable workspace.")

(defconst pichat-changes--edit-message "PiChat try"
  "Description of the commit that collects an editable workspace's edits.")

(defun pichat-changes--jj-lines (repository &rest arguments)
  "Return the nonblank lines of jj ARGUMENTS in REPOSITORY."
  (split-string (apply #'pichat-changes--call repository arguments) "\n" t))

(defun pichat-changes-workspace-add (changes directory name &optional editable)
  "Add jj workspace NAME at DIRECTORY with the files CHANGES lead to.
CHANGES comes from `pichat-changes-capture' or
`pichat-changes-working-copy' in a jj repository.  The workspace's
working-copy commit is a new change on the parents of the recorded
commit, holding that commit's files, so the user's own change gains no
child and does not diverge.  DIRECTORY must not exist and must lie
outside the repository.  With EDITABLE non-nil, that commit is a base
and the working-copy commit a new empty change on it, so edits made in
the workspace are its own diff.

Return the workspace as a plist: :root (the root of the user's
checkout), :name, :directory, :commit (the recorded commit), :change,
the change ID of the workspace's working-copy commit, and, when
EDITABLE, :base, the change ID of its base.  Signal a `user-error'
when CHANGES are not jj's or jj fails; a half-made workspace is
removed."
  (let ((commit (plist-get changes :commit))
        (root (plist-get changes :root))
        (directory (file-name-as-directory (expand-file-name directory))))
    (unless (and (eq (plist-get changes :vcs) 'jj) commit)
      (user-error "Only jj changes can have a workspace of their own"))
    (when (file-in-directory-p directory root)
      (user-error "A workspace at %s would be inside the repository; choose a directory outside it"
                  (abbreviate-file-name directory)))
    (when (file-exists-p directory)
      (user-error "%s already exists; choose another directory"
                  (abbreviate-file-name directory)))
    (let* ((repository (list :vcs 'jj :root root))
           (parents (pichat-changes--jj-lines
                     repository "log" "--no-graph" "-r" (format "parents(%s)" commit)
                     "-T" "commit_id ++ \"\\n\""))
           (workspace (list :root root :name name :directory directory :commit commit))
           (inside (list :vcs 'jj :root directory))
           added)
      (make-directory (file-name-directory (directory-file-name directory)) t)
      (condition-case err
          (progn
            ;; jj records the user's working copy first, as every jj
            ;; command run there does; it changes none of its files.
            (apply #'pichat-changes--call repository :snapshot "workspace" "add"
                   "--name" name "--message"
                   (if editable pichat-changes--base-message
                     pichat-changes--workspace-message)
                   (append (mapcan (lambda (parent) (list "-r" parent)) parents)
                           (list (directory-file-name directory))))
            (setq added t)
            (pichat-changes--call inside :snapshot "restore" "--from" commit)
            (when editable
              (setq workspace (append workspace
                                      (list :base (pichat-changes--change inside "@"))))
              (pichat-changes--call inside :snapshot "new" "-m" pichat-changes--edit-message))
            (append workspace (list :change (pichat-changes--change inside "@"))))
        (error
         (when added
           (ignore-errors (pichat-changes--workspace-delete workspace)))
         (signal (car err) (cdr err)))))))

(defun pichat-changes--change (repository revision)
  "Return the change ID of jj REVISION in REPOSITORY, as last recorded."
  (car (pichat-changes--jj-lines repository "log" "--no-graph" "-r" revision
                                 "-T" "change_id ++ \"\\n\"")))

(defun pichat-changes--workspace-delete (workspace)
  "Abandon WORKSPACE's commits, forget it and delete its directory.
When its directory is gone, jj runs in the checkout instead."
  (let* ((present (file-directory-p (plist-get workspace :directory)))
         (repository (if present (pichat-changes--inside workspace)
                       (pichat-changes--checkout workspace))))
    (apply #'pichat-changes--call repository :snapshot "abandon"
           (if present "@" (format "present(%s@)" (plist-get workspace :name)))
           (when-let* ((base (plist-get workspace :base)))
             (list (format "present(%s)" base))))
    ;; Forgetting abandons the new empty working-copy commit as well.
    (pichat-changes--call repository :snapshot "workspace" "forget" (plist-get workspace :name))
    (when present (delete-directory (plist-get workspace :directory) t))))

(defun pichat-changes--inside (workspace)
  "Return WORKSPACE as a repository to run jj in."
  (list :vcs 'jj :root (plist-get workspace :directory)))

(defun pichat-changes--from (workspace)
  "Return the revision whose files WORKSPACE started with."
  (or (plist-get workspace :base) (plist-get workspace :commit)))

(defun pichat-changes--workspace-state (workspace)
  "Return why WORKSPACE cannot be compared with its start, or nil.
jj records its working copy first."
  (cond ((not (file-directory-p (plist-get workspace :directory)))
         "its directory is gone")
        ((not (equal (pichat-changes--jj-lines (pichat-changes--inside workspace) :snapshot
                                               "log" "--no-graph" "-r" "@"
                                               "-T" "change_id ++ \"\\n\"")
                     (list (plist-get workspace :change))))
         "its working copy is on another change")))

(defun pichat-changes-workspace-files (workspace)
  "Return the files changed in jj WORKSPACE since it was made.
WORKSPACE comes from `pichat-changes-workspace-add'.  jj records its
working copy first.  Signal a `user-error' when its directory is gone
or its working copy moved to another change."
  (when-let* ((state (pichat-changes--workspace-state workspace)))
    (user-error "Workspace %s cannot be compared: %s" (plist-get workspace :name) state))
  (pichat-changes--edited workspace))

(defun pichat-changes--edited (workspace)
  "Return the files changed in WORKSPACE since it was made, as last recorded."
  (pichat-changes--jj-lines (pichat-changes--inside workspace)
                            "diff" "--name-only" "--from" (pichat-changes--from workspace)
                            "--to" "@"))

(defun pichat-changes-workspace-diff (workspace)
  "Return the edits made in jj WORKSPACE since it was made, as one diff.
WORKSPACE comes from `pichat-changes-workspace-add'; the diff is in
Git's format, relative to the workspace.  Signal a `user-error' as
`pichat-changes-workspace-files' does, or when the diff is longer than
`pichat-changes-max-diff'."
  (pichat-changes-workspace-files workspace)
  (pichat-changes--bounded-diff
   (pichat-changes--inside workspace)
   (list "diff" "--git" "--from" (pichat-changes--from workspace) "--to" "@")
   (format "workspace %s" (plist-get workspace :name))))

(defun pichat-changes--bounded-diff (repository arguments what)
  "Return REPOSITORY's diff for jj ARGUMENTS; WHAT names it in errors."
  (let ((diff (pichat-changes--run repository
                                   (apply #'pichat-changes--command repository arguments)
                                   (* 4 pichat-changes-max-diff))))
    (when (or (eq diff 'too-large) (> (length diff) pichat-changes-max-diff))
      (user-error "The diff of %s has more than %d characters (`pichat-changes-max-diff')"
                  what pichat-changes-max-diff))
    diff))

(defun pichat-changes-workspace-changed (workspace)
  "Return why jj WORKSPACE no longer holds only its recorded files, or nil.
WORKSPACE comes from `pichat-changes-workspace-add'.  jj records its
working copy first.  The reason is short text, such as the files that
differ."
  (or (pichat-changes--workspace-state workspace)
      (when-let* ((files (pichat-changes--edited workspace)))
        (format "%s changed" (string-join files ", ")))))

(defun pichat-changes-workspace-remove (workspace &optional force)
  "Remove jj WORKSPACE if it still holds only its recorded files.
WORKSPACE comes from `pichat-changes-workspace-add'.  Abandon its
commits, forget the workspace and delete its directory.  With FORCE
non-nil, remove it also when it holds edits; `jj op log' still lists
the abandoned commits.  Return nil when it was removed, else the reason
it was kept, from `pichat-changes-workspace-changed' or a failing jj
command."
  (condition-case err
      (or (and (not force) (pichat-changes-workspace-changed workspace))
          (progn (pichat-changes--workspace-delete workspace) nil))
    (error (error-message-string err))))

;;; Taking the edits of a workspace

(defun pichat-changes--conflicts (repository revision)
  "Return the files of jj REVISION's diff in REPOSITORY that hold conflicts."
  (pichat-changes--jj-lines
   repository "log" "--no-graph" "-r" revision "-T"
   "self.diff().files().filter(|f| f.target().conflict()).map(|f| f.path() ++ \"\\n\").join(\"\")"))

(defun pichat-changes--checkout (workspace)
  "Return the checkout WORKSPACE was made from, as a repository."
  (let ((root (plist-get workspace :root)))
    (unless (file-directory-p root)
      (user-error "The checkout %s is gone" (abbreviate-file-name root)))
    (list :vcs 'jj :root root)))

(defun pichat-changes-workspace-trial (workspace &optional files)
  "Return a trial of taking the edits of editable jj WORKSPACE.
WORKSPACE comes from `pichat-changes-workspace-add' with EDITABLE.  The
trial is a new commit on the working-copy commit of the checkout
WORKSPACE was made from, with the workspace's edits merged in by jj.
No file of the checkout or the workspace changes.  FILES, names
relative to the root, limit what the trial shows and takes.

The value is a plist: :workspace, :checkout (the checkout's root),
:trial (the trial's change ID), :target (the short change ID of the
checkout's working copy), :files (the files it would take),
:conflicts (those of them that would hold conflicts), :since (files
the checkout changed since the workspace was made) and :diff (what it
would take).
Pass it to `pichat-changes-workspace-take' or
`pichat-changes-workspace-drop-trial'.  Signal a `user-error' when the
workspace holds no edits or not FILES."
  (unless (plist-get workspace :base)
    (user-error "Workspace %s was made for reading, not for changes" (plist-get workspace :name)))
  (let* ((edited (pichat-changes-workspace-files workspace))
         (checkout (pichat-changes--checkout workspace))
         (files (or files edited))
         (missing (seq-difference files edited)))
    (unless edited
      (user-error "Workspace %s holds no changes" (plist-get workspace :name)))
    (when missing
      (user-error "Workspace %s did not change %s" (plist-get workspace :name)
                  (string-join missing ", ")))
    (let* ((children (lambda () (pichat-changes--jj-lines checkout "log" "--no-graph" "-r" "children(@)"
                                                          "-T" "change_id ++ \"\\n\"")))
           (before (progn (pichat-changes--call checkout :snapshot "log" "--no-graph" "-r" "@"
                                                "-T" "change_id")
                          (funcall children)))
           (_ (pichat-changes--call checkout "duplicate" (plist-get workspace :change)
                                    "--onto" "@"))
           (added (seq-difference (funcall children) before))
           (trial (car added)))
      (unless (= 1 (length added))
        (user-error "Duplicating with jj made %d commits, not one; see jj log"
                    (length added)))
      (condition-case err
          (let ((paths (mapcar #'pichat-changes--jj-file files)))
            (list :workspace workspace :checkout (plist-get checkout :root) :trial trial
                  :target (pichat-changes--call checkout "log" "--no-graph" "-r" "@"
                                                "-T" "change_id.short(8)")
                  :files files
                  :conflicts (seq-intersection (pichat-changes--conflicts checkout trial) files)
                  :since (pichat-changes--jj-lines checkout "diff" "--name-only" "--from"
                                                   (plist-get workspace :base) "--to" "@")
                  :diff (pichat-changes--bounded-diff
                         checkout (append (list "diff" "--git" "-r" trial "--") paths)
                         (format "the changes of workspace %s" (plist-get workspace :name)))))
        (error (ignore-errors (pichat-changes-workspace-drop-trial
                               (list :checkout (plist-get checkout :root) :trial trial)))
               (signal (car err) (cdr err)))))))

(defun pichat-changes-workspace-drop-trial (trial)
  "Abandon TRIAL from `pichat-changes-workspace-trial'; nothing is taken."
  (pichat-changes--call (list :vcs 'jj :root (plist-get trial :checkout))
                        "abandon" (format "present(%s)" (plist-get trial :trial))))

(defun pichat-changes-workspace-take (trial)
  "Take the files of TRIAL into the working-copy commit of its checkout.
TRIAL comes from `pichat-changes-workspace-trial'.  jj squashes them
into the working-copy commit, keeping its description, and updates the
checkout's files; edits made there since the trial are recorded first
and kept.  The trial is abandoned; the workspace keeps its edits.
Return the files of the working-copy commit that now hold conflicts."
  (let ((checkout (list :vcs 'jj :root (plist-get trial :checkout)))
        (id (plist-get trial :trial)))
    (unwind-protect
        (apply #'pichat-changes--call checkout :snapshot "squash" "--from" id "--into" "@"
               "--use-destination-message" "--"
               (mapcar #'pichat-changes--jj-file (plist-get trial :files)))
      (pichat-changes-workspace-drop-trial trial))
    (pichat-changes--conflicts checkout "@")))

(provide 'pichat-changes)
;;; pichat-changes.el ends here
