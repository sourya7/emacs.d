;;; pichat-approval.el --- Approval policies for PiChat Emacs tools -*- lexical-binding: t; -*-

;;; Commentary:

;; Store and resolve approval rules for Emacs-defined tools.  Tool callers
;; use the policy to decide whether a call can proceed or needs a prompt.

;;; Code:

(require 'cl-lib)

(defcustom pichat-approval-policy-file
  (locate-user-emacs-file "pichat-approvals.el")
  "File storing persistent approval rules for Emacs-defined tools."
  :type 'file
  :group 'pichat)

(defvar pichat-approval-rules nil
  "Durable approval rules as alist of (TOOL-NAME . DECISION).")

(defconst pichat-approval-arguments-limit 300
  "Maximum characters of raw arguments shown in an approval prompt.")

(defconst pichat-approval-choices '("Allow once" "Always allow" "Deny")
  "Approval prompt choices in display order.  Only *Always allow* stores a rule.")

(defun pichat-approval--choices-table (choices)
  "Return a completion table for CHOICES that preserves their display order."
  (lambda (string predicate action)
    (if (eq action 'metadata)
        '(metadata
          (category . pichat-approval-choice)
          (display-sort-function . identity)
          (cycle-sort-function . identity))
      (complete-with-action action choices string predicate))))

(defun pichat-approval-load ()
  "Load valid approval rules from `pichat-approval-policy-file'.
Missing, empty, or malformed policy data safely resets to ask-by-default."
  (setq pichat-approval-rules nil)
  (when (file-exists-p pichat-approval-policy-file)
    (condition-case nil
        (with-temp-buffer
          (insert-file-contents pichat-approval-policy-file)
          (let ((rules (read (current-buffer))))
            (when (and (listp rules)
                       (cl-every (lambda (rule)
                                   (and (consp rule)
                                        (stringp (car rule))
                                        (memq (cdr rule) '(allow deny ask))))
                                 rules))
              (setq pichat-approval-rules rules))))
      (error nil))))

(defun pichat-approval-save ()
  "Persist approval rules with an atomic same-directory replacement."
  (let* ((directory (or (file-name-directory pichat-approval-policy-file)
                        default-directory))
         (prefix (expand-file-name ".pichat-approvals-" directory))
         temporary)
    (make-directory directory t)
    (unwind-protect
        (progn
          (setq temporary (make-temp-file prefix))
          (with-temp-file temporary
            (prin1 pichat-approval-rules (current-buffer)))
          (set-file-modes temporary #o600)
          (rename-file temporary pichat-approval-policy-file t)
          (setq temporary nil))
      (when (and temporary (file-exists-p temporary))
        (delete-file temporary)))))

(defun pichat-approval-decision (tool-name)
  "Return the stored decision for TOOL-NAME: `allow', `deny' or `ask'."
  (pcase (cdr (assoc tool-name pichat-approval-rules))
    ('allow 'allow)
    ('deny 'deny)
    (_ 'ask)))

(defun pichat-approval-set (tool-name decision)
  "Set TOOL-NAME approval DECISION."
  (setf (alist-get tool-name pichat-approval-rules nil nil #'equal) decision)
  (pichat-approval-save))

(defun pichat-approval-resolve (tool-name mutating-p)
  "Resolve TOOL-NAME policy without prompting.
Return the stored rule, `allow' or `deny', if there is one.  Otherwise
return `ask' if MUTATING-P is non-nil, or `allow' if the tool only reads."
  (pichat-approval-load)
  (pcase (pichat-approval-decision tool-name)
    ('allow (if (eq mutating-p 'once) 'ask 'allow))
    ('deny 'deny)
    (_ (if mutating-p 'ask 'allow))))

(defun pichat-approval--arguments-text (params)
  "Return PARAMS printed on one line in `pichat-approval-arguments-limit' chars.
A cut text ends with a marker counting the omitted characters."
  (let ((text (replace-regexp-in-string
               "[[:cntrl:]]+" " "
               (let ((print-escape-newlines t)
                     (print-length nil)
                     (print-level nil))
                 (prin1-to-string params))))
        (limit pichat-approval-arguments-limit))
    (if (<= (length text) limit)
        text
      ;; The marker is at most 30 characters; keep the whole within LIMIT.
      (let ((kept (- limit 30)))
        (format "%s… [%d more characters]"
                (substring text 0 kept) (- (length text) kept))))))

(defun pichat-approval-format-prompt (tool-name params &optional summary)
  "Return the minibuffer prompt string for TOOL-NAME with PARAMS.
When SUMMARY is a cons (:question . TEXT) with a nonblank string TEXT,
return TEXT as a complete prompt ending with a single space, without
repeating TOOL-NAME, raw PARAMS or \"Allow?\".  When SUMMARY is a
string, put it first and append the generic wording with bounded raw
PARAMS.  Otherwise return the generic wording alone."
  (let* ((summary (if (functionp summary) (funcall summary) summary))
         (question (and (consp summary)
                        (eq (car summary) :question)
                        (stringp (cdr summary))
                        (let ((text (string-trim (cdr summary))))
                          (and (not (string-empty-p text)) text)))))
    (if question
        (concat question " ")
      (format "%sEmacs tool %s, arguments %s. Allow? "
              (if (stringp summary) (format "%s — " summary) "")
              tool-name (pichat-approval--arguments-text params)))))

(defun pichat-approval-prompt (tool-name params &optional summary)
  "Prompt for mutating TOOL-NAME with PARAMS; return non-nil to run it.
Optional SUMMARY is the tool's one-line description of this call, a
\=(:question . TEXT) complete prompt, or a function returning either; see
`pichat-approval-format-prompt'.
The visible choice order preserves `pichat-approval-choices', and the
default choice is *Allow once* (never *Always allow*).
Only *Always allow* stores a rule.  Quitting the prompt means *Deny*."
  (let* ((choices pichat-approval-choices)
         (default (if (member "Allow once" choices) "Allow once" "Deny"))
         (choice
          (condition-case nil
              (completing-read
               (pichat-approval-format-prompt tool-name params summary)
               (pichat-approval--choices-table choices)
               nil t nil nil default)
            (quit "Deny"))))
    (pcase choice
      ("Allow once" t)
      ("Always allow" (pichat-approval-set tool-name 'allow) t)
      (_ nil))))

(defun pichat-approval-approve-p (tool-name mutating-p &optional params summary)
  "Return non-nil if the call to Emacs-defined TOOL-NAME is approved.
If no rule is stored and MUTATING-P is non-nil, ask the user and show
PARAMS and optional SUMMARY.  Without a rule, read-only tools are allowed."
  (pcase (pichat-approval-resolve tool-name mutating-p)
    ('allow t)
    ('deny nil)
    (_ (let ((pichat-approval-choices
              (if (eq mutating-p 'once)
                  (remove "Always allow" pichat-approval-choices)
                pichat-approval-choices)))
         (pichat-approval-prompt tool-name params summary)))))

(provide 'pichat-approval)
;;; pichat-approval.el ends here
