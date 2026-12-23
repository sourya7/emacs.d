;;; pichat-test-api-boundary.el --- Private names stay in their module -*- lexical-binding: t; -*-

;;; Commentary:

;; A double-dash name is private to its module (see "Dependency direction"
;; in ARCHITECTURE.md).  These tests read the package sources and fail when
;; a file uses a private name that another module defines.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'pichat-test-support)

(defconst pichat-test-api-boundary--modules
  '((chat "pichat-chat" "pichat-chat-input" "pichat-chat-queue"
          "pichat-chat-request" "pichat-chat-navigation" "pichat-chat-tool-ui" "pichat-chat-user-ui"
          "pichat-attachments")
    (jobs "pichat-job-core" "pichat-job-executor" "pichat-job-launch"
          "pichat-job-followup" "pichat-job-schedule" "pichat-job-conversation"
          "pichat-jobs" "pichat-job-schedule-ui" "pichat-job-tools"
          "pichat-job-definition" "pichat-job-import" "pichat-job-definition-ui"
          "pichat-job-workspace" "pichat-job-task")
    (launch "pichat" "pichat-presets" "pichat-reconfigure")
    (code-runs "pichat-artifacts" "pichat-artifact-runner"
               "pichat-artifact-mermaid" "pichat-artifact-result"
               "pichat-artifact-elisp")
    (diagnostics "pichat-diagnostic" "pichat-chat-diagnostics"
                 "pichat-diagnostics-report" "pichat-debug")
    (manager "pichat-session-manager" "pichat-session-manager-actions")
    (tools "pichat-tools" "pichat-tool-selection" "pichat-tool-discovery"
           "pichat-tool-picker" "pichat-tool-runtime" "pichat-mcp-discovery")
    (transport "pichat-transport" "pichat-startup-cache"))
  "Modules of several files, which may share private names.
Every other file is a module of its own.  The list in ARCHITECTURE.md
must name the same files.")

(defun pichat-test-api-boundary--documented-modules ()
  "Return the file lists of the modules ARCHITECTURE.md names.
Each list holds base names without extension, in documented order."
  (with-temp-buffer
    (insert-file-contents
     (expand-file-name "ARCHITECTURE.md" pichat-test-pichat-directory))
    (goto-char (point-min))
    (re-search-forward "except these modules of several files")
    (forward-paragraph)
    (let ((end (save-excursion (forward-paragraph) (point)))
          modules)
      (while (re-search-forward "^- " end t)
        (let ((item-end (save-excursion
                          (if (re-search-forward "^- " end t)
                              (match-beginning 0)
                            end)))
              files)
          (while (re-search-forward "`\\(pichat[[:alnum:]-]*\\)\\.el`"
                                    item-end t)
            (push (match-string 1) files))
          (push (nreverse files) modules)
          (goto-char item-end)))
      (nreverse modules))))

(defun pichat-test-api-boundary--module (file)
  "Return the module of package FILE, a base name without extension."
  (or (car (cl-find-if (lambda (module) (member file (cdr module)))
                       pichat-test-api-boundary--modules))
      file))

(defconst pichat-test-api-boundary--definition
  (concat "^[ \t]*(\\(?:cl-\\)?\\(?:defun\\|defmacro\\|defsubst\\|defvar-local"
          "\\|defvar\\|defcustom\\|defconst\\|defgeneric\\|defmethod\\|defstruct"
          "\\|define-inline\\|define-derived-mode\\|define-minor-mode"
          "\\|transient-define-[a-z]+\\)\\*?[ \t\n]+(?\\(pichat[[:alnum:]-]*\\)")
  "Regexp matching a definition; group 1 is the defined name.")

(defun pichat-test-api-boundary--files ()
  "Return the package's Lisp files."
  (directory-files (file-name-directory (locate-library "pichat"))
                   t "\\`pichat.*\\.el\\'"))

(defun pichat-test-api-boundary--definitions (files)
  "Return a table from each name FILES define to the defining modules.
A struct also defines its accessors, so its name maps as a prefix."
  (let ((names (make-hash-table :test #'equal)) prefixes)
    (dolist (file files)
      (let ((module (pichat-test-api-boundary--module (file-name-base file))))
        (with-temp-buffer
          (insert-file-contents file)
          (goto-char (point-min))
          (while (re-search-forward pichat-test-api-boundary--definition nil t)
            (let ((name (match-string 1)))
              ;; (defvar NAME) only declares a variable defined elsewhere.
              (unless (and (string-match-p "(defvar[ \t]" (match-string 0))
                           (looking-at "[ \t]*)"))
                (push module (gethash name names))
                (when (string-match-p "defstruct" (match-string 0))
                  (push (cons name module) prefixes))))))))
    (cons names prefixes)))

(defun pichat-test-api-boundary--violations (&optional files)
  "Return (FILE LINE NAME) for each private name used outside its module.
FILES defaults to the package's Lisp files."
  (let* ((files (or files (pichat-test-api-boundary--files)))
         (definitions (pichat-test-api-boundary--definitions files))
         (names (car definitions))
         (prefixes (cdr definitions))
         violations)
    (dolist (file files)
      (let ((module (pichat-test-api-boundary--module (file-name-base file))))
        (with-temp-buffer
          (insert-file-contents file)
          (goto-char (point-min))
          (while (re-search-forward
                  "\\_<\\(pichat[[:alnum:]-]*--[[:alnum:]-]+\\)\\_>" nil t)
            (let* ((name (match-string 1))
                   (owners
                    (or (gethash name names)
                        (mapcar #'cdr
                                (cl-remove-if-not
                                 (lambda (prefix)
                                   (string-prefix-p (concat (car prefix) "-") name))
                                 prefixes)))))
              (when (and owners (not (member module owners)))
                (push (list (file-name-nondirectory file)
                            (line-number-at-pos (match-beginning 1))
                            name)
                      violations)))))))
    (nreverse violations)))

(ert-deftest pichat-api-boundary-private-names-stay-in-their-module ()
  (should (equal nil (pichat-test-api-boundary--violations))))

(ert-deftest pichat-api-boundary-modules-match-architecture-doc ()
  (let ((files (apply #'append
                      (mapcar #'cdr pichat-test-api-boundary--modules))))
    ;; Each file belongs to one module only.
    (should (equal files (delete-dups (copy-sequence files))))
    ;; Every listed file exists.
    (should (equal nil (cl-remove-if
                        (lambda (file)
                          (file-exists-p
                           (expand-file-name (concat file ".el")
                                             pichat-test-pichat-directory)))
                        files))))
  (should (equal (mapcar #'cdr pichat-test-api-boundary--modules)
                 (pichat-test-api-boundary--documented-modules))))

(ert-deftest pichat-api-boundary-scan-detects-a-private-name-from-another-module ()
  (pichat-test-with-temp-dir dir
    (let ((file (expand-file-name "pichat-api-boundary-probe.el" dir)))
      (with-temp-file file
        (insert "(defun pichat-api-boundary-probe ()\n"
                "  (pichat-chat--input-text))\n"))
      (should (equal (list (list "pichat-api-boundary-probe.el" 2
                                 "pichat-chat--input-text"))
                     (pichat-test-api-boundary--violations
                      (cons file (pichat-test-api-boundary--files))))))))

(provide 'pichat-test-api-boundary)
;;; pichat-test-api-boundary.el ends here
