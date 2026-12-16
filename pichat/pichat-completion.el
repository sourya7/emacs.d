;;; pichat-completion.el --- PiChat minibuffer completion -*- lexical-binding: t; -*-

;;; Commentary:

;; Completion categories and input histories shared by PiChat's minibuffer
;; readers.  A category names the kind of object a reader offers, so
;; Marginalia, Embark and `completion-category-overrides' can recognize its
;; candidates.  A history variable makes M-p work and lets `savehist' keep
;; the inputs.  Readers of fixed choices (modes, units, approval answers)
;; and confirmations use neither.  This module depends on no other PiChat
;; module.

;;; Code:

(require 'cl-lib)

(defvar pichat-model-history nil
  "Minibuffer history of Pi model IDs, as provider/model.")

(defvar pichat-model-search-history nil
  "Minibuffer history of Pi model list searches.")

(defvar pichat-preset-history nil
  "Minibuffer history of preset names chosen outside the launcher.")

(defvar pichat-preset-name-history nil
  "Minibuffer history of names given to saved presets.")

(defvar pichat-target-history nil
  "Minibuffer history of runtime target names.")

(defvar pichat-thinking-history nil
  "Minibuffer history of Pi thinking levels chosen in the launcher.")

(defvar pichat-runtime-history nil
  "Minibuffer history of chats chosen as a runtime destination.")

(defvar pichat-job-history nil
  "Minibuffer history of saved jobs chosen by name.")

(defvar pichat-job-run-history nil
  "Minibuffer history of job runs and run chains chosen by name.")

(defvar pichat-job-name-history nil
  "Minibuffer history of job names typed in the job editor.")

(defvar pichat-job-input-history nil
  "Minibuffer history of run input given to jobs.")

(defvar pichat-job-input-prompt-history nil
  "Minibuffer history of run input prompts declared by jobs.")

(defvar pichat-job-workspace-history nil
  "Minibuffer history of workspaces chosen for one job run.")

(defvar pichat-job-note-history nil
  "Minibuffer history of inspection notes that release a job run.")

(defvar pichat-job-age-history nil
  "Minibuffer history of ages, in days, used to mark old job runs.")

(defvar pichat-subagent-question-history nil
  "Minibuffer history of questions asked with `pichat-subagent-ask'.")

(defvar pichat-session-name-history nil
  "Minibuffer history of Pi session names.")

(defvar pichat-session-search-history nil
  "Minibuffer history of Session History searches.")

(defvar pichat-saved-session-history nil
  "Minibuffer history of saved Pi sessions chosen by file.")

(defvar pichat-command-history nil
  "Minibuffer history of Pi slash commands chosen in the picker.")

(defvar pichat-command-arguments-history nil
  "Minibuffer history of arguments given to Pi slash commands.")

(defvar pichat-extension-history nil
  "Minibuffer history of extensions added in the launcher's Extensions list.")

(defvar pichat-extension-input-history nil
  "Minibuffer history of text entered when a Pi extension asks for input.")

(cl-defun pichat-completing-read (prompt collection category
                                         &key annotation require-match
                                         initial history default)
  "Read one of COLLECTION with PROMPT and return the chosen string.
CATEGORY is the completion category of the candidates.  ANNOTATION, when
non-nil, is a function of one candidate returning a string shown after it,
or nil.  REQUIRE-MATCH, INITIAL, HISTORY and DEFAULT are passed to
`completing-read' as REQUIRE-MATCH, INITIAL-INPUT, HIST and DEF."
  (let ((completion-extra-properties
         (append (list :category category)
                 (and annotation (list :annotation-function annotation)))))
    (completing-read prompt collection nil require-match initial history
                     default)))

(defun pichat-completion-annotation (&rest parts)
  "Return non-blank string PARTS joined as one candidate annotation, or nil.
The result starts with two spaces, so it stays apart from the candidate."
  (when-let* ((parts (cl-remove-if-not
                      (lambda (part)
                        (and (stringp part)
                             (string-match-p "[^[:space:]]" part)))
                      parts)))
    (concat "  " (mapconcat #'identity parts " · "))))

(provide 'pichat-completion)
;;; pichat-completion.el ends here
