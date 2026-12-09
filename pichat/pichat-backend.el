;;; pichat-backend.el --- Backend contract for PiChat -*- lexical-binding: t; -*-

;;; Commentary:

;; Small backend boundary shared by session lifecycle and chat orchestration.
;; Backends own their transport/provider state; the UI asks only for explicit
;; operations and capabilities.  This module has no Pi RPC or llm dependency.

;;; Code:

(require 'cl-lib)

(declare-function pichat-session-backend "pichat-session" (session))

(defconst pichat-backend-pi 'pi
  "Backend identity for Pi RPC.")

(cl-defgeneric pichat-backend-id (backend)
  "Return the stable identity symbol for BACKEND.")

(cl-defgeneric pichat-backend-label (backend)
  "Return a human-readable label for BACKEND.")

(cl-defgeneric pichat-backend-capabilities (backend)
  "Return operation capability symbols advertised by BACKEND.")

(cl-defgeneric pichat-backend-session-capabilities (backend session)
  "Return capabilities currently available from BACKEND for SESSION.
A backend can refine its advertised `pichat-backend-capabilities'
for a particular runtime.")

(cl-defgeneric pichat-backend-start (backend session)
  "Start BACKEND for SESSION and return SESSION.")

(cl-defgeneric pichat-backend-stop (backend session)
  "Stop BACKEND for SESSION and return SESSION.")

(cl-defgeneric pichat-backend-alive-p (backend session)
  "Return non-nil if SESSION is live according to BACKEND.")

(cl-defgeneric pichat-backend-submit-preflight
    (backend session message images streaming-behavior)
  "Check if BACKEND can send the prompt to SESSION without sending it.
MESSAGE is the prompt and IMAGES are its attachments.  STREAMING-BEHAVIOR
selects delivery during an active run.  This check does not change state.")

(cl-defgeneric pichat-backend-submit
    (backend session message images streaming-behavior callback error-callback)
  "Submit MESSAGE and optional IMAGES through BACKEND for SESSION.
STREAMING-BEHAVIOR controls delivery during an active run.  Use CALLBACK
for success and ERROR-CALLBACK for rejection.")

(cl-defgeneric pichat-backend-abort (backend session retrying-p callback)
  "Abort current work in SESSION through BACKEND.
RETRYING-P selects an active retry delay instead of an active model run.
CALLBACK receives the reply, if supplied.")

(cl-defgeneric pichat-backend-clear-queue
    (backend session callback error-callback)
  "Clear queued messages for SESSION through BACKEND.
Pass the result to CALLBACK or a failure to ERROR-CALLBACK.")

(cl-defgeneric pichat-backend-new-conversation
    (backend session callback)
  "Start a new conversation for SESSION through BACKEND.
CALLBACK, if supplied, receives the result.")

(cl-defgeneric pichat-backend-request-state
    (backend session callback error-callback)
  "Request current SESSION state through BACKEND.
Pass the result to CALLBACK or a failure to ERROR-CALLBACK.")

(cl-defgeneric pichat-backend-request-transcript
    (backend session cursor callback error-callback)
  "Request SESSION transcript entries after optional CURSOR through BACKEND.
Pass the result to CALLBACK or a failure to ERROR-CALLBACK.")

(cl-defgeneric pichat-backend-request-stats
    (backend session callback error-callback)
  "Request usage statistics for SESSION through BACKEND.
Pass the result to CALLBACK or a failure to ERROR-CALLBACK.")

(cl-defgeneric pichat-backend-set-name (backend session name callback)
  "Set SESSION's local or remote display NAME through BACKEND.
CALLBACK, if supplied, receives the result.")

(cl-defgeneric pichat-backend-cancel-request (backend session request)
  "Cancel BACKEND's REQUEST for SESSION without aborting its active run.")

(cl-defmethod pichat-backend-id ((backend t))
  "Use BACKEND itself if it is a symbol, or its type name otherwise."
  (if (symbolp backend) backend (intern (format "%s" (type-of backend)))))

(cl-defmethod pichat-backend-label ((backend t))
  "Use BACKEND's identity symbol as text."
  (format "%s" (pichat-backend-id backend)))

(cl-defmethod pichat-backend-capabilities ((_backend t))
  "Advertise no capabilities by default."
  nil)

(cl-defmethod pichat-backend-session-capabilities ((backend t) _session)
  "Use BACKEND's advertised capabilities unchanged."
  (pichat-backend-capabilities backend))

(cl-defmethod pichat-backend-submit-preflight
  ((_backend t) _session _message _images _streaming-behavior)
  "Allow submission by default."
  t)

(defun pichat-session-backend-object (session)
  "Return SESSION's backend object, or Pi if unset."
  (or (pichat-session-backend session) pichat-backend-pi))

(defun pichat-session-backend-id (session)
  "Return stable backend identity for SESSION."
  (pichat-backend-id (pichat-session-backend-object session)))

(defun pichat-backend-capable-p (session capability)
  "Return non-nil if SESSION advertises CAPABILITY."
  (and session
       (memq capability
             (pichat-backend-session-capabilities
              (pichat-session-backend-object session) session))))

(defun pichat-backend-require-capability (session capability &optional operation)
  "Require SESSION to advertise CAPABILITY for OPERATION.
Signal a `user-error' before any backend side effect when unavailable."
  (unless session (user-error "No PiChat session"))
  (unless (pichat-backend-capable-p session capability)
    (user-error "%s is unavailable for the %s backend"
                (or operation (format "%s" capability))
                (pichat-backend-label
                 (pichat-session-backend-object session))))
  session)

(defun pichat-backend-scope-key (session scope-key)
  "Return backend-qualified registry key for SESSION and SCOPE-KEY.
For the Pi backend, return SCOPE-KEY unchanged."
  (let ((backend-id (pichat-session-backend-id session)))
    (if (eq backend-id 'pi)
        scope-key
      (list backend-id scope-key))))

(defun pichat-backend-start-session (session)
  "Start SESSION through its backend."
  (pichat-backend-start (pichat-session-backend-object session) session))

(defun pichat-backend-stop-session (session)
  "Stop SESSION through its backend."
  (pichat-backend-stop (pichat-session-backend-object session) session))

(defun pichat-backend-session-alive-p (session)
  "Return non-nil if SESSION is live according to its backend."
  (and session
       (pichat-backend-alive-p
        (pichat-session-backend-object session) session)))

(defun pichat-backend-check-submit
    (session message &optional images streaming-behavior)
  "Check submission of MESSAGE and optional IMAGES for SESSION.
See `pichat-backend-submit-preflight' for STREAMING-BEHAVIOR."
  (pichat-backend-require-capability session 'submit "Prompt submission")
  (when images
    (pichat-backend-require-capability session 'image-input "Image input"))
  (pichat-backend-submit-preflight
   (pichat-session-backend-object session) session message images
   streaming-behavior))

(defun pichat-backend-submit-prompt
    (session message &optional images streaming-behavior callback error-callback)
  "Submit MESSAGE and optional IMAGES for SESSION through its backend.
See `pichat-backend-submit' for STREAMING-BEHAVIOR, CALLBACK and
ERROR-CALLBACK."
  (pichat-backend-check-submit session message images streaming-behavior)
  (pichat-backend-submit
   (pichat-session-backend-object session) session message images
   streaming-behavior callback error-callback))

(defun pichat-backend-abort-session (session &optional retrying-p callback)
  "Abort SESSION through its backend.
See `pichat-backend-abort' for RETRYING-P and CALLBACK."
  (pichat-backend-require-capability session 'abort "Abort")
  (pichat-backend-abort
   (pichat-session-backend-object session) session retrying-p callback))

(defun pichat-backend-clear-session-queue
    (session callback &optional error-callback)
  "Clear SESSION's queued messages through its backend.
See `pichat-backend-clear-queue' for CALLBACK and ERROR-CALLBACK."
  (pichat-backend-require-capability session 'queue-clear "Queue clearing")
  (pichat-backend-clear-queue
   (pichat-session-backend-object session) session callback error-callback))

(defun pichat-backend-start-new-conversation (session &optional callback)
  "Start a new conversation for SESSION through its backend.
See `pichat-backend-new-conversation' for CALLBACK."
  (pichat-backend-require-capability
   session 'new-conversation "New conversation")
  (pichat-backend-new-conversation
   (pichat-session-backend-object session) session callback))

(defun pichat-backend-get-state (session callback &optional error-callback)
  "Request SESSION state through its backend.
See `pichat-backend-request-state' for CALLBACK and ERROR-CALLBACK."
  (pichat-backend-require-capability session 'state "State refresh")
  (pichat-backend-request-state
   (pichat-session-backend-object session) session callback error-callback))

(defun pichat-backend-get-transcript
    (session cursor callback &optional error-callback)
  "Request SESSION transcript after optional CURSOR through its backend.
See `pichat-backend-request-transcript' for CALLBACK and ERROR-CALLBACK."
  (pichat-backend-require-capability
   session 'transcript "Transcript synchronization")
  (pichat-backend-request-transcript
   (pichat-session-backend-object session) session cursor callback
   error-callback))

(defun pichat-backend-get-stats (session callback &optional error-callback)
  "Request SESSION usage statistics through its backend.
See `pichat-backend-request-stats' for CALLBACK and ERROR-CALLBACK."
  (pichat-backend-require-capability session 'stats "Usage statistics")
  (pichat-backend-request-stats
   (pichat-session-backend-object session) session callback error-callback))

(defun pichat-backend-name-session (session name &optional callback)
  "Set SESSION's display NAME through its backend.
See `pichat-backend-set-name' for CALLBACK."
  (pichat-backend-require-capability session 'naming "Session naming")
  (pichat-backend-set-name
   (pichat-session-backend-object session) session name callback))

(defun pichat-backend-cancel-owned-request (session request)
  "Cancel SESSION's backend-owned REQUEST without aborting its active run."
  (when (and session request)
    (pichat-backend-cancel-request
     (pichat-session-backend-object session) session request)))

(provide 'pichat-backend)
;;; pichat-backend.el ends here
