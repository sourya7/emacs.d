;;; pichat-test-approval-tools.el --- Pichat Test Approval Tools -*- lexical-binding: t; -*-

;;; Commentary:

;; Focused PiChat ERT tests loaded by pichat-test.el.

;;; Code:

(require 'pichat-test-support)

;;; Tool bridge unit tests

(ert-deftest pichat-tools-load-does-not-register-demo-tools ()
  ;; Use a fresh Emacs: the suite resets the registry between scenarios.
  (with-temp-buffer
    (let ((status
           (call-process
            (expand-file-name invocation-name invocation-directory)
            nil (current-buffer) nil
            "-Q" "--batch" "-L" pichat-directory
            "--eval"
            "(progn (require 'pichat-tools) (unless (zerop (hash-table-count pichat-tools-registry)) (error \"Loading tools registered unsolicited tools\")))")))
      (ert-info ((buffer-string))
        (should (eql 0 status))))))

(ert-deftest pichat-tools-definitions-json-encodes-single-tool-as-array ()
  (pichat-test-with-clean-state
    (pichat-define-tool pichat-test-json
        (:label "JSON Test"
         :description "A JSON encoding test tool"
         :parameters (:type "object" :properties (:value (:type "string")) :required ["value"]))
      "ok")
    (let* ((decoded (json-parse-string (pichat-tools-definitions-json 'all)
                                       :object-type 'plist
                                       :array-type 'list
                                       :false-object nil))
           (tools (plist-get decoded :tools)))
      (should (= 1 (length tools)))
      (should (equal "pichat-test-json" (plist-get (car tools) :name))))))

(ert-deftest pichat-tools-execute-json-encodes-string-result-content-as-array ()
  (pichat-test-with-clean-state
    (pichat-define-tool pichat-test-result
        (:label "Result Test" :description "A result encoding test tool")
      "tool output")
    (let* ((decoded (json-parse-string
                     (pichat-tools-execute-json "{\"name\":\"pichat-test-result\",\"params\":{}}"
                                                nil 'all)
                     :object-type 'plist
                     :array-type 'list
                     :false-object nil))
           (content (plist-get decoded :content)))
      (should (= 1 (length content)))
      (should (equal "tool output" (plist-get (car content) :text))))))

(ert-deftest pichat-tools-execute-json-decodes-encoded-utf-8-results ()
  ;; Tools naturally return `json-serialize' output, which is UTF-8 bytes.
  (pichat-test-with-clean-state
    (let ((json (json-serialize '(:title "Résumé — 日本語"))))
      (should-not (multibyte-string-p json))
      (pichat-define-tool pichat-test-encoded-string () json)
      (pichat-define-tool pichat-test-invalid-bytes () (unibyte-string #xff #xfe))
      (let* ((reply (json-parse-string
                     (pichat-tools-execute-json
                      "{\"name\":\"pichat-test-encoded-string\",\"params\":{}}" nil 'all)
                     :object-type 'plist :array-type 'list))
             (text (plist-get (car (plist-get reply :content)) :text)))
        (should-not (plist-get reply :isError))
        (should (equal "Résumé — 日本語"
                       (plist-get (json-parse-string text :object-type 'plist) :title))))
      ;; Binary output cannot become text; the bridge turns this into an
      ;; error reply (`pichat-bridge-result-encoding-error-replies-instead-of-hanging').
      (should-error (pichat-tools-execute-json
                     "{\"name\":\"pichat-test-invalid-bytes\",\"params\":{}}" nil 'all)))))

(ert-deftest pichat-tools-non-text-results-are-tool-errors-naming-the-tool ()
  ;; nil used to reach Pi as JSON null and a list as an arbitrary object.
  (pichat-test-with-clean-state
    (pichat-define-tool pichat-test-nil-result () nil)
    (pichat-define-tool pichat-test-structured-result ()
      (list :content (vector (list :type "text" :text "structured"))))
    (pichat-define-tool pichat-test-number-result () 42)
    (dolist (name '("pichat-test-nil-result" "pichat-test-structured-result"
                    "pichat-test-number-result"))
      (let* ((reply (json-parse-string
                     (pichat-tools-execute-json
                      (json-serialize (list :name name :params '())) nil 'all)
                     :object-type 'plist :array-type 'list))
             (content (plist-get reply :content)))
        (should (eq t (plist-get reply :isError)))
        (should (= 1 (length content)))
        (should (equal (format "Emacs tool %s returned no text" name)
                       (plist-get (car content) :text)))))))

(ert-deftest pichat-tools-registration-rejects-tools-the-bridge-cannot-declare ()
  ;; The bridge drops every Emacs-defined tool of a runtime when one
  ;; definition is invalid, so such a tool must never become selectable.
  (pichat-test-with-clean-state
    (let ((original (pichat-tools-register
                     (pichat-tool-create :name "kept" :function #'ignore))))
      (pcase-dolist (`(,tool . ,pattern)
                     `((,(pichat-tool-create :name "bad.name" :function #'ignore)
                        . "bad\\.name")
                       (,(pichat-tool-create :name "with space" :function #'ignore)
                        . "with space")
                       (,(pichat-tool-create :name 'symbol :function #'ignore)
                        . "symbol")
                       (,(pichat-tool-create :name "unencodable" :function #'ignore
                                             :parameters '(:type object))
                        . "cannot be encoded.*unencodable")
                       (,(pichat-tool-create :name "array-schema" :function #'ignore
                                             :parameters ["object"])
                        . "JSON object schema: array-schema")
                       (,(pichat-tool-create :name "numeric-label" :function #'ignore
                                             :label 7)
                        . "label must be a string: numeric-label")
                       (,(pichat-tool-create :name "kept" :function #'ignore
                                             :description '(:not "text"))
                        . "description must be a string: kept")))
        (let ((err (should-error (pichat-tools-register tool) :type 'error)))
          (should (string-match-p pattern (error-message-string err)))))
      (should (eq original (gethash "kept" pichat-tools-registry)))
      (should (= 1 (hash-table-count pichat-tools-registry)))
      ;; Absent label, description and parameters are omitted, not null.
      (let ((tool (car (plist-get (json-parse-string
                                   (pichat-tools-definitions-json 'all)
                                   :object-type 'plist :array-type 'list)
                                  :tools))))
        (should (equal "kept" (plist-get tool :name)))
        (should-not (plist-member tool :label))
        (should-not (plist-member tool :parameters))))))

(ert-deftest pichat-tools-missing-selection-permits-nothing ()
  (pichat-test-with-clean-state
    (pichat-define-tool pichat-test-anything () "ran")
    (should-not (pichat-tools-allowed-p "pichat-test-anything" nil))
    (should-not (pichat-tools-allowed-p "pichat-test-anything" 'none))
    (should (pichat-tools-allowed-p "pichat-test-anything" 'all))
    (should (pichat-tools-allowed-p "pichat-test-anything" '("pichat-test-anything")))
    (should (equal [] (plist-get (json-parse-string (pichat-tools-definitions-json)
                                                    :object-type 'plist)
                                 :tools)))
    (let ((reply (json-parse-string
                  (pichat-tools-execute-json
                   "{\"name\":\"pichat-test-anything\",\"params\":{}}")
                  :object-type 'plist :array-type 'list)))
      (should (eq t (plist-get reply :isError)))
      (should (string-match-p "not selected"
                              (plist-get (car (plist-get reply :content)) :text))))))

(ert-deftest pichat-bridge-definitions-failure-still-answers-and-records-diagnostic ()
  ;; An unanswered definitions request blocks Pi's before_agent_start.
  (pichat-test-with-unit-session (session proc)
    (let (response)
      (pichat-define-tool pichat-test-declared () "ok")
      (pichat-test-select-emacs-tools session "pichat-test-declared")
      (cl-letf (((symbol-function 'pichat-tools-definitions-json)
                 (lambda (&rest _) (error "Definitions exploded")))
                ((symbol-function 'pichat-rpc-extension-ui-value)
                 (lambda (_session id value) (setq response (list id value)))))
        (should (pichat-bridge-transport-handle
                 session '(:id "defs" :method "editor"
                           :title "__pichat_tools_request__" :prefill "{}"))))
      (should (equal "defs" (car response)))
      (let ((reply (json-parse-string (cadr response) :object-type 'plist)))
        (should (= 1 (plist-get reply :protocolVersion)))
        (should (equal [] (plist-get reply :tools))))
      (let ((diagnostic (pichat-chat-diagnostics-latest session)))
        (should (eq 'bridge-definitions (plist-get diagnostic :origin)))
        (should (string-match-p "Definitions exploded"
                                (plist-get diagnostic :message)))))))

(ert-deftest pichat-tools-call-reports-errors-once ()
  (pichat-test-with-clean-state
    (let* ((calls 0)
           (tool (pichat-tool-create
                  :name "failure"
                  :function (lambda (_params)
                              (cl-incf calls)
                              (error "tool failure"))))
           (result (pichat-tools-call tool nil)))
      (should (= 1 calls))
      (should (plist-get result :is-error))
      (should (string-match-p "tool failure" (plist-get result :value))))))

(ert-deftest pichat-tools-instructions-serialize-only-nonblank-guidance ()
  (pichat-test-with-clean-state
    (pichat-define-tool pichat-test-guided
        (:description "Tool description" :instructions "Prefer unsaved buffers")
      "ok")
    (pichat-define-tool pichat-test-blank (:instructions "  \n") "ok")
    (pichat-define-tool pichat-test-absent () "ok")
    (let* ((tools (plist-get (json-parse-string (pichat-tools-definitions-json 'all)
                                               :object-type 'plist :array-type 'list)
                            :tools))
           (guided (cl-find "pichat-test-guided" tools :test #'equal
                            :key (lambda (tool) (plist-get tool :name)))))
      (should (equal "Tool description" (plist-get guided :description)))
      (should (equal "Prefer unsaved buffers" (plist-get guided :instructions)))
      (should (= 1 (cl-count-if (lambda (tool) (plist-member tool :instructions))
                                 tools))))
    (should-error
     (pichat-tools-register
      (pichat-tool-create :name "invalid" :function #'ignore :instructions 42))
     :type 'error)
    (should-not (gethash "invalid" pichat-tools-registry))))

;;; Approval unit tests

(defmacro pichat-test-with-approval-file (&rest body)
  "Run BODY with approval policy stored in a temp file."
  (declare (indent 0) (debug t))
  `(pichat-test-with-temp-dir dir
     (let ((pichat-approval-policy-file (expand-file-name "approvals.el" dir))
           (pichat-approval-rules nil))
       ,@body)))

(ert-deftest pichat-approval-read-only-tool-is-allowed-without-prompt ()
  (pichat-test-with-clean-state
    (pichat-test-with-approval-file
      (cl-letf (((symbol-function 'completing-read)
                 (lambda (&rest _args)
                   (ert-fail "Read-only tool should not prompt for approval"))))
        (should (pichat-approval-approve-p "read-only" nil))))))

(ert-deftest pichat-approval-explicit-deny-blocks-read-only-tool ()
  (pichat-test-with-clean-state
    (pichat-test-with-approval-file
      (setq pichat-approval-rules '(("read-only" . deny)))
      (pichat-approval-save)
      (setq pichat-approval-rules nil)
      (should-not (pichat-approval-approve-p "read-only" nil)))))

(ert-deftest pichat-approval-mutating-tool-uses-stored-allow-and-deny ()
  (pichat-test-with-clean-state
    (pichat-test-with-approval-file
      (setq pichat-approval-rules '(("mutate" . allow)))
      (pichat-approval-save)
      (setq pichat-approval-rules nil)
      (should (pichat-approval-approve-p "mutate" t))
      (setq pichat-approval-rules '(("mutate" . deny)))
      (pichat-approval-save)
      (setq pichat-approval-rules nil)
      (should-not (pichat-approval-approve-p "mutate" t)))))

(ert-deftest pichat-approval-once-tool-asks-every-call-despite-a-stored-allow ()
  (pichat-test-with-clean-state
    (pichat-test-with-approval-file
      (let ((executions 0) collections answer)
        (pichat-define-tool pichat-test-once (:mutating once)
          (cl-incf executions)
          "ran")
        (pichat-define-tool pichat-test-always (:mutating t)
          (cl-incf executions)
          "ran")
        (should (eq 'once (pichat-tool-mutating-p (gethash "pichat-test-once" pichat-tools-registry))))
        (setq pichat-approval-rules '(("pichat-test-once" . allow) ("pichat-test-always" . allow)))
        (pichat-approval-save)
        (cl-letf (((symbol-function 'completing-read)
                   (lambda (_message choices &rest _)
                     (push (all-completions "" choices) collections)
                     answer)))
          (cl-flet ((call (name)
                      (json-parse-string
                       (pichat-tools-execute-json
                        (format "{\"name\":\"%s\",\"params\":{}}" name) nil 'all)
                       :object-type 'plist :array-type 'list)))
            ;; A stored allow still asks, without offering a rule to store.
            (setq answer "Deny")
            (should (eq t (plist-get (call "pichat-test-once") :isError)))
            (should (= 0 executions))
            (should (equal '(("Allow once" "Deny")) collections))
            (setq answer "Allow once")
            (should-not (plist-get (call "pichat-test-once") :isError))
            (should (= 1 executions))
            (should (= 2 (length collections)))
            ;; A plain mutating tool keeps using its stored allow.
            (should-not (plist-get (call "pichat-test-always") :isError))
            (should (= 2 executions))
            (should (= 2 (length collections)))
            ;; A stored deny still blocks the once tool without asking.
            (setq pichat-approval-rules '(("pichat-test-once" . deny)))
            (pichat-approval-save)
            (should (eq t (plist-get (call "pichat-test-once") :isError)))
            (should (= 2 executions))
            (should (= 2 (length collections)))))
        ;; Nothing the prompt offered changed the stored rules.
        (should (equal '(("pichat-test-once" . deny)) pichat-approval-rules))))))

(ert-deftest pichat-approval-mutating-tool-can-be-allowed-once-without-saving-rule ()
  (pichat-test-with-clean-state
    (pichat-test-with-approval-file
      (cl-letf (((symbol-function 'completing-read)
                 (lambda (&rest _args) "Allow once")))
        (should (pichat-approval-approve-p "mutate" t))
        (should (null pichat-approval-rules))
        (should-not (file-exists-p pichat-approval-policy-file))))))

(ert-deftest pichat-approval-missing-policy-file-loads-as-ask-default ()
  (pichat-test-with-clean-state
    (pichat-test-with-approval-file
      (should-not (file-exists-p pichat-approval-policy-file))
      (should (eq 'ask (pichat-approval-decision "unknown")))
      (pichat-approval-load)
      (should (eq 'ask (pichat-approval-decision "unknown"))))))

(ert-deftest pichat-approval-empty-or-malformed-policy-loads-as-ask-default ()
  (pichat-test-with-clean-state
    (pichat-test-with-approval-file
      (dolist (contents '("" "(" "not-an-alist" "((\"tool\" . invalid))"))
        (with-temp-file pichat-approval-policy-file (insert contents))
        (setq pichat-approval-rules '(("stale" . allow)))
        (pichat-approval-load)
        (should (eq 'ask (pichat-approval-decision "tool")))
        (should (eq 'ask (pichat-approval-decision "stale")))))))

(ert-deftest pichat-emacs-tool-approval-offers-three-choices-and-only-always-stores ()
  (pichat-test-with-clean-state
    (pichat-test-with-approval-file
      (let ((params '(:path "/tmp/target"))
            prompt collection metadata default answer
            (prompts 0))
        (cl-letf (((symbol-function 'completing-read)
                   (lambda (message choices _pred _require _initial _hist def &rest _)
                     (setq prompt message
                           collection (all-completions "" choices)
                           metadata (completion-metadata "" choices nil)
                           default def)
                     (cl-incf prompts)
                     answer)))
          (setq answer "Deny")
          (should-not (pichat-approval-approve-p "mutate" t params))
          (should (equal '("Allow once" "Always allow" "Deny") collection))
          (should (eq 'pichat-approval-choice (completion-metadata-get metadata 'category)))
          (should (eq #'identity (completion-metadata-get metadata 'display-sort-function)))
          (should (eq #'identity (completion-metadata-get metadata 'cycle-sort-function)))
          (should (equal "Allow once" default))
          (should (string-match-p (regexp-quote "/tmp/target") prompt))
          (should-not pichat-approval-rules)
          (should-not (file-exists-p pichat-approval-policy-file))
          ;; Accepting the default selects Allow once and stores no rule.
          (setq answer default)
          (should (pichat-approval-approve-p "mutate" t params))
          (should (= 2 prompts))
          (should-not pichat-approval-rules)
          (should-not (file-exists-p pichat-approval-policy-file))
          ;; Only Always allow stores a rule.
          (setq answer "Always allow")
          (should (pichat-approval-approve-p "mutate" t params))
          (should (= 3 prompts))
          (should (pichat-approval-approve-p "mutate" t params))
          (should (= 3 prompts)))
        (should (eq 'allow (pichat-approval-decision "mutate")))
        ;; A stored deny rule is still honoured without prompting.
        (setq pichat-approval-rules '(("mutate" . deny)))
        (pichat-approval-save)
        (should-not (pichat-approval-approve-p "mutate" t params))
        (should (= 3 prompts))))))

(ert-deftest pichat-emacs-tool-approval-quit-denies-without-storing ()
  ;; C-g used to cancel the dialog; the model then read "No result from Emacs".
  (pichat-test-with-clean-state
    (pichat-test-with-approval-file
      (let ((executions 0))
        (pichat-define-tool pichat-test-quit (:mutating t)
          (cl-incf executions)
          "ran")
        (cl-letf (((symbol-function 'completing-read)
                   (lambda (&rest _) (signal 'quit nil))))
          (let ((reply (json-parse-string
                        (pichat-tools-execute-json
                         "{\"name\":\"pichat-test-quit\",\"params\":{}}" nil 'all)
                        :object-type 'plist :array-type 'list)))
            (should (eq t (plist-get reply :isError)))
            (should (equal "Denied by user"
                           (plist-get (car (plist-get reply :content)) :text)))))
        (should (= 0 executions))
        (should-not pichat-approval-rules)
        (should-not (file-exists-p pichat-approval-policy-file))))))

(ert-deftest pichat-emacs-tool-approval-prompt-is-bounded-with-summary-first ()
  (pichat-test-with-clean-state
    (pichat-test-with-approval-file
      (let ((params (list :job_id "job-1"
                          :input (concat "first line\nsecond\t" (make-string 4000 ?x))))
            prompt)
        (cl-letf (((symbol-function 'completing-read)
                   (lambda (message &rest _) (setq prompt message) "Deny")))
          (pichat-approval-approve-p "pichat_job_run_now" t params
                                     (make-string 240 ?s)))
        (should (< (length prompt) 600))
        (should (string-prefix-p (make-string 240 ?s) prompt))
        (should (string-match-p "pichat_job_run_now, arguments (:job_id \"job-1\"" prompt))
        (should (string-match-p "first line\\\\nsecond" prompt))
        (should-not (string-match-p "[\n\t]" prompt))
        (should (string-match-p "… \\[[0-9]+ more characters\\]" prompt))))))

(ert-deftest pichat-approval-resolution-separates-policy-from-prompting ()
  (pichat-test-with-clean-state
    (pichat-test-with-approval-file
      (cl-letf (((symbol-function 'completing-read)
                 (lambda (&rest _args)
                   (ert-fail "Policy resolution must not prompt"))))
        (should (eq 'allow (pichat-approval-resolve "read-only" nil)))
        (should (eq 'ask (pichat-approval-resolve "mutate" t)))
        (setq pichat-approval-rules '(("mutate" . deny)))
        (pichat-approval-save)
        (should (eq 'deny (pichat-approval-resolve "mutate" t)))))))

(ert-deftest pichat-tools-expose-the-calling-runtime-only-during-a-call ()
  (pichat-test-with-clean-state
    (let ((session (pichat-session-make :cwd default-directory))
          seen)
      (pichat-define-tool pichat-test-caller ()
        (setq seen pichat-tools-calling-session)
        "ok")
      (pichat-tools-execute-json "{\"name\":\"pichat-test-caller\",\"params\":{}}" session 'all)
      (should (eq session seen))
      (should-not pichat-tools-calling-session)
      (pichat-tools-call (gethash "pichat-test-caller" pichat-tools-registry) nil)
      (should-not seen))))

(ert-deftest pichat-tools-approval-complete-question-omits-generic-wording ()
  ;; A (:question . TEXT) summary becomes the whole prompt, without repeating
  ;; the tool name, raw arguments or "Allow?".  Blank or malformed questions
  ;; fall back to the generic wording.
  (pichat-test-with-clean-state
    (pichat-test-with-approval-file
      (let (prompts)
        (pichat-define-tool pichat-test-question
            (:mutating t
             :approval-summary (lambda (params)
                                 (pcase (plist-get params :kind)
                                   ("ok" (cons :question "Start alpha · One (one task only)?"))
                                   ("blank" (cons :question "   "))
                                   ("nil" nil))))
          "done")
        (cl-letf (((symbol-function 'completing-read)
                   (lambda (prompt &rest _) (push prompt prompts) "Deny")))
          (pichat-tools-execute-json
           "{\"name\":\"pichat-test-question\",\"params\":{\"kind\":\"ok\"}}" nil 'all)
          (should (equal "Start alpha · One (one task only)? " (car prompts)))
          (should-not (string-match-p "pichat-test-question\\|arguments\\|Allow\\?" (car prompts)))
          (pichat-tools-execute-json
           "{\"name\":\"pichat-test-question\",\"params\":{\"kind\":\"blank\"}}" nil 'all)
          (should (string-match-p "\\`Emacs tool pichat-test-question, arguments.*blank.*Allow\\? \\'"
                                  (car prompts)))
          (pichat-tools-execute-json
           "{\"name\":\"pichat-test-question\",\"params\":{\"kind\":\"nil\"}}" nil 'all)
          (should (string-match-p "\\`Emacs tool pichat-test-question, arguments.*nil.*Allow\\? \\'"
                                  (car prompts))))))))

(ert-deftest pichat-tools-approval-summary-describes-the-call-lazily ()
  ;; The prompt names what the call will do; raw arguments stay visible.  The
  ;; summary runs only when prompting, and a failing summary still prompts.
  (pichat-test-with-clean-state
    (pichat-test-with-approval-file
      (let ((session (pichat-session-make :cwd default-directory))
            (summaries 0)
            prompts)
        (pichat-define-tool pichat-test-described
            (:mutating t
             :approval-summary (lambda (params)
                                 (cl-incf summaries)
                                 (when (equal (plist-get params :target) "bad")
                                   (error "Summary failed"))
                                 (format "Change %s\nnow" (plist-get params :target))))
          "changed")
        (cl-letf (((symbol-function 'completing-read)
                   (lambda (prompt &rest _) (push prompt prompts) "Deny")))
          (pichat-tools-execute-json
           "{\"name\":\"pichat-test-described\",\"params\":{\"target\":\"alpha\"}}" session 'all)
          (should (string-match-p "\\`Change alpha now — Emacs tool pichat-test-described, arguments.*alpha"
                                  (car prompts)))
          (pichat-tools-execute-json
           "{\"name\":\"pichat-test-described\",\"params\":{\"target\":\"bad\"}}" session 'all)
          (should (string-match-p "\\`Emacs tool pichat-test-described, arguments.*bad" (car prompts))))
        (should (= 2 summaries))
        (setq pichat-approval-rules '(("pichat-test-described" . allow)))
        (pichat-approval-save)
        (pichat-tools-execute-json
         "{\"name\":\"pichat-test-described\",\"params\":{\"target\":\"alpha\"}}" session 'all)
        (should (= 2 summaries))))))

(ert-deftest pichat-tools-parameter-helpers-validate-bridge-values ()
  ;; The bridge decodes JSON false as nil; boolean helpers must accept it.
  (let ((params (plist-get (json-parse-string
                            "{\"params\":{\"flag\":false,\"on\":true,\"count\":3}}"
                            :object-type 'plist :false-object nil :null-object nil)
                           :params)))
    (should (eq params (pichat-tools-check-params params '(:flag :on :count) '(:count))))
    (should-error (pichat-tools-check-params params '(:flag :on)) :type 'user-error)
    (should-error (pichat-tools-check-params params '(:flag :on :count :x) '(:x))
                  :type 'user-error)
    (should (eq nil (pichat-tools-boolean-param params :flag)))
    (should (eq t (pichat-tools-boolean-param params :on)))
    (should (eq 'absent (pichat-tools-boolean-param params :missing)))
    (should-error (pichat-tools-boolean-param params :count) :type 'user-error)
    (should (= 3 (pichat-tools-count-param params :count 1 5 1)))
    (should (= 1 (pichat-tools-count-param nil :count 1 5 1)))
    (should-error (pichat-tools-count-param params :count 1 2) :type 'user-error)
    (should-error (pichat-tools-count-param '(:count 0) :count 1 5 1) :type 'user-error)
    (should (equal "a b…" (pichat-tools-display-text "a\nbcd" 4)))
    (should-error (pichat-tools-id-param '(:id "../x") :id "an ID") :type 'user-error)))

(ert-deftest pichat-mutating-bridge-tool-waits-for-owning-chat-before-approval ()
  (pichat-test-with-unit-session (session proc)
    (pichat-test-with-approval-file
      (let ((pichat-chat-stop-session-on-kill nil)
            (other (generate-new-buffer " *pichat-tool-unrelated*"))
            buffer callback callback-args response
            (prompts 0)
            (executions 0)
            (raw '(:id "bridge-tool" :method "editor"
                   :title "__pichat_tool_call__"
                   :prefill "{\"name\":\"pichat-test-mutate-wait\",\"params\":{\"value\":\"yes\"}}")))
        (pichat-define-tool pichat-test-mutate-wait
            (:label "Deferred mutation" :description "Mutate after approval"
             :mutating t)
          (cl-incf executions)
          (format "mutated:%s" (plist-get params :value)))
        (pichat-test-select-emacs-tools session "pichat-test-mutate-wait")
        (unwind-protect
            (progn
              (setq buffer (pichat-chat-open session))
              (switch-to-buffer other)
              (cl-letf (((symbol-function 'completing-read)
                         (lambda (&rest _args)
                           (ert-fail "Background bridge request must not prompt"))))
                (with-current-buffer buffer
                  (pichat-chat--on-extension-ui-request
                   session 'extension-ui-request (list :raw raw))
                  (should (= 1 pichat-chat--pending-ui-count))
                  (should (= 1 (pichat-chat-pending-user-input-count session)))))
              (switch-to-buffer buffer)
              (cl-letf (((symbol-function 'run-at-time)
                         (lambda (_delay _repeat function &rest args)
                           (setq callback function callback-args args)
                           'deferred))
                        ((symbol-function 'completing-read)
                         (lambda (&rest _args) (cl-incf prompts) "Allow once"))
                        ((symbol-function 'pichat-rpc-extension-ui-value)
                         (lambda (_session id value)
                           (setq response (list id value)))))
                (with-current-buffer buffer
                  (pichat-chat--maybe-start-next-ui-request session))
                (should callback)
                (apply callback callback-args))
              (should (= 1 prompts))
              (should (= 1 executions))
              (should (equal "bridge-tool" (car response)))
              (should (string-match-p "mutated:yes" (cadr response)))
              (with-current-buffer buffer
                (should (zerop pichat-chat--pending-ui-count))))
          (when (buffer-live-p buffer) (kill-buffer buffer))
          (when (buffer-live-p other) (kill-buffer other)))))))

(defmacro pichat-test-with-quiet-settlement (&rest body)
  "Run BODY with settlement's sync and stats requests stubbed out."
  (declare (indent 0) (debug t))
  `(cl-letf (((symbol-function 'pichat-chat--request-sync) #'ignore)
             ((symbol-function 'pichat-chat--refresh-stats) #'ignore))
     ,@body))

(ert-deftest pichat-settled-turn-withdraws-only-its-pending-tool-approvals ()
  ;; After an abort the bridge stops waiting; the queued approval must not
  ;; prompt later or run the tool for a dead turn.
  (pichat-test-with-unit-session (session proc)
    (pichat-test-with-approval-file
      (let ((pichat-chat-stop-session-on-kill nil)
            (other (generate-new-buffer " *pichat-tool-withdraw-other*"))
            buffer replies
            (tool-raw '(:id "stale-tool" :method "editor"
                        :title "__pichat_tool_call__"
                        :prefill "{\"name\":\"pichat-test-stale\",\"params\":{}}"))
            (confirm-raw '(:id "other-dialog" :method "confirm"
                           :title "Other extension" :message "Keep?")))
        (pichat-define-tool pichat-test-stale (:mutating t)
          (ert-fail "Withdrawn tool must not execute"))
        (pichat-test-select-emacs-tools session "pichat-test-stale")
        (unwind-protect
            (progn
              (setq buffer (pichat-chat-open session))
              (switch-to-buffer other)
              (cl-letf (((symbol-function 'pichat-rpc-extension-ui-value)
                         (lambda (_session id _value) (push id replies)))
                        ((symbol-function 'pichat-rpc-extension-ui-cancel)
                         (lambda (_session id) (push id replies))))
                (with-current-buffer buffer
                  (dolist (raw (list tool-raw confirm-raw))
                    (pichat-chat--on-extension-ui-request
                     session 'extension-ui-request (list :raw raw)))
                  (should (= 2 (pichat-chat-pending-user-input-count session)))
                  (pichat-test-with-quiet-settlement
                    (pichat-chat--on-agent-settled
                     session 'agent-settled '(:raw (:type "agent_settled"))))
                  (should (= 1 (pichat-chat-pending-user-input-count session)))
                  (should-not (gethash "stale-tool" pichat-chat--pending-ui-requests))
                  (should (gethash "other-dialog" pichat-chat--pending-ui-requests))
                  (should (equal '("other-dialog")
                                 (mapcar (lambda (raw) (plist-get raw :id))
                                         pichat-chat--pending-ui-queue)))))
              ;; Withdrawn means not answered: the bridge already gave up.
              (should-not replies))
          (when (buffer-live-p buffer) (kill-buffer buffer))
          (when (buffer-live-p other) (kill-buffer other)))))))

(ert-deftest pichat-late-approval-for-a-settled-turn-does-not-run-the-tool ()
  ;; The turn is aborted while the approval prompt is open; the user then
  ;; chooses Allow.  The tool must not run and no rule is stored.
  (pichat-test-with-unit-session (session proc)
    (pichat-test-with-approval-file
      (let ((pichat-chat-stop-session-on-kill nil)
            buffer callback callback-args response
            (executions 0)
            (raw '(:id "late-tool" :method "editor"
                   :title "__pichat_tool_call__"
                   :prefill "{\"name\":\"pichat-test-late\",\"params\":{}}")))
        (pichat-define-tool pichat-test-late (:mutating t)
          (cl-incf executions)
          "ran")
        (pichat-test-select-emacs-tools session "pichat-test-late")
        (unwind-protect
            (progn
              (setq buffer (pichat-chat-open session))
              (switch-to-buffer buffer)
              (cl-letf (((symbol-function 'run-at-time)
                         (lambda (_delay _repeat function &rest args)
                           (setq callback function callback-args args)
                           'deferred))
                        ((symbol-function 'completing-read)
                         (lambda (&rest _args)
                           (with-current-buffer buffer
                             (pichat-test-with-quiet-settlement
                               (pichat-chat--on-agent-settled
                                session 'agent-settled
                                '(:raw (:type "agent_settled")))))
                           "Allow once"))
                        ((symbol-function 'pichat-rpc-extension-ui-value)
                         (lambda (_session id value)
                           (setq response (list id value)))))
                (with-current-buffer buffer
                  (pichat-chat--on-extension-ui-request
                   session 'extension-ui-request (list :raw raw)))
                (should callback)
                (apply callback callback-args))
              (should (= 0 executions))
              (should-not pichat-approval-rules)
              (should (string-match-p "Not run" (or (cadr response) "")))
              (should (= 0 (pichat-chat-pending-user-input-count session))))
          (when (buffer-live-p buffer) (kill-buffer buffer)))))))

(ert-deftest pichat-stored-bridge-deny-remains-immediate-in-background ()
  (pichat-test-with-unit-session (session proc)
    (pichat-test-with-approval-file
      (let ((pichat-chat-stop-session-on-kill nil)
            (other (generate-new-buffer " *pichat-tool-deny-target*"))
            buffer response
            (raw '(:id "bridge-deny" :method "editor"
                   :title "__pichat_tool_call__"
                   :prefill "{\"name\":\"pichat-test-denied-tool\",\"params\":{}}")))
        (pichat-define-tool pichat-test-denied-tool
            (:label "Denied mutation" :description "Never execute"
             :mutating t)
          (ert-fail "Denied tool must not execute"))
        (pichat-test-select-emacs-tools session "pichat-test-denied-tool")
        (setq pichat-approval-rules '(("pichat-test-denied-tool" . deny)))
        (pichat-approval-save)
        (unwind-protect
            (progn
              (setq buffer (pichat-chat-open session))
              (switch-to-buffer other)
              (cl-letf (((symbol-function 'run-at-time)
                         (lambda (&rest _args)
                           (ert-fail "Stored deny must not enter UI queue")))
                        ((symbol-function 'completing-read)
                         (lambda (&rest _args)
                           (ert-fail "Stored deny must not prompt")))
                        ((symbol-function 'pichat-rpc-extension-ui-value)
                         (lambda (_session id value)
                           (setq response (list id value)))))
                ;; The RPC dispatcher answers it; the chat never sees it.
                (pichat-rpc--dispatch-public-event
                 session (append '(:type "extension_ui_request") raw))
                (with-current-buffer buffer
                  (should (zerop pichat-chat--pending-ui-count))))
              (should (equal "bridge-deny" (car response)))
              (should (string-match-p "Denied by user" (cadr response))))
          (when (buffer-live-p buffer) (kill-buffer buffer))
          (when (buffer-live-p other) (kill-buffer other)))))))

(ert-deftest pichat-bridge-dispatch-answers-everything-but-approval ()
  ;; One entry point decides: definitions and unprompted calls are answered
  ;; at once, a call that needs approval is left for the chat, and other
  ;; dialogs are not the bridge's.
  (pichat-test-with-unit-session (session proc)
    (pichat-test-with-approval-file
      (let ((executions 0) replies)
        (pichat-define-tool pichat-test-read () (cl-incf executions) "read")
        (pichat-define-tool pichat-test-write (:mutating t) (cl-incf executions) "wrote")
        (pichat-test-select-emacs-tools session "pichat-test-read" "pichat-test-write")
        (cl-letf (((symbol-function 'pichat-rpc-extension-ui-value)
                   (lambda (_session id value) (push (cons id value) replies)))
                  ((symbol-function 'completing-read)
                   (lambda (&rest _) (ert-fail "Dispatch must never prompt"))))
          (cl-flet ((call (id name &optional method)
                      (list :id id :method (or method "editor")
                            :title pichat-bridge-transport-tool-call-title
                            :prefill (format "{\"name\":\"%s\",\"params\":{}}" name))))
            (should (eq 'answered
                        (pichat-bridge-transport-dispatch
                         session (list :id "defs" :method "editor"
                                       :title pichat-bridge-transport-tools-title))))
            (should (string-match-p "pichat-test-write" (cdr (assoc "defs" replies))))
            (should (eq 'answered (pichat-bridge-transport-dispatch
                                   session (call "read" "pichat-test-read"))))
            (should (string-match-p "read" (cdr (assoc "read" replies))))
            (should (eq 'approval (pichat-bridge-transport-dispatch
                                   session (call "write" "pichat-test-write"))))
            (should-not (assoc "write" replies))
            (should (= 1 executions))
            ;; The startup barrier answers definitions only.
            (should-not (pichat-bridge-transport-dispatch
                         session (call "barrier" "pichat-test-read") t))
            ;; Not the bridge's: other dialogs and other methods.
            (should-not (pichat-bridge-transport-dispatch
                         session '(:id "other" :method "editor" :title "Edit notes")))
            (should-not (pichat-bridge-transport-dispatch
                         session (call "input" "pichat-test-read" "input")))
            (should (= 1 executions))
            (should-not (cl-intersection '("barrier" "other" "input")
                                         (mapcar #'car replies) :test #'equal))
            ;; During a restart nothing waits for approval.
            (setf (pichat-session-restart-operation session)
                  (list :token (make-symbol "restart") :phase 'stopping))
            (should (eq 'answered (pichat-bridge-transport-dispatch
                                   session (call "restart" "pichat-test-write"))))
            (should (string-match-p "restarting" (cdr (assoc "restart" replies))))
            (should (= 1 executions))))))))

(ert-deftest pichat-bridge-requests-are-answered-without-a-chat-view ()
  ;; The RPC dispatcher answers an unprompted call even when no chat exists;
  ;; only a call that needs approval is published to the view.
  (pichat-test-with-unit-session (session proc)
    (pichat-test-with-approval-file
      (let (replies published)
        (pichat-define-tool pichat-test-headless-read () "read")
        (pichat-define-tool pichat-test-headless-write (:mutating t) "wrote")
        (pichat-test-select-emacs-tools
         session "pichat-test-headless-read" "pichat-test-headless-write")
        (pichat-on 'extension-ui-request
                   (lambda (_session _event plist)
                     (push (plist-get (plist-get plist :raw) :id) published))
                   session)
        (should-not (buffer-live-p (pichat-session-buffer session)))
        (cl-letf (((symbol-function 'pichat-rpc-extension-ui-value)
                   (lambda (_session id value) (push (cons id value) replies))))
          (dolist (call '(("read" . "pichat-test-headless-read")
                          ("write" . "pichat-test-headless-write")
                          ("other" . nil)))
            (pichat-rpc--dispatch-public-event
             session
             (list :type "extension_ui_request" :id (car call) :method "editor"
                   :title (if (cdr call) pichat-bridge-transport-tool-call-title "Notes")
                   :prefill (format "{\"name\":\"%s\",\"params\":{}}" (cdr call))))))
        (should (equal '("read") (mapcar #'car replies)))
        (should (equal '("other" "write") published))))))

(ert-deftest pichat-bridge-result-encoding-error-replies-instead-of-hanging ()
  (pichat-test-with-unit-session (session proc)
    (let ((executions 0) response)
      (pichat-define-tool pichat-test-bad-result ()
        (cl-incf executions)
        ;; Undecodable bytes cannot be encoded; this used to leave the
        ;; dialog pending.
        (unibyte-string #xff #xfe))
      (pichat-test-select-emacs-tools session "pichat-test-bad-result")
      (cl-letf (((symbol-function 'pichat-rpc-extension-ui-value)
                 (lambda (_session id value) (setq response (list id value)))))
        (should (pichat-bridge-transport-handle
                 session '(:id "bad-result" :method "editor" :title "__pichat_tool_call__"
                           :prefill "{\"name\":\"pichat-test-bad-result\",\"params\":{}}"))))
      (should (= executions 1))
      (should (equal "bad-result" (car response)))
      (let ((reply (json-parse-string (cadr response) :object-type 'plist :array-type 'list)))
        (should (plist-get reply :isError))
        (should (string-match-p "Emacs tool reply failed"
                                (plist-get (car (plist-get reply :content)) :text)))))))

(ert-deftest pichat-bridge-tool-answers-later-once-to-the-process-that-asked ()
  ;; A deferring tool leaves Pi's request open; its one answer goes to
  ;; the same request of the same process, and nowhere once that is gone.
  (pichat-test-with-unit-session (session proc)
    (let (deferrals reasons replies cancels)
      (pichat-define-tool pichat-test-later ()
        (car (push (pichat-tools-defer (lambda (reason) (push reason reasons)))
                   deferrals)))
      (pichat-define-tool pichat-test-later-fails ()
        (pichat-tools-defer)
        (error "Failed after deferring"))
      (pichat-test-select-emacs-tools session "pichat-test-later" "pichat-test-later-fails")
      (cl-letf (((symbol-function 'pichat-rpc-extension-ui-value)
                 (lambda (_session id value) (push (cons id value) replies)))
                ((symbol-function 'pichat-rpc-extension-ui-cancel)
                 (lambda (_session id) (push id cancels))))
        (cl-flet ((call (id name)
                    (pichat-rpc--dispatch-public-event
                     session (list :type "extension_ui_request" :id id :method "editor"
                                   :title pichat-bridge-transport-tool-call-title
                                   :prefill (format "{\"name\":\"%s\",\"params\":{}}" name)))))
          (call "first" "pichat-test-later")
          (should-not replies)
          (should (pichat-tools-waiting-p (car deferrals)))
          (should (pichat-tools-answer (car deferrals) "later result"))
          (should (equal '("first") (mapcar #'car replies)))
          (should (string-match-p "later result" (cdar replies)))
          (should-not (pichat-tools-answer (car deferrals) "again"))
          (should (= 1 (length replies)))
          ;; Errors are answered as tool errors.
          (call "second" "pichat-test-later")
          (pichat-tools-answer (car deferrals) '(:is-error t :value "It failed"))
          (let ((reply (json-parse-string (cdr (assoc "second" replies))
                                          :object-type 'plist :array-type 'list)))
            (should (plist-get reply :isError)))
          ;; Abandoned: the tool learns why; after an abort, Pi's request
          ;; is released only once the run settled, so nothing goes on.
          (call "third" "pichat-test-later")
          (should (= 1 (pichat-tools-abandon session 'abort)))
          (should (equal '(abort) reasons))
          (should-not cancels)
          (should-not (pichat-tools-answer (car deferrals) "too late"))
          (should-not (assoc "third" replies))
          (should (= 0 (pichat-tools-abandon session 'settled)))
          (should (equal '("third") cancels))
          (call "settles" "pichat-test-later")
          (should (= 1 (pichat-tools-abandon session 'settled)))
          (should (equal '("settles" "third") cancels))
          (should (equal '(settled abort) reasons))
          ;; Another process now runs the session: nothing reaches it.
          (call "fourth" "pichat-test-later")
          (let ((other (pichat-test--make-unit-process session)))
            (unwind-protect
                (progn
                  (setf (pichat-session-process session) other)
                  (should-not (pichat-tools-answer (car deferrals) "stale"))
                  (should-not (assoc "fourth" replies)))
              (setf (pichat-session-process session) proc)
              (delete-process other)
              (kill-buffer (process-buffer other))))
          ;; A body that fails after deferring answers at once with the error.
          (call "fifth" "pichat-test-later-fails")
          (should (string-match-p "Failed after deferring" (cdr (assoc "fifth" replies))))
          (should (= 0 (pichat-tools-abandon session 'ended)))))
      ;; Outside the bridge a call cannot wait.
      (let ((result (pichat-tools-call (gethash "pichat-test-later" pichat-tools-registry)
                                       nil session)))
        (should (plist-get result :is-error))
        (should (string-match-p "cannot wait" (plist-get result :value)))))))

(ert-deftest pichat-chat-tells-waiting-tools-why-it-stopped-waiting ()
  ;; An explicit abort is told apart from a run that settled and from a
  ;; runtime that ended, before Pi stops waiting.
  (pichat-test-with-unit-session (session proc)
    (let ((pichat-chat-stop-session-on-kill nil)
          deferral reasons aborts buffer)
      (pichat-define-tool pichat-test-waits ()
        (setq deferral (pichat-tools-defer (lambda (reason) (push reason reasons)))))
      (pichat-test-select-emacs-tools session "pichat-test-waits")
      (unwind-protect
          (cl-letf (((symbol-function 'pichat-rpc-extension-ui-cancel) #'ignore)
                    ;; Pi's queue is cleared first, then the run aborted.
                    ((symbol-function 'pichat-backend-clear-session-queue)
                     (lambda (&rest _) (push reasons aborts)))
                    ((symbol-function 'pichat-backend-abort-session)
                     (lambda (&rest _) (push reasons aborts))))
            (setq buffer (pichat-chat-open session))
            (cl-flet ((call ()
                        (pichat-rpc--dispatch-public-event
                         session (list :type "extension_ui_request" :id "call" :method "editor"
                                       :title pichat-bridge-transport-tool-call-title
                                       :prefill "{\"name\":\"pichat-test-waits\",\"params\":{}}"))))
              (with-current-buffer buffer
                (call)
                (pichat-chat-abort)
                ;; The tool knew before the abort went to Pi.
                (should (equal '((abort)) aborts))
                (pichat-test-with-quiet-settlement
                  (pichat-chat--on-agent-settled
                   session 'agent-settled '(:raw (:type "agent_settled"))))
                (should (equal '(abort) reasons))
                (call)
                (pichat-test-with-quiet-settlement
                  (pichat-chat--on-agent-settled
                   session 'agent-settled '(:raw (:type "agent_settled"))))
                (should (equal '(settled abort) reasons))
                (call)
                (pichat-chat--on-session-ended session 'session-ended nil)
                (should (equal '(ended settled abort) reasons))
                (should-not (pichat-tools-waiting-p deferral)))))
        (when (buffer-live-p buffer) (kill-buffer buffer))))))

(ert-deftest pichat-approval-policy-save-atomically-replaces-valid-policy ()
  (pichat-test-with-clean-state
    (pichat-test-with-approval-file
      (setq pichat-approval-rules '(("tool" . deny)))
      (pichat-approval-save)
      (let ((real-rename (symbol-function 'rename-file))
            observed-old observed-new)
        (setq pichat-approval-rules '(("tool" . allow)))
        (cl-letf (((symbol-function 'rename-file)
                   (lambda (source destination &optional ok-if-already-exists)
                     (setq observed-old
                           (with-temp-buffer
                             (insert-file-contents destination)
                             (read (current-buffer)))
                           observed-new
                           (with-temp-buffer
                             (insert-file-contents source)
                             (read (current-buffer))))
                     (funcall real-rename source destination ok-if-already-exists))))
          (pichat-approval-save))
        (should (equal '(("tool" . deny)) observed-old))
        (should (equal '(("tool" . allow)) observed-new))
        (setq pichat-approval-rules nil)
        (pichat-approval-load)
        (should (equal '(("tool" . allow)) pichat-approval-rules))
        (should (= #o600 (logand #o777 (file-modes pichat-approval-policy-file))))))))

(provide 'pichat-test-approval-tools)
;;; pichat-test-approval-tools.el ends here
