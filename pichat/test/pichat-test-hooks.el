;;; pichat-test-hooks.el --- Public lifecycle hooks -*- lexical-binding: t; -*-

;;; Commentary:

;; Runtime, registry, chat, diagnostics and job run hooks run at their
;; events with the documented arguments, and a failing hook function is
;; reported without interrupting its owner or the other functions.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'pichat-test-support)
(require 'pichat-test-chat-support)
(require 'pichat-test-job-support)
(require 'pichat-hooks)
(require 'pichat)

(defun pichat-test-hooks--fail (&rest _)
  "Signal an error, as a broken hook function would."
  (error "Broken hook function"))

(defmacro pichat-test-hooks--quietly (&rest body)
  "Run BODY, collecting echo-area messages in the list `messages'."
  (declare (indent 0))
  `(let ((messages nil))
     (cl-letf (((symbol-function 'message)
                (lambda (format-string &rest args)
                  (push (apply #'format format-string args) messages))))
       ,@body)))

(ert-deftest pichat-hooks-run-skips-and-reports-a-failing-function ()
  (let* ((calls nil)
         (pichat-runtime-started-functions
          (list (lambda (runtime) (push (list 'global runtime) calls)))))
    (with-temp-buffer
      (setq-local pichat-runtime-started-functions
                  (list (lambda (runtime) (push (list 'local runtime) calls))
                        #'pichat-test-hooks--fail
                        t))
      (pichat-test-hooks--quietly
        (should-not (pichat-hooks-run 'pichat-runtime-started-functions 'rt))
        (should (equal '((local rt) (global rt)) (nreverse calls)))
        (should (cl-some (lambda (text)
                           (string-match-p "pichat-runtime-started-functions.*Broken hook function"
                                           text))
                         messages))))))

(ert-deftest pichat-runtime-hooks-report-process-start-and-requested-stop ()
  (pichat-test-with-clean-state
    (let* ((pichat-rpc-command '("sh" "-c" "cat >/dev/null"))
           (session (pichat-session-make :cwd default-directory))
           (events nil)
           (pichat-runtime-started-functions
            (list #'pichat-test-hooks--fail
                  (lambda (runtime) (push (list 'started runtime) events))))
           (pichat-runtime-stopped-functions
            (list #'pichat-test-hooks--fail
                  (lambda (runtime reason) (push (list 'stopped runtime reason) events)))))
      (pichat-test-hooks--quietly
        (pichat-rpc-start session)
        (should (equal (list (list 'started session)) events))
        (should (process-live-p (pichat-session-process session)))
        (pichat-rpc-stop session)
        (pichat-test-wait-until
         (lambda () (assq 'stopped events)) 2 "stopped hook")
        (should (equal (list 'stopped session 'stopped) (car events)))
        ;; Stopping a stopped runtime again is not another stop.
        (pichat-rpc-stop session)
        (should (= 2 (length events)))))))

(ert-deftest pichat-runtime-stopped-hook-reports-an-unexpected-exit-as-error ()
  (pichat-test-with-clean-state
    (let* ((pichat-rpc-command '("sh" "-c" "exit 3"))
           (session (pichat-session-make :cwd default-directory))
           (stops nil)
           (pichat-runtime-stopped-functions
            (list (lambda (runtime reason) (push (cons runtime reason) stops)))))
      (pichat-rpc-start session)
      (pichat-test-wait-until (lambda () stops) 2 "stopped hook after exit")
      (should (equal (list (cons session 'error)) stops))
      (should (eq 'error (pichat-session-state session)))
      ;; Stopping the failed runtime is not another stop.
      (pichat-rpc-stop session)
      (should (= 1 (length stops))))))

(ert-deftest pichat-runtime-source-changed-hook-reports-new-pi-session ()
  (pichat-test-with-unit-session (session proc)
    (let* ((changes nil)
          (pichat-runtime-source-changed-functions
           (list #'pichat-test-hooks--fail
                 (lambda (runtime previous)
                   (push (list runtime previous (pichat-session-id runtime)) changes)))))
      (cl-flet ((reply (id)
                  (let ((request (pichat-rpc-get-state session #'ignore)))
                    (pichat-rpc--process-filter
                     proc (format "{\"type\":\"response\",\"id\":%S,\"command\":\"get_state\",\"success\":true,\"data\":{\"sessionId\":%S}}\n"
                                  request id)))))
        (pichat-test-hooks--quietly
          (reply "first")
          (reply "first")
          (reply "second"))
        (should (equal (list (list session nil "first")
                             (list session "first" "second"))
                       (nreverse changes)))))))

(ert-deftest pichat-runtime-registry-hooks-survive-failing-observers ()
  (pichat-test-with-clean-state
    (let* ((session (pichat-session-make :cwd default-directory))
           (changes nil)
           (forgotten nil)
           (pichat-runtime-registry-changed-functions
            (list #'pichat-test-hooks--fail
                  (lambda (change runtime) (push (cons change runtime) changes))))
           (pichat-runtime-forgotten-functions
            (list #'pichat-test-hooks--fail
                  (lambda (runtime) (push runtime forgotten)))))
      (cl-letf (((symbol-function 'pichat-session-alive-p) (lambda (_) t)))
        (pichat-test-hooks--quietly
          (pichat-register-session session)
          (pichat-set-default-session session)
          (should (pichat-session-default-p session))
          (cl-letf (((symbol-function 'pichat-session-alive-p) (lambda (_) nil)))
            (should (pichat-forget-session session)))))
      ;; A failing observer leaves neither the preferred designation nor
      ;; the runtime half removed.
      (should-not (pichat-session-default-p session))
      (should-not (memq session (pichat-session-list)))
      (should (equal (list (cons 'added session)
                           (cons 'default-changed session)
                           (cons 'default-changed session)
                           (cons 'removed session))
                     (nreverse changes)))
      (should (equal (list session) forgotten)))))

(ert-deftest pichat-chat-source-reset-hook-failure-still-requests-the-new-transcript ()
  (pichat-test-with-unit-session (session proc)
    (setf (pichat-session-id session) "first")
    (pichat-test-with-chat-buffer (chat session)
      (let ((reset nil)
            (sent nil))
        (add-hook 'pichat-chat-source-reset-hook #'pichat-test-hooks--fail nil t)
        (add-hook 'pichat-chat-source-reset-hook (lambda () (setq reset (buffer-name))) 90 t)
        (cl-letf (((symbol-function 'pichat-chat--request-sync)
                   (lambda (&rest _) (setq sent t))))
          (setf (pichat-session-id session) "second")
          (pichat-test-hooks--quietly
            (pichat-emit session 'session-state-changed)))
        (should (equal (buffer-name chat) reset))
        (should sent)))))

(ert-deftest pichat-diagnostics-failing-provider-keeps-other-sections ()
  (let* ((session (pichat-session-make))
         (pichat-diagnostics-section-functions
          (list (lambda (_session) '(("First" "first-record")))
                #'pichat-test-hooks--fail
                (lambda (_session) '(("Last" "last-record")))))
         (sections (pichat-chat-diagnostics-sections session)))
    (should (equal '("Runtime / transport" "First" "Diagnostics provider failed" "Last")
                   (mapcar #'car sections)))
    (let ((record (car (cdr (assoc "Diagnostics provider failed" sections)))))
      (should (string-match-p "pichat-test-hooks--fail: Broken hook function"
                              (pichat-diagnostic-summary record))))))

(ert-deftest pichat-job-run-finished-hook-runs-once-per-finished-run ()
  (pichat-test-with-job-executor ()
    (let* ((pichat-jobs-max-concurrency 1)
           (_blocker (pichat-job-claim store (pichat-job-enqueue store (pichat-test-job-spec project-dir))))
           (finished nil)
           (pichat-job-run-finished-functions
            (list #'pichat-test-hooks--fail
                  (lambda (run) (push run finished)))))
      (pichat-test-hooks--quietly
        (let ((id (pichat-job-executor-submit executor (pichat-test-job-spec project-dir))))
          (should-not finished)
          (pichat-job-executor-cancel executor id)
          (should (equal (list id) (mapcar (lambda (run) (plist-get run :id)) finished)))
          (should (equal "finished" (plist-get (car finished) :state)))
          (should (equal "cancelled" (plist-get (car finished) :result)))
          ;; Later changes do not report the same run again.
          (pichat-job-executor-submit executor (pichat-test-job-spec project-dir))
          (should (= 1 (length finished))))))))

(ert-deftest pichat-job-run-finished-hook-skips-runs-finished-before-the-executor ()
  (pichat-test-with-temp-dir directory
    (let* ((store (pichat-job-store-open (expand-file-name "jobs.json" directory)))
           (old (pichat-job-enqueue store (pichat-test-job-spec directory)))
           (pichat-jobs-max-concurrency 1)
           (finished nil)
           (pichat-job-run-finished-functions
            (list (lambda (run) (push (plist-get run :id) finished))))
           executor)
      (pichat-job-cancel-queued store old)
      (setq executor (pichat-job-executor-open store))
      ;; Hold the only slot, so that no runtime starts.
      (pichat-job-claim store (pichat-job-enqueue store (pichat-test-job-spec directory)))
      (unwind-protect
          (let ((new (pichat-job-executor-submit executor (pichat-test-job-spec directory))))
            (pichat-job-executor-cancel executor new)
            (should (equal (list new) finished)))
        (pichat-job-executor-schedule-stop executor)))))

(provide 'pichat-test-hooks)
;;; pichat-test-hooks.el ends here
