;;; pichat-external.el --- Prompts from outside Emacs for one bound chat -*- lexical-binding: t; -*-

;;; Commentary:

;; Lets a trusted transport outside PiChat, such as a message worker, send
;; prompts to one bound chat and receive the matching answers.
;; The transport owns its connection, durable records and message format.
;; This module owns the binding, the order of prompts and which answer
;; belongs to which prompt.  Nothing here starts, restarts or selects a
;; runtime, or touches a chat's draft.
;;
;; A binding names one runtime process and the Pi session it had loaded.
;; When either changes the binding ends for good, so a delayed prompt can
;; never reach a different conversation.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'pichat-backend)
(require 'pichat-chat)
(require 'pichat-events)
(require 'pichat-job-conversation)
(require 'pichat-pi)
(require 'pichat-rpc)
(require 'pichat-session)

(defgroup pichat-external nil
  "Prompts from outside Emacs."
  :group 'pichat)

(defcustom pichat-external-queue-limit 8
  "Prompts that may wait for one bound chat."
  :type 'natnum)

(defconst pichat-external--interval 0.5
  "Seconds between checks while a binding has work.")

(defconst pichat-external--submit-timeout 30
  "Seconds Pi may take to verify the conversation or accept a prompt.")

(cl-defstruct (pichat-external-binding (:constructor pichat-external--make-binding)
                                     (:copier nil))
  "A bound chat.
ID names this binding, not the runtime or Pi session."
  id address queue active timer handlers)

(cl-defstruct (pichat-external--request (:copier nil))
  id text deadline callback images
  ;; `waiting', `verifying', `submitting', `running' or `done'.
  (phase 'waiting)
  capture guard since settlement paused)

(defvar pichat-external--bindings nil
  "Live bindings, newest first.")

(defun pichat-external--session (binding)
  "Return BINDING's runtime."
  (plist-get (pichat-external-binding-address binding) :session))

(defun pichat-external-find-binding (id)
  "Return the live binding named ID, or nil."
  (seq-find (lambda (binding) (equal id (pichat-external-binding-id binding)))
            pichat-external--bindings))

(defun pichat-external-session-binding (session)
  "Return SESSION's live binding, or nil."
  (seq-find (lambda (binding) (eq session (pichat-external--session binding)))
            pichat-external--bindings))

;;;###autoload
(defun pichat-external-bind (session)
  "Accept external prompts for SESSION's chat and return the binding's ID.
SESSION must be a live, saved Pi conversation with an open chat.  External
prompts use the chat's own tools.  The binding ends when the runtime stops
or restarts, the chat closes, or the runtime loads another Pi session."
  (unless (eq (pichat-session-backend-id session) 'pi)
    (user-error "External prompts need a Pi chat"))
  (when (pichat-external-session-binding session)
    (user-error "This chat already accepts external prompts"))
  (let ((address (pichat-job-conversation-address session)))
    (unless (and address (pichat-session-id session)
                 (pichat-session-session-file session)
                 (pichat-chat-owned-buffer session t))
      (user-error "External prompts need a live chat with a saved Pi session"))
    (let ((binding (pichat-external--make-binding
                    :id (secure-hash 'sha256 (format "%s:%s:%s:%s"
                                                     (pichat-session-id session)
                                                     (float-time) (emacs-pid) (random)))
                    :address address)))
      (dolist (event '(rpc-event transcript-synchronized transcript-sync-failed
                       session-rebinding session-ended))
        (let ((handler (lambda (_session event payload)
                         (pichat-external--event binding event payload))))
          (push (cons event handler) (pichat-external-binding-handlers binding))
          (pichat-on event handler session)))
      (push binding pichat-external--bindings)
      (pichat-external-binding-id binding))))

(defun pichat-external-unbind (id &optional reason)
  "End the binding named ID and return non-nil if it was live.
Its unfinished prompts are reported with the text REASON.  Waiting prompts
are rejected.  An agent run in progress continues in the chat, but its
answer is not reported."
  (when-let* ((binding (pichat-external-find-binding id)))
    (let ((reason (or reason "The chat no longer accepts external prompts"))
          (active (pichat-external-binding-active binding))
          (waiting (pichat-external-binding-queue binding)))
      (setq pichat-external--bindings (delq binding pichat-external--bindings))
      (when-let* ((timer (pichat-external-binding-timer binding)))
        (cancel-timer timer))
      (pcase-dolist (`(,event . ,handler) (pichat-external-binding-handlers binding))
        (pichat-off event handler (pichat-external--session binding)))
      (setf (pichat-external-binding-timer binding) nil
            (pichat-external-binding-queue binding) nil)
      (when active
        (pichat-external--finish
         binding active
         (if (eq (pichat-external--request-phase active) 'verifying) 'rejected 'uncertain)
         reason))
      (dolist (request waiting)
        (pichat-external--finish binding request 'rejected reason)))
    t))

(defun pichat-external-submit (id request-id text deadline callback &optional images)
  "Queue TEXT as a prompt for the binding named ID.
IMAGES, if non-nil, is a vector of images sent with TEXT, in the form
that `pichat-attachments-wire-images' returns.
REQUEST-ID identifies the prompt to the caller, who must not submit the
same one twice.  The prompt waits until the chat is idle and is not started
after DEADLINE, a time in seconds since the epoch.

CALLBACK receives REQUEST-ID, a status and a text:
- `started', just before the prompt is sent.  If CALLBACK fails here, the
  prompt is not sent.
- `waiting', each time the agent run pauses for an answer in the chat, such
  as an approval.
- then one final status: `ok' with the answer, `failed' (the agent run gave
  no answer), `rejected' (never sent), `expired' (DEADLINE passed, never
  sent) or `uncertain' (the prompt may have run).

TEXT is always message content: a leading slash does not run a command."
  (let ((binding (pichat-external-find-binding id)))
    (cond
     ((null binding)
      (funcall callback request-id 'rejected "The bound chat is not available"))
     ((string-blank-p text)
      (funcall callback request-id 'rejected "The prompt is empty"))
     ((>= (length (pichat-external-binding-queue binding)) pichat-external-queue-limit)
      (funcall callback request-id 'rejected "Too many prompts are waiting"))
     (t
      (setf (pichat-external-binding-queue binding)
            (append (pichat-external-binding-queue binding)
                    (list (make-pichat-external--request
                           :id request-id :deadline deadline :callback callback :images images
                           :text (pichat-external--literal text)))))
      (pichat-external--schedule binding)))
    nil))

(defun pichat-external--literal (text)
  "Return TEXT so that Pi cannot expand it as a command, template or skill."
  (let ((text (string-trim text)))
    (if (string-prefix-p "/" text) (concat "Message text: " text) text)))

(defun pichat-external--schedule (binding)
  "Check BINDING again soon while it has work."
  (when (and (memq binding pichat-external--bindings)
             (null (pichat-external-binding-timer binding))
             (or (pichat-external-binding-active binding)
                 (pichat-external-binding-queue binding)))
    (setf (pichat-external-binding-timer binding)
          (run-at-time pichat-external--interval nil
                       (lambda ()
                         (setf (pichat-external-binding-timer binding) nil)
                         (unwind-protect (pichat-external--check binding)
                           (pichat-external--schedule binding)))))))

(defun pichat-external--finish (binding request status text)
  "Report STATUS and TEXT once for REQUEST and release BINDING's chat."
  (unless (eq (pichat-external--request-phase request) 'done)
    (setf (pichat-external--request-phase request) 'done)
    (pichat-external--release binding request)
    (when (eq request (pichat-external-binding-active binding))
      (setf (pichat-external-binding-active binding) nil))
    (condition-case nil
        (funcall (pichat-external--request-callback request)
                 (pichat-external--request-id request) status text)
      (error (message "PiChat could not report an external prompt's result")))))

(defun pichat-external--release (binding request)
  "Let the user send to BINDING's chat again after submitting REQUEST."
  (let ((session (pichat-external--session binding))
        (guard (pichat-external--request-guard request)))
    (when (and guard (eq guard (pichat-session-input-guard session)))
      (setf (pichat-session-input-guard session) nil))
    (setf (pichat-external--request-guard request) nil)))

(defun pichat-external--check (binding)
  "Advance BINDING's prompts, or end BINDING if its chat changed."
  (let ((now (float-time)))
    (if-let* ((lost (pichat-job-conversation-address-lost
                     (pichat-external-binding-address binding))))
        (pichat-external-unbind (pichat-external-binding-id binding) lost)
      (dolist (request (pichat-external-binding-queue binding))
        (when (<= (pichat-external--request-deadline request) now)
          (setf (pichat-external-binding-queue binding)
                (delq request (pichat-external-binding-queue binding)))
          (pichat-external--finish binding request 'expired "")))
      (when-let* ((active (pichat-external-binding-active binding))
                  ((> now (+ (or (pichat-external--request-since active) now)
                             pichat-external--submit-timeout))))
        (pcase (pichat-external--request-phase active)
          ('verifying (pichat-external--retry binding active))
          ('submitting
           (pichat-external--finish binding active 'uncertain "Pi did not confirm the prompt"))))
      (when-let* ((active (pichat-external-binding-active binding))
                  ((eq (pichat-external--request-phase active) 'running)))
        (pichat-external--check-pause binding active))
      (when (and (null (pichat-external-binding-active binding))
                 (pichat-external-binding-queue binding)
                 (pichat-job-conversation-available-p (pichat-external--session binding)))
        (if (pichat-chat-canonical-entry-cache (pichat-external--session binding))
            (pichat-external--verify binding (pop (pichat-external-binding-queue binding)))
          ;; A chat without messages may not have read its transcript yet.
          (with-current-buffer (pichat-session-buffer (pichat-external--session binding))
            (pichat-chat-repaint)))))))

(defun pichat-external--check-pause (binding request)
  "Report when the agent run of BINDING's REQUEST starts to wait for the user."
  (let ((paused (and (memq 'extension-ui
                           (pichat-chat-pending-work
                            (pichat-session-buffer (pichat-external--session binding))))
                     t)))
    (when (and paused (not (pichat-external--request-paused request)))
      (condition-case nil
          (funcall (pichat-external--request-callback request)
                   (pichat-external--request-id request) 'waiting "")
        (error (message "PiChat could not report a waiting external prompt"))))
    (setf (pichat-external--request-paused request) paused)))

(defun pichat-external--retry (binding request)
  "Put unsent REQUEST back at the head of BINDING's queue."
  (pichat-external--release binding request)
  (setf (pichat-external--request-phase request) 'waiting
        (pichat-external--request-capture request) nil
        (pichat-external-binding-active binding) nil
        (pichat-external-binding-queue binding)
        (cons request (pichat-external-binding-queue binding))))

(defvar pichat-external--sending nil
  "Request whose own prompt may pass its input guard.")

(defun pichat-external--verify (binding request)
  "Hold BINDING's idle chat and check it with Pi, then send REQUEST."
  (let* ((session (pichat-external--session binding))
         (capture (ignore-errors (pichat-job-conversation-capture session)))
         (guard (lambda (command)
                  (unless (or (eq pichat-external--sending request)
                              (equal command "abort")
                              (eq (pichat-rpc-command-intent command) 'inspection))
                    (user-error "An external prompt is being sent. Try again in a moment")))))
    (setf (pichat-external-binding-active binding) request
          (pichat-external--request-phase request) 'verifying
          (pichat-external--request-capture request) capture
          (pichat-external--request-since request) (float-time))
    (if (null capture)
        (pichat-external--retry binding request)
      (setf (pichat-external--request-guard request) guard
            (pichat-session-input-guard session) guard)
      (cl-flet ((current-p () (and (eq request (pichat-external-binding-active binding))
                                   (eq capture (pichat-external--request-capture request))
                                   (eq (pichat-external--request-phase request) 'verifying))))
        (condition-case nil
            (pichat-job-conversation-verify
             capture
             (lambda (type success failure)
               (pichat-rpc-send session type nil
                                (lambda (response _session)
                                  (when (current-p) (funcall success response)))
                                (lambda (_response _session)
                                  (when (current-p) (funcall failure "Pi refused the check")))))
             (lambda () (when (current-p) (pichat-external--send binding request)))
             (lambda (_reason) (when (current-p) (pichat-external--retry binding request)))
             guard)
          (error (when (current-p) (pichat-external--retry binding request))))))))

(defun pichat-external--send (binding request)
  "Send verified REQUEST to BINDING's chat."
  (if (<= (pichat-external--request-deadline request) (float-time))
      (pichat-external--finish binding request 'expired "")
    (condition-case nil
        (funcall (pichat-external--request-callback request)
                 (pichat-external--request-id request) 'started "")
      (error (pichat-external--finish binding request 'rejected
                                    "The start of the prompt could not be recorded")))
    (when (eq (pichat-external--request-phase request) 'verifying)
      (setf (pichat-external--request-phase request) 'submitting
            (pichat-external--request-since request) (float-time))
      (condition-case nil
          (let ((pichat-external--sending request))
            (pichat-backend-submit-prompt
             (pichat-external--session binding) (pichat-external--request-text request)
             (pichat-external--request-images request) nil
             (lambda (response _session)
               (when (eq (pichat-external--request-phase request) 'submitting)
                 (pichat-external--release binding request)
                 (if (equal "started" (plist-get (plist-get response :data) :disposition))
                     (setf (pichat-external--request-phase request) 'running)
                   (pichat-external--finish binding request 'uncertain
                                          "Pi did not start a run for the prompt"))))
             (lambda (_response _session)
               (pichat-external--finish binding request 'uncertain "Pi refused the prompt"))))
        (error (pichat-external--finish binding request 'uncertain
                                      "The prompt could not be sent"))))))

(defun pichat-external--event (binding event payload)
  "Handle EVENT with PAYLOAD from BINDING's runtime."
  (let* ((session (pichat-external--session binding))
         (active (pichat-external-binding-active binding))
         (sent (and active (memq (pichat-external--request-phase active) '(submitting running))))
         (settlement (and sent (pichat-external--request-settlement active)))
         (settled (and settlement (>= (or (plist-get payload :settlement-sequence) -1)
                                      settlement))))
    (pcase event
      ((or 'session-ended 'session-rebinding)
       (pichat-external-unbind (pichat-external-binding-id binding)
                             "The chat's runtime or Pi session changed"))
      ('rpc-event
       (when (and sent (null settlement)
                  (eq (plist-get payload :normalized-event) 'agent-settled))
         ;; The chat counts this settlement after this event.
         (setf (pichat-external--request-settlement active)
               (1+ (pichat-chat-settlement-sequence (pichat-session-buffer session))))))
      ('transcript-sync-failed
       (when settled
         (pichat-external--finish binding active 'uncertain "The answer could not be read")))
      ('transcript-synchronized
       (when settled
         (pcase-let ((`(,status . ,text)
                      (condition-case nil
                          (pichat-external--outcome active (plist-get payload :cache))
                        (error '(uncertain . "The answer could not be matched to the prompt")))))
           (pichat-external--finish binding active status text)))))))

(defun pichat-external--entry-text (entry)
  "Return the text of message ENTRY."
  (let ((content (plist-get (plist-get entry :message) :content)))
    (if (stringp content) content
      (mapconcat (lambda (part)
                   (if (equal (plist-get part :type) "text") (or (plist-get part :text) "") ""))
                 content ""))))

(defun pichat-external--outcome (request cache)
  "Return (STATUS . TEXT) for REQUEST from settled entries in CACHE.
Only entries between REQUEST's prompt and the next user message count, so
input the user adds from the chat is never reported."
  (cl-flet ((role (entry) (plist-get (plist-get entry :message) :role)))
    (let* ((boundary (plist-get (plist-get (pichat-external--request-capture request) :destination)
                                :leaf))
           (branch (pichat-pi-entry-cache-active-branch cache))
           (start (and boundary (seq-position branch boundary
                                              (lambda (entry id) (equal id (plist-get entry :id))))))
           (tail (cond ((null boundary) branch)
                       (start (nthcdr (1+ start) branch))))
           (prompt (seq-drop-while (lambda (entry) (not (equal (role entry) "user"))) tail))
           (answers (seq-filter (lambda (entry) (equal (role entry) "assistant"))
                                (seq-take-while (lambda (entry) (not (equal (role entry) "user")))
                                                (cdr prompt))))
           (final (car (last answers)))
           (text (and final (string-trim (pichat-external--entry-text final)))))
      (cond
       ((not (and prompt (equal (pichat-external--entry-text (car prompt))
                                (pichat-external--request-text request))))
        '(uncertain . "The answer could not be matched to the prompt"))
       ((or (null final)
            (member (plist-get (plist-get final :message) :stopReason) '("error" "aborted")))
        '(failed . "The run stopped before it finished"))
       ((string-empty-p text) '(failed . "The run ended without a text answer"))
       (t (cons 'ok text))))))

(provide 'pichat-external)
;;; pichat-external.el ends here
