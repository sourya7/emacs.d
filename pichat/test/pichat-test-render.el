;;; pichat-test-render.el --- Pichat Test Render -*- lexical-binding: t; -*-

;;; Commentary:

;; Focused PiChat ERT tests loaded by pichat-test.el.

;;; Code:

(require 'pichat-test-support)

;;; Pure canonical rendering tests

(ert-deftest pichat-render-display-definitions-work-without-chat ()
  "Cold presentation loads expose faces/options and retain preloaded settings."
  (with-temp-buffer
    (should
     (zerop
      (call-process
       (expand-file-name invocation-name invocation-directory) nil t nil
       "-Q" "--batch" "-L"
       (file-name-directory (locate-library "pichat-render"))
       "--eval"
       (prin1-to-string
        '(progn
           ;; Mimic settings loaded before the package (including nil).
           (setq pichat-chat-show-thinking nil
                 pichat-chat-tool-default-display 'output)
           (require 'pichat-render)
           (require 'pichat-chat-tool-ui)
           (unless (and (not (featurep 'pichat-chat))
                        (not pichat-chat-show-thinking)
                        (eq pichat-chat-tool-default-display 'output)
                        (eq pichat-chat-activity-group-display 'collapsed)
                        (= pichat-chat-max-tool-args-chars 300)
                        (= pichat-chat-max-tool-output-chars 4000)
                        (not pichat-chat-render-markdown)
                        (stringp pichat-chat-tool-truncation-notice-format))
             (error "Cold display options or load boundary changed"))
           (dolist (face '(pichat-user-block-face pichat-input-block-face
                          pichat-input-bar-face pichat-tool-label-face
                          pichat-thinking-face))
             (unless (facep face) (error "Missing face: %s" face)))
           (with-temp-buffer
             (setq-local pichat-chat-show-thinking t)
             (unless pichat-chat-show-thinking
               (error "Buffer-local display override failed")))
           (when pichat-chat-show-thinking
             (error "Buffer-local override leaked")))))))))

(ert-deftest pichat-render-shared-faces-inherit-theme-faces-without-colors ()
  "Themes style the shared faces; the faces name no colors of their own."
  (dolist (spec '((pichat-user-block-face . hl-line)
                  (pichat-input-block-face . hl-line)
                  (pichat-input-bar-face . font-lock-keyword-face)
                  (pichat-tool-label-face . font-lock-comment-face)
                  (pichat-thinking-face . font-lock-comment-face)))
    (let ((face (car spec)))
      (should (facep (cdr spec)))
      (should (eq (cdr spec) (face-attribute face :inherit nil t)))
      (dolist (clause (face-default-spec face))
        (should (eq t (car clause)))
        (should-not (plist-member (cdr clause) :background))
        (should-not (plist-member (cdr clause) :foreground))))))

(ert-deftest pichat-render-canonical-fragment-respects-visibility-and-order ()
  (let* ((transcript (pichat-test--canonical-fixture-transcript))
         (context (pichat-render-context-create
                   :show-thinking nil :tool-view 'summary
                   :max-tool-args 200 :max-tool-output 200))
         (fragment (pichat-render-canonical transcript context))
         (text (pichat-render-fragment-text fragment)))
    (dolist (visible '("Check the example."
                       "[tool:read_example done]"
                       "The example is valid.[image]"
                       "[context:fixture-visible]"
                       "Visible extension note.[image]"
                       "[compaction: 120 tokens]"
                       "[unsupported content: futureContent]"
                       "Final persisted answer."
                       "[assistant aborted: Stopped by fixture.]"))
      (should (string-match-p (regexp-quote visible) text)))
    (should-not (string-match-p "Inspecting the fixture" text))
    (should-not (string-match-p "Sanitized compact summary" text))
    (should-not (string-match-p
                 (regexp-opt '("Abandoned response."
                               "hidden custom text"
                               "must-not-render"))
                 text))
    (should (< (string-match-p "Check the example" text)
               (string-match-p "tool:read_example" text)
               (string-match-p "Final persisted answer" text)))))

(ert-deftest pichat-render-canonical-fragment-context-controls-thinking-tools-and-truncation ()
  (let* ((transcript (pichat-test--canonical-fixture-transcript))
         (context (pichat-render-context-create
                   :show-thinking t :tool-view 'output
                   :max-tool-args 18 :max-tool-output 8))
         (text (pichat-render-fragment-text
                (pichat-render-canonical transcript context))))
    (should (string-match-p "Inspecting the fixture" text))
    (should (string-match-p (regexp-quote "[tool:read_example done]") text))
    (should (string-match-p "chars omitted" text))
    (should (string-match-p "sanitize" text))
    (should-not (string-match-p "sanitized output" text))))

(ert-deftest pichat-render-canonical-fragment-carries-logical-node-and-tool-properties ()
  (let* ((transcript (pichat-test--canonical-fixture-transcript))
         (fragment (pichat-render-canonical
                    transcript
                    (pichat-render-context-create
                     :show-thinking t :tool-view 'summary
                     :max-tool-args 200 :max-tool-output 200)))
         (text (pichat-render-fragment-propertized-string fragment))
         user-position tool-position thinking-position)
    (setq user-position (string-match "Check the example" text)
          tool-position (string-match "tool:read_example" text)
          thinking-position (string-match "Inspecting the fixture" text))
    (should (equal "entry-user"
                   (get-text-property user-position 'pichat-node-key text)))
    (should (equal '("entry-tool-call" . "tool-1")
                   (get-text-property tool-position 'pichat-tool-key text)))
    (should (eq 'thinking
                (get-text-property thinking-position 'pichat-content-kind text)))
    (should (eq 'pichat-thinking-face
                (get-text-property thinking-position 'font-lock-face text)))))

(ert-deftest pichat-render-tool-args-encodes-decoded-json-arrays ()
  (should
   (equal
    "{\"queries\":[\"first query\",\"second query\"],\"domainFilter\":[\"example.test\",\"-blocked.test\"],\"includeContent\":true}"
    (pichat-render-tool-args
     '(:queries ("first query" "second query")
       :domainFilter ("example.test" "-blocked.test")
       :includeContent t)))))

(ert-deftest pichat-render-summary-does-not-serialize-tool-arguments ()
  (let* ((tool (pichat-transcript-content-create
                :kind 'tool :index 0 :tool-call-id "large-write"
                :name "write" :arguments '(:path ".tmp/plan" :content "large")
                :status 'done :output nil))
         (transcript
          (pichat-transcript-create
           :nodes (list (pichat-transcript-node-create
                         :kind 'message :key "node" :role 'assistant
                         :content (list tool)))
           :diagnostics nil :metadata nil))
         (context (pichat-render-context-create
                   :show-thinking nil :tool-view 'summary
                   :max-tool-args 10 :max-tool-output 10)))
    (cl-letf (((symbol-function 'pichat-render-tool-args)
               (lambda (_args) (error "arguments serialized"))))
      (should (string-match-p
               (regexp-quote "[tool:write done]")
               (pichat-render-fragment-text
                (pichat-render-canonical transcript context)))))))

(ert-deftest pichat-render-canonical-fragment-is-pure-and-idempotent ()
  (let* ((transcript (pichat-test--canonical-fixture-transcript))
         (before (copy-tree transcript t))
         (context (pichat-render-context-create
                   :show-thinking t :tool-view 'args
                   :max-tool-args 200 :max-tool-output 200))
         (first (pichat-render-canonical transcript context))
         (second (pichat-render-canonical transcript context)))
    (should (equal before transcript))
    (should (equal first second))))

(defun pichat-test-render--grouping-transcript ()
  "Return a compact transcript with two tool groups and prose boundaries."
  (pichat-transcript-create
   :nodes
   (list
    (pichat-transcript-node-create
     :kind 'message :key "assistant-one" :role 'assistant
     :content
     (list
      (pichat-transcript-content-create
       :kind 'tool :index 0 :tool-call-id "read-one" :name "read"
       :arguments '(:path "one.el") :status 'done
       :output (list (pichat-transcript-content-create
                      :kind 'prose :index 0 :text "first output")))
      (pichat-transcript-content-create
       :kind 'tool :index 1 :tool-call-id "edit-two" :name "edit"
       :arguments '(:path "two.el") :status 'incomplete :output nil)
      (pichat-transcript-content-create
       :kind 'prose :index 2 :text "Assistant **answer**.")))
    (pichat-transcript-node-create
     :kind 'message :key "user" :role 'user
     :content (list (pichat-transcript-content-create
                     :kind 'prose :index 0 :text "Next question")))
    (pichat-transcript-node-create
     :kind 'message :key "assistant-two" :role 'assistant
     :content (list (pichat-transcript-content-create
                     :kind 'tool :index 0 :tool-call-id "fetch-three"
                     :name "fetch" :arguments '(:url "https://example.test")
                     :status 'done :output nil))))
   :diagnostics nil :metadata nil))

(ert-deftest pichat-render-activity-thinking-is-an-indented-child-and-can-be-hidden ()
  (let* ((thinking (pichat-transcript-content-create
                    :kind 'thinking :index 0 :text "private plan"))
         (tool (pichat-transcript-content-create
                :kind 'tool :index 1 :tool-call-id "thought-tool"
                :name "read" :status 'done))
         (transcript (pichat-transcript-create
                      :nodes (list (pichat-transcript-node-create
                                    :kind 'message :key "thought-node"
                                    :role 'assistant
                                    :content (list thinking tool)))
                      :diagnostics nil :metadata nil))
         (shown (pichat-render-fragment-propertized-string
                 (pichat-render-canonical transcript
                  (pichat-render-context-create
                   :show-thinking t :tool-view 'summary
                   :activity-member-kinds '(thinking tool)
                   :activity-display 'expanded))))
         (hidden (pichat-render-fragment-text
                  (pichat-render-canonical transcript
                   (pichat-render-context-create
                    :show-thinking nil :tool-view 'summary
                    :activity-member-kinds '(thinking tool)
                    :activity-display 'expanded)))))
    (should (string-match-p "private plan" shown))
    (should (eq 'thinking
                (get-text-property (string-match "private plan" shown)
                                   'pichat-content-kind shown)))
    (should (equal '(thinking "thought-node" ("thought-node" 0))
                   (get-text-property (string-match "private plan" shown)
                                      'pichat-logical-key shown)))
    (should (equal '(tool "thought-node" "thought-tool")
                   (get-text-property (string-match "tool:read done" shown)
                                      'pichat-logical-key shown)))
    (should (equal "  "
                   (get-text-property (string-match "private plan" shown)
                                      'line-prefix shown)))
    (should (string-match-p "tool:read done" shown))
    (should-not (string-match-p "private plan" hidden))
    (should (string-match-p "tool:read done" hidden))))

(defun pichat-test-render--activity-context (display &optional live latest view)
  "Return an activity render context for DISPLAY, LIVE, LATEST, and VIEW."
  (pichat-render-context-create
   :show-thinking t :tool-view (or view 'summary)
   :max-tool-args 200 :max-tool-output 200
   :activity-member-kinds '(thinking tool) :activity-display display
   :activity-latest-key latest :activity-live-p live))

(ert-deftest pichat-render-activity-collapsed-group-emits-only-bounded-header ()
  (let* ((transcript (pichat-test-render--grouping-transcript))
         (text (pichat-render-fragment-text
                (pichat-render-canonical
                 transcript (pichat-test-render--activity-context 'collapsed)))))
    (should (string-match-p "Read a file and edited a file" text))
    (should (string-match-p "Fetched data" text))
    (should-not (string-match-p (regexp-quote "[tool:") text))
    (should-not (string-match-p (regexp-opt '("one.el" "two.el" "example.test"))
                                text))
    (should (< (string-match-p "Read a file" text)
               (string-match-p (regexp-quote "Assistant **answer**.") text)
               (string-match-p "Next question" text)
               (string-match-p "Fetched data" text)))))

(ert-deftest pichat-render-activity-expanded-groups-preserve-properties-and-indents ()
  (dolist (live '(nil t))
    (let* ((transcript (pichat-test-render--grouping-transcript))
           (prose-text "Assistant **answer**.\nSecond line.\n")
           (_ (setf (pichat-transcript-content-text
                     (nth 2 (pichat-transcript-node-content
                             (car (pichat-transcript-nodes transcript)))))
                    prose-text))
           (context (pichat-test-render--activity-context 'expanded live nil 'output))
           (fragment (pichat-render-canonical transcript context))
           (text (pichat-render-fragment-propertized-string fragment))
           (header (string-match "Read a file" text))
           (tool (string-match "tool:read done" text))
           (body (string-match "first output" text))
           (prose (string-match (regexp-quote prose-text) text))
           (user (string-match "▌ Next question" text)))
      (should header)
      (should tool)
      (should prose)
      (should (get-text-property header 'pichat-activity-key text))
      (should (get-text-property tool 'pichat-activity-member text))
      (should (equal
               (list 'activity
                     (get-text-property header 'pichat-activity-key text))
               (get-text-property header 'pichat-logical-key text)))
      (should (equal '(tool "assistant-one" "read-one")
                     (get-text-property tool 'pichat-logical-key text)))
      (should (equal (get-text-property tool 'pichat-logical-key text)
                     (get-text-property body 'pichat-logical-key text)))
      (should-not (equal (get-text-property header 'pichat-logical-key text)
                         (get-text-property tool 'pichat-logical-key text)))
      (should (get-text-property prose 'pichat-logical-key text))
      (should (get-text-property user 'pichat-logical-key text))
      ;; Inter-record separators deliberately remain outside semantic records.
      (let ((tool-start (previous-single-property-change
                         tool 'pichat-logical-key text)))
        (should tool-start)
        (should-not (get-text-property (1- tool-start)
                                       'pichat-logical-key text)))
      (should (equal "  " (get-text-property tool 'line-prefix text)))
      (should (equal "  " (get-text-property tool 'wrap-prefix text)))
      (should (equal "    " (get-text-property body 'line-prefix text)))
      (dotimes (offset (length prose-text))
        (let ((position (+ prose offset)))
          (should (get-text-property position 'pichat-prose text))
          (should-not (get-text-property position 'line-prefix text))
          (should-not (get-text-property position 'wrap-prefix text))))
      (should-not (get-text-property header 'line-prefix text))
      (should-not (get-text-property user 'line-prefix text)))))

(ert-deftest pichat-render-activity-latest-expands-only-current-live-tail-group ()
  (let* ((transcript (pichat-test-render--grouping-transcript))
         (presentation (pichat-activity-build-presentation
                        transcript '(tool) t))
         (groups (pichat-activity-groups presentation))
         (latest (pichat-activity-group-key (car (last groups))))
         (context (pichat-test-render--activity-context
                   'latest t latest 'summary))
         (text (pichat-render-fragment-text
                (pichat-render-canonical transcript context))))
    (should-not (string-match-p "tool:read" text))
    (should-not (string-match-p "tool:edit" text))
    (should (string-match-p "tool:fetch done" text))))

(ert-deftest pichat-render-logical-activity-records-equal-canonical-exactly ()
  (let* ((transcript (pichat-test-render--grouping-transcript))
         (context (pichat-test-render--activity-context 'expanded nil nil 'output))
         (canonical
          (pichat-render-fragment-propertized-string
           (pichat-render-canonical transcript context)))
         (records (pichat-render-logical-strings transcript context))
         (logical (mapconcat (lambda (record) (plist-get record :text))
                             records "")))
    (should (equal-including-properties canonical logical))
    (should (= 2 (cl-count-if
                  (lambda (record) (plist-get record :activity-key))
                  (seq-filter (lambda (record)
                                (eq 'activity (car-safe (plist-get record :key))))
                              records))))
    (should (= 3 (cl-count-if (lambda (record) (plist-get record :tool-id))
                              records)))
    (should (equal (substring-no-properties canonical)
                   (pichat-render-fragment-text
                    (pichat-render-canonical transcript context))))))

(provide 'pichat-test-render)
;;; pichat-test-render.el ends here
