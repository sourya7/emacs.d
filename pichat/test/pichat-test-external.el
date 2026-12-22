;;; pichat-test-external.el --- Prompts from outside Emacs -*- lexical-binding: t; -*-
;;; Code:
(require 'ert)
(require 'cl-lib)
(require 'pichat-test-support)
(require 'pichat-test-chat-support)
(require 'pichat-external)

(defvar pichat-test-external--reports nil
  "Reports received as (REQUEST-ID STATUS TEXT), newest first.")

(defun pichat-test-external--report (id status text)
  "Record a report of ID, STATUS and TEXT."
  (push (list id status text) pichat-test-external--reports))

(defun pichat-test-external--final (id)
  "Return the final (STATUS TEXT) reported for ID, or nil."
  (cdr (seq-find (lambda (report) (and (equal id (car report)) (not (eq 'started (cadr report)))))
                 pichat-test-external--reports)))

(defun pichat-test-external--submit (binding id text &optional lifetime)
  "Submit TEXT as ID to BINDING with LIFETIME seconds to start."
  (pichat-external-submit binding id text (+ (float-time) (or lifetime 60))
                        #'pichat-test-external--report))

(defun pichat-test-external--wait (id)
  "Wait for ID's final report and return it."
  (pichat-test-wait-until (lambda () (pichat-test-external--final id)) 15
                          (format "final report for %s" id))
  (pichat-test-external--final id))

(ert-deftest pichat-external-rejects-prompts-for-an-unknown-binding ()
  (let (pichat-test-external--reports)
    (pichat-test-external--submit "gone" "a" "hello")
    (should (eq 'rejected (car (pichat-test-external--final "a"))))))

(when (bound-and-true-p pichat-test-include-integration)
  (cl-defmacro pichat-test-external--with-chat ((binding buffer script) &rest body)
    "Bind a real read-only chat with SCRIPT as BINDING and BUFFER, then run BODY."
    (declare (indent 1))
    `(pichat-test-with-integration-session (session :script ,script)
       (let (pichat-test-external--reports pichat-external--bindings)
         (pichat-test-with-chat-buffer (,buffer session)
           (pichat-test-wait-until
            (lambda () (pichat-job-conversation-available-p session)) 10 "idle chat")
           (let ((,binding (pichat-external-bind session)))
             (unwind-protect (progn ,@body)
               (pichat-external-unbind ,binding)))))))

  (ert-deftest pichat-integration-external-answers-in-order-and-keeps-the-draft ()
    (pichat-test-external--with-chat
        (binding buffer '(:turns [(:text "first answer")
                                  (:text "second answer" :expectContextIncludes "first answer")
                                  (:text "local answer" :expectContextIncludes "second answer")]))
      (pichat-test-set-draft "unsent draft" buffer)
      (pichat-test-external--submit binding "a" "one")
      (pichat-test-external--submit binding "b" "two")
      (should (equal '(ok "second answer") (pichat-test-external--wait "b")))
      (should (equal '(("a" started "") ("a" ok "first answer")
                       ("b" started "") ("b" ok "second answer"))
                     (reverse pichat-test-external--reports)))
      (should (equal "unsent draft" (pichat-test-draft-text buffer)))
      ;; The same conversation continues from the chat.
      (should-not (pichat-session-input-guard session))
      (pichat-test-chat-send-current-and-wait session buffer 10)))

  (ert-deftest pichat-integration-external-sends-images-with-the-prompt ()
    (let ((png "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="))
      (pichat-test-external--with-chat
          (binding _buffer `(:turns [(:text "seen" :expectContextIncludes ,png)]))
        (pichat-external-submit binding "a" "what is this" (+ (float-time) 60)
                                #'pichat-test-external--report
                                (vector (list :type "image" :data png :mimeType "image/png")))
        (should (equal '(ok "seen") (pichat-test-external--wait "a"))))))

  (ert-deftest pichat-integration-external-waits-for-local-turn-and-reports-only-its-own ()
    (pichat-test-external--with-chat
        (binding buffer '(:turns [(:text "local answer" :delayMs 1500)
                                  (:text "external answer" :delayMs 1500)
                                  (:text "queued local answer")]))
      (pichat-test-set-draft "local question" buffer)
      (with-current-buffer buffer (pichat-chat-send-input))
      (pichat-test-external--submit binding "a" "external question")
      (pichat-test-wait-until (lambda () (assoc "a" pichat-test-external--reports)) 15 "external start")
      (pichat-test-wait-until (lambda () (pichat-session-streaming-p session)) 5 "external turn")
      (pichat-test-set-draft "local follow-up" buffer)
      (with-current-buffer buffer (pichat-chat-send-input))
      (should (equal '(ok "external answer") (pichat-test-external--wait "a")))))

  (ert-deftest pichat-integration-external-reports-a-run-waiting-for-the-user ()
    (pichat-test-external--with-chat
        (binding _buffer '(:turns [(:text "answer" :delayMs 2500)]))
      (let (asking)
        (cl-letf* ((pending-work (symbol-function 'pichat-chat-pending-work))
                   ((symbol-function 'pichat-chat-pending-work)
                    (lambda (buffer)
                      (append (and asking '(extension-ui)) (funcall pending-work buffer)))))
          (pichat-test-external--submit binding "a" "question")
          (pichat-test-wait-until
           (lambda () (assoc "a" pichat-test-external--reports)) 15 "start")
          (setq asking t)
          (pichat-test-wait-until
           (lambda () (member '("a" waiting "") pichat-test-external--reports)) 10 "pause")
          (setq asking nil)
          (pichat-test-wait-until
           (lambda () (member '("a" ok "answer") pichat-test-external--reports)) 15 "answer")
          (should (equal '(started waiting ok)
                         (mapcar #'cadr (reverse pichat-test-external--reports))))))))

  (ert-deftest pichat-integration-external-binding-another-chat-rejects-the-old-id ()
    (pichat-test-external--with-chat (binding _buffer '(:turns [(:text "new")]))
      (let ((session (pichat-external--session (pichat-external-find-binding binding))))
        (pichat-external-unbind binding)
        (let ((new (pichat-external-bind session)))
          (unwind-protect
              (progn
                (pichat-test-external--submit binding "old" "question")
                (pichat-test-external--submit new "new" "question")
                (should (eq 'rejected (car (pichat-test-external--final "old"))))
                (should (equal '(ok "new") (pichat-test-external--wait "new"))))
            (pichat-external-unbind new))))))

  (ert-deftest pichat-integration-external-slash-text-is-not-a-command ()
    (pichat-test-external--with-chat
        (binding _buffer '(:turns [(:text "ok" :expectContextIncludes "Message text: /compact now")]))
      (pichat-test-external--submit binding "a" "/compact now")
      (should (equal '(ok "ok") (pichat-test-external--wait "a")))))

  (ert-deftest pichat-integration-external-reports-model-errors ()
    (pichat-test-external--with-chat (binding _buffer '(:turns [(:error "provider down")]))
      (pichat-test-external--submit binding "a" "question")
      (should (eq 'failed (car (pichat-test-external--wait "a"))))))

  (ert-deftest pichat-integration-external-does-not-start-late-or-unrecorded-prompts ()
    (pichat-test-external--with-chat (binding _buffer '(:turns []))
      (pichat-test-external--submit binding "late" "question" -1)
      (should (eq 'expired (car (pichat-test-external--wait "late"))))
      (let (final)
        (pichat-external-submit binding "unrecorded" "question" (+ (float-time) 60)
                              (lambda (_id status _text)
                                (if (eq status 'started) (error "Disk full") (setq final status))))
        (pichat-test-wait-until (lambda () final) 10 "unrecorded prompt")
        (should (eq 'rejected final))
        (should-not (pichat-session-input-guard session)))))

  (ert-deftest pichat-integration-external-new-session-ends-the-binding ()
    (pichat-test-external--with-chat (binding _buffer '(:turns [(:text "slow" :delayMs 1000)]))
      (pichat-test-external--submit binding "a" "question")
      (should (equal '(ok "slow") (pichat-test-external--wait "a")))
      (pichat-test-external--submit binding "b" "for the old session")
      (pichat-test-rpc-call session "new_session")
      (should (eq 'rejected (car (pichat-test-external--wait "b"))))
      (should-not (pichat-external-find-binding binding))))

  (ert-deftest pichat-integration-external-stopped-runtime-is-uncertain ()
    (pichat-test-with-integration-session (session :script '(:turns []))
      (let (pichat-test-external--reports pichat-external--bindings)
        (pichat-test-with-chat-buffer (buffer session)
          (pichat-test-wait-until
           (lambda () (pichat-job-conversation-available-p session)) 10 "idle chat")
          (let ((binding (pichat-external-bind session)))
            (pichat-external-submit binding "a" "question" (+ (float-time) 60)
                                  (lambda (id status text)
                                    (pichat-test-external--report id status text)
                                    (when (eq status 'started)
                                      (run-at-time 0 nil #'pichat-rpc-stop session))))
            (should (eq 'uncertain (car (pichat-test-external--wait "a"))))
            (should-not (pichat-external-find-binding binding))))))))

(provide 'pichat-test-external)
;;; pichat-test-external.el ends here
