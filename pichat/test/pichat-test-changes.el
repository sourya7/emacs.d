;;; pichat-test-changes.el --- A repository's changes as one bounded diff -*- lexical-binding: t; -*-

;;; Commentary:

;; `pichat-changes-capture' with the real jj and Git in temporary
;; repositories: what each scope compares, which files it names, and what
;; it refuses before anything starts.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'pichat-test-support)
(require 'pichat-changes)

(defun pichat-test-changes-git (directory)
  "Make a Git repository in DIRECTORY with a feature branch; return its root.
main has a.txt; branch feature adds b.txt; the working tree changes
a.txt, adds c d.txt to the index and leaves u.txt untracked."
  (should (executable-find "git"))
  (make-directory directory t)
  (let ((root (file-name-as-directory (file-truename directory))))
    (pichat-test-git root "init" "-q" "-b" "main")
    (pichat-test-write-file root "a.txt" "a\n")
    (pichat-test-git root "add" "a.txt")
    (pichat-test-git root "commit" "-q" "-m" "one")
    (pichat-test-git root "switch" "-q" "-c" "feature")
    (pichat-test-write-file root "b.txt" "b\n")
    (pichat-test-git root "add" "b.txt")
    (pichat-test-git root "commit" "-q" "-m" "two")
    (pichat-test-write-file root "a.txt" "a\nworking edit\n")
    (pichat-test-write-file root "c d.txt" "spaced\n")
    (pichat-test-git root "add" "c d.txt")
    (pichat-test-write-file root "u.txt" "untracked\n")
    root))

(defun pichat-test-changes-jj (directory)
  "Make a jj repository in DIRECTORY with trunk main; return its root.
main has a.txt; a later commit adds b.txt; the working change @ edits
a.txt and adds \"q\\\"uote.txt\"."
  (should (executable-find "jj"))
  (make-directory directory t)
  (let ((root (file-name-as-directory (file-truename directory))))
    (pichat-test-jj root "git" "init")
    (pichat-test-write-file root "a.txt" "a\n")
    (pichat-test-jj root "commit" "-m" "one")
    (pichat-test-jj root "bookmark" "create" "main" "-r" "@-")
    (pichat-test-jj root "config" "set" "--repo" "revset-aliases.\"trunk()\"" "main")
    (pichat-test-write-file root "b.txt" "b\n")
    (pichat-test-jj root "commit" "-m" "two")
    (pichat-test-write-file root "a.txt" "a\nworking edit\n")
    (pichat-test-write-file root "q\"uote.txt" "quoted\n")
    root))

(defun pichat-test-changes-error (thunk pattern)
  "Assert THUNK signals a `user-error' matching PATTERN."
  (let ((err (should-error (funcall thunk) :type 'user-error)))
    (ert-info ((cadr err))
      (should (string-match-p pattern (cadr err))))))

(defun pichat-test-changes-processes ()
  "Return the capture processes still alive."
  (seq-filter (lambda (process) (string-prefix-p "pichat-changes" (process-name process)))
              (process-list)))

(ert-deftest pichat-changes-git-working-change-is-uncommitted-edits-against-head ()
  (pichat-test-with-temp-dir directory
    (pichat-test-with-vcs-environment
      (let* ((root (pichat-test-changes-git directory))
             (head (string-trim (pichat-test-git root "rev-parse" "HEAD")))
             (_ (make-directory (expand-file-name "sub/" root)))
             (changes (pichat-changes-capture (expand-file-name "sub/" root) 'working))
             (diff (plist-get changes :diff)))
        (should (eq 'git (plist-get changes :vcs)))
        (should (equal root (plist-get changes :root)))
        (should (equal '("a.txt" "c d.txt") (plist-get changes :files)))
        (should (equal (format "the uncommitted Git changes against HEAD (%s), 2 files"
                               (substring head 0 12))
                       (pichat-changes-description changes)))
        (should (= 1 (plist-get changes :untracked)))
        (should (string-match-p "^\\+working edit$" diff))
        (should (string-match-p "^\\+\\+\\+ b/c d.txt\t?$" diff))
        ;; The committed branch work and untracked files are not in it.
        (should-not (string-match-p "b\\.txt\\|untracked" diff))))))

(ert-deftest pichat-changes-git-branch-is-everything-since-the-fork-point ()
  (pichat-test-with-temp-dir directory
    (pichat-test-with-vcs-environment
      (let* ((root (pichat-test-changes-git directory))
             (fork (string-trim (pichat-test-git root "rev-parse" "main")))
             (changes (pichat-changes-capture root 'branch))
             (diff (plist-get changes :diff)))
        (should (equal '("a.txt" "b.txt" "c d.txt") (plist-get changes :files)))
        (should (string-prefix-p
                 (format "the Git changes since main (fork point %s), uncommitted included"
                         (substring fork 0 12))
                 (pichat-changes-description changes)))
        (should (string-match-p "^\\+b$" diff))
        (should (string-match-p "^\\+working edit$" diff))
        ;; Chosen files limit both the diff and its file list, literally.
        (let ((chosen (pichat-changes-capture root 'branch '("c d.txt"))))
          (should (equal '("c d.txt") (plist-get chosen :files)))
          (should (plist-get chosen :chosen))
          (should (string-suffix-p "1 file chosen" (pichat-changes-description chosen)))
          (should-not (string-match-p "working edit\\|^\\+b$" (plist-get chosen :diff))))
        (should (equal '("a.txt" "b.txt" "c d.txt") (pichat-changes-files root 'branch)))
        ;; origin/HEAD, when set, is trunk before any local branch.
        (pichat-test-git root "update-ref" "refs/remotes/origin/main" "feature")
        (pichat-test-git root "symbolic-ref" "refs/remotes/origin/HEAD" "refs/remotes/origin/main")
        (should (string-prefix-p "the Git changes since origin/main"
                                 (plist-get (pichat-changes-capture root 'branch)
                                            :description)))))))

(ert-deftest pichat-changes-jj-working-change-is-the-working-copy-commit ()
  (pichat-test-with-temp-dir directory
    (pichat-test-with-vcs-environment
      (let* ((root (pichat-test-changes-jj directory))
             (changes (pichat-changes-capture root 'working))
             (commit (string-trim (pichat-test-jj root "log" "--no-graph" "--ignore-working-copy"
                                                  "-r" "@" "-T" "commit_id")))
             (diff (plist-get changes :diff)))
        (should (eq 'jj (plist-get changes :vcs)))
        (should (equal '("a.txt" "q\"uote.txt") (plist-get changes :files)))
        ;; jj recorded the working copy; the description names that commit.
        (should (string-match-p (regexp-quote (substring commit 0 12))
                                (plist-get changes :description)))
        (should (string-prefix-p "the jj working change " (plist-get changes :description)))
        (should (= 0 (plist-get changes :untracked)))
        (should (string-match-p "^\\+working edit$" diff))
        (should (string-match-p "^\\+quoted$" diff))
        (should-not (string-match-p "^\\+b$" diff))
        ;; A file name with a quote matches only that file.
        (let ((chosen (pichat-changes-capture root 'working '("q\"uote.txt"))))
          (should (equal '("q\"uote.txt") (plist-get chosen :files)))
          (should-not (string-match-p "working edit" (plist-get chosen :diff))))))))

(ert-deftest pichat-changes-jj-branch-starts-at-the-fork-point-with-trunk ()
  (pichat-test-with-temp-dir directory
    (pichat-test-with-vcs-environment
      (let* ((root (pichat-test-changes-jj directory))
             (changes (pichat-changes-capture root 'branch)))
        (should (equal '("a.txt" "b.txt" "q\"uote.txt") (plist-get changes :files)))
        (should (string-prefix-p "the jj changes since main (fork point "
                                 (plist-get changes :description)))
        (should (string-match-p "^\\+b$" (plist-get changes :diff)))
        ;; Without a trunk bookmark nothing is substituted for it.
        (pichat-test-jj root "config" "unset" "--repo" "revset-aliases.\"trunk()\"")
        (pichat-test-changes-error (lambda () (pichat-changes-capture root 'branch))
                                   "trunk() names no bookmark")))))

(ert-deftest pichat-changes-refuses-what-cannot-be-shared-before-anything-starts ()
  (pichat-test-with-temp-dir directory
    (pichat-test-with-vcs-environment
      ;; No repository, and a Git repository without commits.
      (pichat-test-changes-error (lambda () (pichat-changes-capture directory 'working))
                                 "in no jj or Git repository")
      (pichat-test-git directory "init" "-q" "-b" "main")
      (pichat-test-changes-error (lambda () (pichat-changes-capture directory 'working))
                                 "no commit yet")
      (pichat-test-write-file directory "a.txt" "a\n")
      (pichat-test-git directory "add" "a.txt")
      (pichat-test-git directory "commit" "-q" "-m" "one")
      ;; A clean working tree has no diff.
      (pichat-test-changes-error (lambda () (pichat-changes-capture directory 'working))
                                 "\\`Nothing changed in the uncommitted Git changes")
      (pichat-test-changes-error (lambda () (pichat-changes-files directory 'working))
                                 "\\`Nothing changed")
      ;; Too large: stopped while reading, nothing left running.
      (pichat-test-write-file directory "a.txt" (make-string 5000 ?x))
      (let ((pichat-changes-max-diff 1000))
        (pichat-test-changes-error (lambda () (pichat-changes-capture directory 'working))
                                   "more than 1000 characters (.pichat-changes-max-diff.)"))
      (should-not (pichat-test-changes-processes))
      ;; Text that is not UTF-8.
      (let ((coding-system-for-write 'no-conversion))
        (write-region (unibyte-string ?a #xe9 ?\n) nil (expand-file-name "a.txt" directory)
                      nil 'silent))
      (pichat-test-changes-error (lambda () (pichat-changes-capture directory 'working))
                                 "not UTF-8 text")
      ;; A binary file appears by name only.
      (pichat-test-write-file directory "a.txt" "a\nb\n")
      (let ((coding-system-for-write 'no-conversion))
        (write-region (unibyte-string 0 1 2) nil (expand-file-name "b.bin" directory) nil 'silent))
      (pichat-test-git directory "add" "b.bin")
      (let ((changes (pichat-changes-capture directory 'working)))
        (should (= 1 (plist-get changes :binary)))
        (should (string-match-p "^Binary files /dev/null and b/b.bin differ$"
                                (plist-get changes :diff))))
      ;; A remote directory is not read.
      (pichat-test-changes-error (lambda () (pichat-changes-capture "/ssh:host:/repo/" 'working))
                                 "remote project"))))

(ert-deftest pichat-changes-stops-a-command-that-does-not-finish ()
  (pichat-test-with-temp-dir directory
    (let ((bin (expand-file-name "bin/" directory))
          (repo (expand-file-name "repo/" directory)))
      (make-directory bin t)
      (make-directory (expand-file-name ".git" repo) t)
      (pichat-test-write-file bin "git" "#!/bin/sh\nexec sleep 30\n")
      (set-file-modes (expand-file-name "git" bin) #o700)
      (let ((exec-path (cons bin exec-path))
            (pichat-changes--timeout 0.3))
        (pichat-test-changes-error
         (lambda () (pichat-changes--run (list :vcs 'git :root repo) '("diff")))
         "did not finish within"))
      (should-not (pichat-test-changes-processes))
      ;; A failing command is reported with its first error line.
      (pichat-test-write-file bin "git" "#!/bin/sh\necho 'fatal: broken' >&2\nexit 3\n")
      (let ((exec-path (cons bin exec-path)))
        (pichat-test-changes-error
         (lambda () (pichat-changes--run (list :vcs 'git :root repo) '("diff")))
         "\\`git diff failed: fatal: broken\\'")
        ;; A missing HEAD is reported as such, not as a failed command.
        (pichat-test-changes-error (lambda () (pichat-changes-capture repo 'working))
                                   "no commit yet"))
      (should-not (pichat-test-changes-processes)))))

;;; Separate workspaces

(defun pichat-test-changes-jj-commits (root)
  "Return the visible commits of jj repository ROOT, without recording it.
Each is a line: change ID, divergence and working copies."
  (split-string (pichat-test-jj root "log" "--no-graph" "--ignore-working-copy" "-r" "all()"
                                "-T" (concat "change_id ++ \" \" ++ if(divergent, \"divergent\", \"-\")"
                                             " ++ \" \" ++ working_copies ++ \"\\n\""))
                "\n" t))

(defun pichat-test-changes-jj-workspaces (root)
  "Return the names of the workspaces of jj repository ROOT."
  (split-string (pichat-test-jj root "workspace" "list" "--ignore-working-copy"
                                "-T" "name ++ \"\\n\"")
                "\n" t))

(defun pichat-test-changes-read (directory file)
  "Return the text of FILE in DIRECTORY."
  (with-temp-buffer
    (insert-file-contents (expand-file-name file directory))
    (buffer-string)))

(ert-deftest pichat-changes-workspace-holds-the-recorded-files-and-leaves-the-checkout ()
  (pichat-test-with-temp-dir directory
    (pichat-test-with-vcs-environment
      (let* ((root (pichat-test-changes-jj (expand-file-name "repo/" directory)))
             (changes (pichat-changes-capture root 'working))
             (change (string-trim (pichat-test-jj root "log" "--no-graph" "--ignore-working-copy"
                                                  "-r" "@" "-T" "change_id")))
             (commits (pichat-test-changes-jj-commits root))
             (target (expand-file-name "ws/one/" directory)))
        (should (equal (string-trim (pichat-test-jj root "log" "--no-graph" "--ignore-working-copy"
                                                    "-r" "@" "-T" "commit_id"))
                       (plist-get changes :commit)))
        ;; The user edits after the capture; the workspace has the files
        ;; as recorded, the user's checkout keeps the edit.
        (pichat-test-write-file root "a.txt" "a\nlater edit\n")
        (let ((workspace (pichat-changes-workspace-add changes target "pichat-one")))
          (should (equal target (plist-get workspace :directory)))
          (should (equal "a\nworking edit\n" (pichat-test-changes-read target "a.txt")))
          (should (equal "quoted\n" (pichat-test-changes-read target "q\"uote.txt")))
          (should (equal "b\n" (pichat-test-changes-read target "b.txt")))
          (should (equal "a\nlater edit\n" (pichat-test-changes-read root "a.txt")))
          (should (equal '("default" "pichat-one") (pichat-test-changes-jj-workspaces root)))
          ;; The user's change neither diverges nor gains a child.
          (should (equal change (string-trim (pichat-test-jj root "log" "--no-graph" "-r" "@"
                                                             "-T" "change_id"))))
          (should-not (seq-some (lambda (line) (string-match-p " divergent " line))
                                (pichat-test-changes-jj-commits root)))
          (should (equal "" (pichat-test-jj root "log" "--no-graph" "--ignore-working-copy"
                                            "-r" "children(@)" "-T" "change_id")))
          (should-not (pichat-changes-workspace-changed workspace))
          ;; An edit in the workspace keeps it, with the reason.
          (pichat-test-write-file target "new.txt" "made by a run\n")
          (should (equal "new.txt changed" (pichat-changes-workspace-remove workspace)))
          (should (file-directory-p target))
          (should (member "pichat-one" (pichat-test-changes-jj-workspaces root)))
          ;; Unchanged again, it goes, and with it its commit.
          (delete-file (expand-file-name "new.txt" target))
          (should-not (pichat-changes-workspace-remove workspace))
          (should-not (file-exists-p target))
          (should (equal '("default") (pichat-test-changes-jj-workspaces root)))
          ;; Only the user's later edit, recorded by jj, rewrote a commit.
          (should (equal (length commits) (length (pichat-test-changes-jj-commits root))))
          (should (equal "a\nlater edit\n" (pichat-test-changes-read root "a.txt"))))
        ;; Neither a directory inside the repository nor Git changes.
        (pichat-test-changes-error
         (lambda () (pichat-changes-workspace-add changes (expand-file-name "in/" root) "in"))
         "inside the repository")
        (should-not (file-exists-p (expand-file-name "in/" root)))
        (let ((git (pichat-test-changes-git (expand-file-name "git/" directory))))
          (pichat-test-changes-error
           (lambda () (pichat-changes-workspace-add (pichat-changes-capture git 'working)
                                                    (expand-file-name "ws/git/" directory) "g"))
           "Only jj changes"))
        (should-not (pichat-test-changes-processes))))))

(ert-deftest pichat-changes-workspace-that-cannot-be-made-leaves-nothing ()
  (pichat-test-with-temp-dir directory
    (pichat-test-with-vcs-environment
      (let* ((root (pichat-test-changes-jj (expand-file-name "repo/" directory)))
             (changes (pichat-changes-capture root 'working))
             (target (expand-file-name "ws/one/" directory)))
        ;; Restoring the recorded commit fails after the workspace exists.
        (let ((call (symbol-function 'pichat-changes--call)))
          (cl-letf (((symbol-function 'pichat-changes--call)
                     (lambda (repository &rest arguments)
                       (if (member "restore" arguments)
                           (user-error "jj restore failed: broken")
                         (apply call repository arguments)))))
            (pichat-test-changes-error
             (lambda () (pichat-changes-workspace-add changes target "pichat-one"))
             "restore failed")))
        (should-not (file-exists-p target))
        (should (equal '("default") (pichat-test-changes-jj-workspaces root)))
        ;; An existing directory is refused before jj runs.
        (make-directory target t)
        (pichat-test-changes-error
         (lambda () (pichat-changes-workspace-add changes target "pichat-one"))
         "already exists")
        (should (equal '("default") (pichat-test-changes-jj-workspaces root)))))))

;;; Trying changes in a workspace

(defun pichat-test-changes-lines (count &rest replacements)
  "Return COUNT numbered lines, with REPLACEMENTS as (N . TEXT) pairs."
  (mapconcat (lambda (n) (concat (or (cdr (assq n replacements)) (number-to-string n)) "\n"))
             (number-sequence 1 count) ""))

(defun pichat-test-changes-jj-try (directory)
  "Make a jj repository in DIRECTORY for trying changes; return its root.
Its working change edits line 2 of the 8 lines of a.txt."
  (should (executable-find "jj"))
  (make-directory directory t)
  (let ((root (file-name-as-directory (file-truename directory))))
    (pichat-test-jj root "git" "init")
    (pichat-test-write-file root "a.txt" (pichat-test-changes-lines 8))
    (pichat-test-jj root "commit" "-m" "one")
    (pichat-test-write-file root "a.txt" (pichat-test-changes-lines 8 '(2 . "2 user")))
    root))

(defun pichat-test-changes-pichat-commits (root)
  "Return the visible commits PiChat made in jj repository ROOT."
  (split-string (pichat-test-jj root "log" "--no-graph" "--ignore-working-copy" "-r"
                                "description(substring:\"PiChat \")"
                                "-T" "change_id ++ \"\\n\"")
                "\n" t))

(defun pichat-test-changes-children (root)
  "Return the change IDs of the children of jj ROOT's working copy, unrecorded."
  (pichat-test-jj root "log" "--no-graph" "--ignore-working-copy"
                  "-r" "children(@)" "-T" "change_id"))

(ert-deftest pichat-changes-working-copy-needs-jj-and-no-diff ()
  (pichat-test-with-temp-dir directory
    (pichat-test-with-vcs-environment
      (let* ((root (pichat-test-changes-jj-try (expand-file-name "repo/" directory))))
        ;; A clean working change is fine: a try needs a checkout, not a diff.
        (pichat-test-jj root "new")
        (let ((copy (pichat-changes-working-copy root)))
          (should (eq 'jj (plist-get copy :vcs)))
          (should (equal root (plist-get copy :root)))
          (should (equal (string-trim (pichat-test-jj root "log" "--no-graph" "--ignore-working-copy"
                                                      "-r" "@" "-T" "commit_id"))
                         (plist-get copy :commit)))
          (should (string-prefix-p "the jj working change " (plist-get copy :description)))
          (should-not (plist-member copy :diff)))
        (let ((git (pichat-test-changes-git (expand-file-name "git/" directory))))
          (pichat-test-changes-error (lambda () (pichat-changes-working-copy git))
                                     "is a Git repository; trying changes needs jj"))
        (pichat-test-changes-error (lambda () (pichat-changes-working-copy directory))
                                   "in no jj or Git repository")))))

(ert-deftest pichat-changes-editable-workspace-collects-edits-in-a-change-of-its-own ()
  (pichat-test-with-temp-dir directory
    (pichat-test-with-vcs-environment
      (let* ((root (pichat-test-changes-jj-try (expand-file-name "repo/" directory)))
             (copy (pichat-changes-working-copy root))
             (change (string-trim (pichat-test-jj root "log" "--no-graph" "--ignore-working-copy"
                                                  "-r" "@" "-T" "change_id")))
             (target (expand-file-name "ws/one/" directory))
             (workspace (pichat-changes-workspace-add copy target "pichat-one" t)))
        (should (plist-get workspace :base))
        (should-not (equal (plist-get workspace :base) (plist-get workspace :change)))
        (should (equal (pichat-test-changes-lines 8 '(2 . "2 user"))
                       (pichat-test-changes-read target "a.txt")))
        ;; The edits are the workspace's own diff, not the user's change.
        (should-not (pichat-changes-workspace-files workspace))
        (should-not (pichat-changes-workspace-changed workspace))
        (pichat-test-write-file target "a.txt" (pichat-test-changes-lines 8 '(2 . "2 user")
                                                                          '(7 . "7 try")))
        (pichat-test-write-file target "new.txt" "new\n")
        (should (equal '("a.txt" "new.txt") (pichat-changes-workspace-files workspace)))
        (let ((diff (pichat-changes-workspace-diff workspace)))
          (should (string-match-p "^\\+7 try$" diff))
          (should-not (string-match-p "^\\+2 user$" diff)))
        (should (equal "a.txt, new.txt changed" (pichat-changes-workspace-changed workspace)))
        ;; The user's change gains no child and does not diverge.
        (should (equal change (string-trim (pichat-test-jj root "log" "--no-graph" "-r" "@"
                                                           "-T" "change_id"))))
        (should (equal "" (pichat-test-changes-children root)))
        ;; Removing it is refused while it holds edits, unless forced; both
        ;; of its commits go.
        (should (equal "a.txt, new.txt changed" (pichat-changes-workspace-remove workspace)))
        (should (= 2 (length (pichat-test-changes-pichat-commits root))))
        (should-not (pichat-changes-workspace-remove workspace t))
        (should-not (file-exists-p target))
        (should (equal '("default") (pichat-test-changes-jj-workspaces root)))
        (should-not (pichat-test-changes-pichat-commits root))
        (should (equal (pichat-test-changes-lines 8 '(2 . "2 user"))
                       (pichat-test-changes-read root "a.txt")))))))

(ert-deftest pichat-changes-taking-merges-the-edits-with-the-users-later-ones ()
  (pichat-test-with-temp-dir directory
    (pichat-test-with-vcs-environment
      (let* ((root (pichat-test-changes-jj-try (expand-file-name "repo/" directory)))
             (copy (pichat-changes-working-copy root))
             (change (string-trim (pichat-test-jj root "log" "--no-graph" "--ignore-working-copy"
                                                  "-r" "@" "-T" "change_id")))
             (one (pichat-changes-workspace-add copy (expand-file-name "ws/one/" directory)
                                                "pichat-one" t))
             (two (pichat-changes-workspace-add copy (expand-file-name "ws/two/" directory)
                                                "pichat-two" t)))
        (pichat-test-jj root "describe" "-m" "my work")
        ;; Two tries edit, one line 7 and a new file, the other line 1.
        (pichat-test-write-file (plist-get one :directory) "a.txt"
                                (pichat-test-changes-lines 8 '(2 . "2 user") '(7 . "7 one")))
        (pichat-test-write-file (plist-get one :directory) "new.txt" "new\n")
        (pichat-test-write-file (plist-get two :directory) "a.txt"
                                (pichat-test-changes-lines 8 '(1 . "1 two") '(2 . "2 user")))
        ;; Meanwhile the user edits line 1.
        (pichat-test-write-file root "a.txt" (pichat-test-changes-lines 8 '(1 . "1 user")
                                                                        '(2 . "2 user")))
        ;; Trial of the first: no conflict, the changed base is named, and
        ;; neither the checkout nor the workspace changes.
        (let ((trial (pichat-changes-workspace-trial one)))
          (should (equal '("a.txt" "new.txt") (plist-get trial :files)))
          (should-not (plist-get trial :conflicts))
          (should (equal '("a.txt") (plist-get trial :since)))
          (should (equal (substring change 0 8) (plist-get trial :target)))
          (should (string-match-p "^\\+7 one$" (plist-get trial :diff)))
          (should-not (string-match-p "^[-+]1 " (plist-get trial :diff)))
          (should (equal (pichat-test-changes-lines 8 '(1 . "1 user") '(2 . "2 user"))
                         (pichat-test-changes-read root "a.txt")))
          (should-not (file-exists-p (expand-file-name "new.txt" root)))
          ;; Dropping it leaves nothing.
          (pichat-changes-workspace-drop-trial trial)
          (should (equal "" (pichat-test-changes-children root))))
        ;; Taking only a.txt merges line 7 with the user's line 1.
        (let ((trial (pichat-changes-workspace-trial one '("a.txt"))))
          (should (equal '("a.txt") (plist-get trial :files)))
          (should-not (string-match-p "new.txt" (plist-get trial :diff)))
          ;; The user saves once more between the trial and the take.
          (pichat-test-write-file root "b.txt" "user file\n")
          (should-not (pichat-changes-workspace-take trial)))
        (should (equal (pichat-test-changes-lines 8 '(1 . "1 user") '(2 . "2 user") '(7 . "7 one"))
                       (pichat-test-changes-read root "a.txt")))
        (should (equal "user file\n" (pichat-test-changes-read root "b.txt")))
        (should-not (file-exists-p (expand-file-name "new.txt" root)))
        (should (equal "my work" (string-trim (pichat-test-jj root "log" "--no-graph" "-r" "@"
                                                              "-T" "description"))))
        (should (equal change (string-trim (pichat-test-jj root "log" "--no-graph" "-r" "@"
                                                           "-T" "change_id"))))
        (should (equal "" (pichat-test-changes-children root)))
        ;; The workspace keeps its edits for inspection.
        (should (equal '("a.txt" "new.txt") (pichat-changes-workspace-files one)))
        ;; The second try's line 1 conflicts with the user's: shown first.
        (let ((trial (pichat-changes-workspace-trial two)))
          (should (equal '("a.txt") (plist-get trial :conflicts)))
          (should (equal (pichat-test-changes-lines 8 '(1 . "1 user") '(2 . "2 user")
                                                    '(7 . "7 one"))
                         (pichat-test-changes-read root "a.txt")))
          (should (equal '("a.txt") (pichat-changes-workspace-take trial))))
        (let ((text (pichat-test-changes-read root "a.txt")))
          (should (string-match-p "<<<<<<<" text))
          (should (string-match-p "^1 user$" text))
          (should (string-match-p "^\\+1 two$" text)))
        (should (equal "" (pichat-test-changes-children root)))
        ;; Refusals: files the try did not change, a try without edits, a
        ;; workspace made for reading.
        (pichat-test-changes-error (lambda () (pichat-changes-workspace-trial one '("b.txt")))
                                   "did not change b.txt")
        (pichat-test-write-file (plist-get two :directory) "a.txt"
                                (pichat-test-changes-lines 8 '(2 . "2 user")))
        (pichat-test-changes-error (lambda () (pichat-changes-workspace-trial two))
                                   "holds no changes")
        (pichat-test-changes-error
         (lambda () (pichat-changes-workspace-trial
                     (pichat-changes-workspace-add copy (expand-file-name "ws/read/" directory)
                                                   "pichat-read")))
         "made for reading")
        (should (equal "" (pichat-test-changes-children root)))
        (should-not (pichat-test-changes-processes))))))

(provide 'pichat-test-changes)
;;; pichat-test-changes.el ends here
