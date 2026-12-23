;;; pichat-chat-request.el --- Extension UI requests in a chat -*- lexical-binding: t; -*-

;;; Commentary:

;; Track the dialogs Pi extensions wait on, and read and send their answers.
;;
;; Each chat keeps its requests by ID until an answer or cancellation was
;; handed to the process, or the request became void: the process ended, the
;; timeout Pi set itself passed, or the agent run of an Emacs-defined tool
;; call settled.  Nothing else removes a request.  A reply is a notification
;; without acknowledgment, so a failed one is never repeated automatically.
;;
;; A request is `queued' until its chat is selected.  A short one then opens
;; its prompt.  A long one, or one whose prompt or reply failed, becomes
;; `deferred' or `failed' and holds back later requests until the user
;; reviews it with `pichat-chat-review-request'.  The review view is only a
;; view: it carries a capture of its request, and closing it changes nothing.
;;
;; Requests of the PiChat bridge are queued here as well, but
;; `pichat-bridge-transport.el' prompts for them and answers them.  Such a
;; call is not repeated after a failure, because the tool may have run.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'ansi-color)
(require 'pichat-session)
(require 'pichat-events)
(require 'pichat-backend)
(require 'pichat-rpc)
(require 'pichat-bridge-transport)
(require 'pichat-tools)
(require 'pichat-chat-diagnostics)
(require 'pichat-completion)
(require 'pichat-buffer-name)
(require 'pichat-view)

(defvar pichat-chat-session)
(defvar pichat-chat--source-generation)
(defvar pichat-chat--restart-staging)
(declare-function pichat-chat--render-extension-widgets "pichat-chat" ())
(declare-function pichat-chat-owned-buffer "pichat-chat"
                  (session &optional current-source))
(declare-function pichat-chat-ensure "pichat-chat" (session &optional synchronize))

(defconst pichat-chat-request-reason-width 60
  "Columns of a request's reason in panels, messages and summaries.")

(defconst pichat-chat-request-short-option-width 30
  "Widest option, in columns, offered as a single-key choice.")

(defvar-local pichat-chat--pending-ui-count 0
  "Number of pending dialog-like extension UI requests.")

(defvar-local pichat-chat--pending-ui-requests nil
  "Hash table of pending dialog extension UI requests by request id.")

(defvar-local pichat-chat--ui-request-info nil
  "Hash table of tracking plists by request id.
:order is the arrival number, :state one of `queued', `deferred' and
`failed', :problem what failed (`prompt' or `reply'), and :timer the
timer that retires the request once Pi stopped waiting.")

(defvar-local pichat-chat--ui-request-order 0
  "Arrival number of the newest request.")

(defvar-local pichat-chat--pending-ui-queue nil
  "Dialog extension UI requests waiting to start by themselves.")

(defvar-local pichat-chat--active-ui-request nil
  "Capture of the request whose answer is being read.")

(defvar-local pichat-chat--scheduled-ui-request nil
  "Request id scheduled for an eligibility-checked interaction.")

(defvar-local pichat-chat--scheduled-ui-timer nil
  "Timer scheduled to activate `pichat-chat--scheduled-ui-request'.")

(defvar-local pichat-chat--ui-schedule-generation 0
  "Generation used to reject stale extension UI activation callbacks.")

(defvar-local pichat-chat--request-panel nil
  "Text of the waiting-request panel as last inserted, or nil.")

(defun pichat-chat-request-initialize ()
  "Start tracking requests in the current chat buffer."
  (setq pichat-chat--pending-ui-count 0
        pichat-chat--pending-ui-requests (make-hash-table :test #'equal)
        pichat-chat--ui-request-info (make-hash-table :test #'equal)
        pichat-chat--ui-request-order 0
        pichat-chat--pending-ui-queue nil
        pichat-chat--active-ui-request nil
        pichat-chat--scheduled-ui-request nil
        pichat-chat--scheduled-ui-timer nil
        pichat-chat--ui-schedule-generation 0
        pichat-chat--request-panel nil))

;;; Text of a request

(defun pichat-chat--ui-request-text (raw key)
  "Return RAW's value for KEY as a string, or nil when absent."
  (when-let* ((value (plist-get raw key)))
    (if (stringp value) value (format "%s" value))))

(defun pichat-chat--ui-request-options (raw)
  "Return the options of select request RAW as a list."
  (append (plist-get raw :options) nil))

(defun pichat-chat--ui-request-prompt (raw)
  "Return the minibuffer prompt that shows all of RAW's question."
  (pcase (plist-get raw :method)
    ("confirm"
     (format "%s: %s? "
             (or (pichat-chat--ui-request-text raw :title) "Pi asks")
             (string-remove-suffix
              "?" (string-trim-right
                   (or (pichat-chat--ui-request-text raw :message) "Confirm")))))
    (method
     (concat (string-trim-right
              (or (pichat-chat--ui-request-text raw :title)
                  (format "Pi %s" method)))
             ": "))))

(defun pichat-chat--ui-request-long-p (raw &optional width)
  "Return non-nil if RAW does not fit one minibuffer line of WIDTH columns.
Measure the prompt and what it offers.  WIDTH defaults to the minibuffer's."
  (let ((width (or width (window-width (minibuffer-window)))))
    (cl-some (lambda (text)
               (or (string-match-p "[\n\r\v\f\u2028\u2029]" text)
                   ;; The cursor needs the last column.
                   (>= (string-width text) width)))
             (cons (pichat-chat--ui-request-prompt raw)
                   (pcase (plist-get raw :method)
                     ("select" (pichat-chat--ui-request-options raw))
                     ("input" (ensure-list (pichat-chat--ui-request-text raw :placeholder)))
                     ("editor" (ensure-list (pichat-chat--ui-request-text raw :prefill))))))))

(defun pichat-chat--ui-request-reason (raw)
  "Return a short, redacted reason for request RAW.
Use only the first line of its title: extensions put the command or file
they ask about below it."
  (if (pichat-bridge-transport-request-p raw)
      "Emacs-defined tool call"
    (let ((line (string-trim
                 (car (split-string
                       (ansi-color-filter-apply
                        (or (pichat-chat--ui-request-text raw :title) ""))
                       "[\n\r\v\f\u2028\u2029]")))))
      (if (string-empty-p line)
          (format "Pi extension request (%s)" (plist-get raw :method))
        (truncate-string-to-width
         (pichat-chat-diagnostics-safe-summary-text line)
         pichat-chat-request-reason-width nil nil "…")))))

;;; Tracking

(defun pichat-chat--ui-request-get (id key)
  "Return tracking property KEY of request ID."
  (plist-get (gethash id pichat-chat--ui-request-info) key))

(defun pichat-chat--ui-request-put (id &rest properties)
  "Set tracking PROPERTIES, a plist, of request ID."
  (let ((info (gethash id pichat-chat--ui-request-info)))
    (cl-loop for (key value) on properties by #'cddr
             do (setq info (plist-put info key value)))
    (puthash id info pichat-chat--ui-request-info)))

(defun pichat-chat--ui-request-pending ()
  "Return the current chat's pending requests, oldest first."
  (when (hash-table-p pichat-chat--pending-ui-requests)
    (let (requests)
      (maphash (lambda (id raw)
                 (push (cons (or (pichat-chat--ui-request-get id :order) 0) raw)
                       requests))
               pichat-chat--pending-ui-requests)
      (mapcar #'cdr (sort requests (lambda (a b) (< (car a) (car b))))))))

(defun pichat-chat--ui-request-blocked ()
  "Return the oldest request that waits for a review, or nil."
  (cl-find-if (lambda (raw)
                (memq (pichat-chat--ui-request-get (plist-get raw :id) :state)
                      '(deferred failed)))
              (pichat-chat--ui-request-pending)))

(defun pichat-chat--ui-request-capture (raw)
  "Return a capture of pending request RAW in the current chat.
It stops being current when the request, process or source changes."
  (list :buffer (current-buffer) :session pichat-chat-session
        :process (pichat-session-process pichat-chat-session)
        :generation (pichat-session-process-generation pichat-chat-session)
        :source pichat-chat--source-generation
        :id (plist-get raw :id) :raw raw))

(defun pichat-chat--ui-request-tracked-p (capture)
  "Return non-nil if CAPTURE's request is still pending in its chat."
  (let ((buffer (plist-get capture :buffer)))
    (and (buffer-live-p buffer)
         (with-current-buffer buffer
           (and (hash-table-p pichat-chat--pending-ui-requests)
                (eq (plist-get capture :raw)
                    (gethash (plist-get capture :id)
                             pichat-chat--pending-ui-requests)))))))

(defun pichat-chat--ui-request-current-p (capture)
  "Return non-nil if CAPTURE's request may be answered now."
  (let ((buffer (plist-get capture :buffer))
        (session (plist-get capture :session)))
    (and (pichat-chat--ui-request-tracked-p capture)
         (pichat-session-alive-p session)
         (eq (plist-get capture :process) (pichat-session-process session))
         (eql (plist-get capture :generation)
              (pichat-session-process-generation session))
         (eq buffer (pichat-session-buffer session))
         (with-current-buffer buffer
           (and (eq session pichat-chat-session)
                (not pichat-chat--restart-staging)
                (eql (plist-get capture :source)
                     pichat-chat--source-generation))))))

(defun pichat-chat--update-pending-ui-count ()
  "Synchronize and publish the current chat's pending user-input count."
  (let ((old pichat-chat--pending-ui-count)
        (count (if (hash-table-p pichat-chat--pending-ui-requests)
                   (hash-table-count pichat-chat--pending-ui-requests)
                 0)))
    (setq pichat-chat--pending-ui-count count)
    (force-mode-line-update)
    (pichat-chat--refresh-request-panel)
    (when (and pichat-chat-session (/= old count))
      (pichat-emit pichat-chat-session 'user-input-pending-changed
                   :count count))))

(defun pichat-chat--remove-queued-ui-request (id)
  "Keep request ID from starting by itself."
  (when (equal id pichat-chat--scheduled-ui-request)
    (pichat-chat--cancel-scheduled-ui-request))
  (setq pichat-chat--pending-ui-queue
        (cl-remove-if (lambda (raw) (equal id (plist-get raw :id)))
                      pichat-chat--pending-ui-queue)))

(defun pichat-chat--retire-ui-request (id)
  "Forget request ID, which was answered or became void.
The caller publishes the new count."
  (when-let* ((timer (pichat-chat--ui-request-get id :timer))
              ((timerp timer)))
    (cancel-timer timer))
  (pichat-chat--remove-queued-ui-request id)
  (remhash id pichat-chat--ui-request-info)
  (remhash id pichat-chat--pending-ui-requests))

(defun pichat-chat--expire-ui-request (capture)
  "Retire CAPTURE's request, whose own timeout Pi has already applied."
  (when (pichat-chat--ui-request-tracked-p capture)
    (with-current-buffer (plist-get capture :buffer)
      (pichat-chat--retire-ui-request (plist-get capture :id))
      (pichat-chat--update-pending-ui-count)
      (pichat-chat--maybe-start-next-ui-request))))

(defun pichat-chat--queue-extension-ui-request (session raw &optional received)
  "Queue dialog RAW for focus-gated serialized interaction with SESSION.
RECEIVED is the `float-time' it arrived, if not now."
  (let ((id (plist-get raw :id))
        (timeout (plist-get raw :timeout)))
    (unless (gethash id pichat-chat--pending-ui-requests)
      (puthash id raw pichat-chat--pending-ui-requests)
      (pichat-chat--ui-request-put
       id :state 'queued :order (cl-incf pichat-chat--ui-request-order))
      (setq pichat-chat--pending-ui-queue
            (append pichat-chat--pending-ui-queue (list raw)))
      (when (and (numberp timeout) (> timeout 0))
        (pichat-chat--ui-request-put
         id :timer
         (run-at-time (max 0 (- (+ (or received (float-time)) (/ timeout 1000.0))
                                (float-time)))
                      nil #'pichat-chat--expire-ui-request
                      (pichat-chat--ui-request-capture raw)))))
    (pichat-rpc-claim-ui-request session id)
    (pichat-chat--update-pending-ui-count)
    (pichat-chat--maybe-start-next-ui-request session)))

(defun pichat-chat-request-adopt (session)
  "Queue the requests SESSION received while it had no chat."
  (unless pichat-chat--restart-staging
    (dolist (entry (pichat-rpc-unclaimed-ui-requests session))
      (pichat-chat--queue-extension-ui-request
       session (car entry) (nth 1 entry)))))

(defun pichat-chat--cancel-pending-ui-requests ()
  "Cancel every dialog request owned by the current chat buffer.
A request whose cancellation fails is held for the runtime's next chat."
  (pichat-chat--cancel-scheduled-ui-request)
  (let ((session pichat-chat-session))
    (dolist (raw (pichat-chat--ui-request-pending))
      (pichat-chat--retire-ui-request (plist-get raw :id))
      (when (and session (pichat-session-alive-p session)
                 (pichat-backend-capable-p session 'extension-ui))
        (condition-case err
            (pichat-rpc-extension-ui-cancel session (plist-get raw :id))
          (error
           (pichat-chat--record-ui-request-failure session 'reply err)
           (pichat-rpc-hold-ui-request session raw)))))
    (setq pichat-chat--pending-ui-queue nil
          pichat-chat--active-ui-request nil)
    (pichat-chat--update-pending-ui-count)))

;;; Sending

(defun pichat-chat--record-ui-request-failure (session problem condition)
  "Record in SESSION's diagnostics that PROBLEM failed with CONDITION.
Keep only the error symbol: its data can quote the request."
  (ignore-errors
    (pichat-chat-diagnostics-record
     session :origin 'extension-ui :condition (list (car condition))
     :message (if (eq problem 'reply)
                  "Reply to a Pi extension request failed"
                "Prompt for a Pi extension request failed"))))

(defun pichat-chat--defer-ui-request (capture)
  "Leave CAPTURE's request pending until the user reviews it."
  (when (pichat-chat--ui-request-tracked-p capture)
    (with-current-buffer (plist-get capture :buffer)
      (pichat-chat--ui-request-put (plist-get capture :id) :state 'deferred))))

(defun pichat-chat--fail-ui-request (capture problem condition)
  "Keep CAPTURE's request after PROBLEM failed with CONDITION."
  (when (pichat-chat--ui-request-tracked-p capture)
    (with-current-buffer (plist-get capture :buffer)
      (pichat-chat--ui-request-put (plist-get capture :id)
                                   :state 'failed :problem problem)
      (pichat-chat--record-ui-request-failure
       (plist-get capture :session) problem condition)
      (message (if (eq problem 'reply)
                   "Could not confirm the reply to Pi. The request stays pending"
                 "Could not show the request from Pi. It stays pending")))))

(defun pichat-chat--complete-ui-request (session id method value)
  "Respond to dialog ID for SESSION using METHOD-specific VALUE."
  (pichat-backend-require-capability
   session 'extension-ui "Pi extension UI")
  (if (string= method "confirm")
      (pichat-rpc-extension-ui-confirm session id value)
    (pichat-rpc-extension-ui-value session id value)))

(defun pichat-chat--deliver-ui-answer (capture decision)
  "Send DECISION for CAPTURE's request and return non-nil if it was sent.
DECISION is (answer . VALUE) or (cancel).  Send nothing if the request
changed since it was captured."
  (cond
   ((not (pichat-chat--ui-request-current-p capture))
    (if (pichat-bridge-transport-request-p (plist-get capture :raw))
        (pichat-chat--fail-ui-request capture 'reply '(error))
      (pichat-chat--defer-ui-request capture)
      (message "The request changed meanwhile. Nothing was sent"))
    nil)
   (t
    (let ((session (plist-get capture :session))
          (id (plist-get capture :id)))
      (condition-case err
          (progn
            (if (eq (car decision) 'cancel)
                (pichat-rpc-extension-ui-cancel session id)
              (pichat-chat--complete-ui-request
               session id (plist-get (plist-get capture :raw) :method)
               (cdr decision)))
            (when (pichat-chat--ui-request-tracked-p capture)
              (with-current-buffer (plist-get capture :buffer)
                (pichat-chat--retire-ui-request id)))
            t)
        ((error quit)
         (pichat-chat--fail-ui-request capture 'reply err)
         nil))))))

;;; Reading answers

(defun pichat-chat--read-extension-editor (prompt prefill)
  "Read multiline extension editor content using PROMPT and PREFILL."
  (let ((map (copy-keymap minibuffer-local-map)))
    (define-key map (kbd "C-j") #'newline)
    (read-from-minibuffer prompt prefill map)))

(defun pichat-chat--complete-ui-option (prompt options)
  "Read one of OPTIONS with PROMPT and return it unchanged.
Keep their order, record no history and refuse an empty answer."
  (let* ((completion-extra-properties
          '(:category pichat-request-option
            :display-sort-function identity :cycle-sort-function identity))
         (choice (completing-read prompt options nil t nil t)))
    (or (car (member choice options))
        (user-error "No option chosen. The request stays pending"))))

(defun pichat-chat--choose-ui-option (options)
  "Read one of OPTIONS after a review and return it unchanged."
  (if (and (<= 2 (length options) 4)
           (not (cl-some (lambda (option)
                           (or (string-search "\n" option)
                               (> (string-width option)
                                  pichat-chat-request-short-option-width)))
                         options)))
      ;; Digits rather than initials: a repeated `a' must not approve.
      (let ((choice (read-multiple-choice
                     "Answer"
                     (cl-loop for option in options for key from ?1
                              collect (list key (substring-no-properties option))))))
        (nth (- (car choice) ?1) options))
    (pichat-chat--complete-ui-option "Answer: " options)))

(defun pichat-chat--read-ui-answer (raw &optional reviewed)
  "Read and return the answer to request RAW.
REVIEWED non-nil means that a review shows the question, so the prompt
does not repeat it."
  (let ((prompt (if reviewed "Answer: " (pichat-chat--ui-request-prompt raw))))
    (pcase (plist-get raw :method)
      ("confirm" (yes-or-no-p (if reviewed "Answer yes to Pi's question? " prompt)))
      ("input" (read-string prompt nil 'pichat-extension-input-history
                            (or (plist-get raw :placeholder) "")))
      ("select" (let ((options (pichat-chat--ui-request-options raw)))
                  (if reviewed
                      (pichat-chat--choose-ui-option options)
                    (pichat-chat--complete-ui-option prompt options))))
      ("editor" (pichat-chat--read-extension-editor
                 prompt (or (plist-get raw :prefill) ""))))))

;;; Requests that start by themselves

(defun pichat-chat--cancel-scheduled-ui-request ()
  "Cancel any pending activation callback owned by the current chat."
  (when (timerp pichat-chat--scheduled-ui-timer)
    (cancel-timer pichat-chat--scheduled-ui-timer))
  (cl-incf pichat-chat--ui-schedule-generation)
  (setq pichat-chat--scheduled-ui-request nil
        pichat-chat--scheduled-ui-timer nil))

(defun pichat-chat--ui-request-eligible-p (session id)
  "Return non-nil when SESSION request ID may interact in this chat now."
  (and (eq session pichat-chat-session)
       (pichat-session-alive-p session)
       (pichat-backend-capable-p session 'extension-ui)
       (hash-table-p pichat-chat--pending-ui-requests)
       (gethash id pichat-chat--pending-ui-requests)
       (null pichat-chat--active-ui-request)
       (not (active-minibuffer-window))
       (not (window-minibuffer-p (selected-window)))
       (eq (window-buffer (selected-window)) (current-buffer))
       ;; Batch tests have no display focus.  Interactive frames must be
       ;; focused so a timer cannot open an unseen minibuffer.
       (or noninteractive (frame-focus-state (selected-frame)))))

(defun pichat-chat--start-bridge-request (capture)
  "Prompt for and answer CAPTURE's Emacs-defined tool call."
  (let ((pichat-tools-request-live-function
         (lambda () (pichat-chat--ui-request-tracked-p capture))))
    (condition-case err
        (progn
          (unless (pichat-bridge-transport-handle
                   (plist-get capture :session) (plist-get capture :raw))
            (error "Unsupported PiChat bridge request"))
          (when (pichat-chat--ui-request-tracked-p capture)
            (with-current-buffer (plist-get capture :buffer)
              (pichat-chat--retire-ui-request (plist-get capture :id)))))
      (quit (pichat-chat--deliver-ui-answer capture '(cancel)))
      (error (pichat-chat--fail-ui-request capture 'reply err)))))

(defun pichat-chat--start-ui-request (capture)
  "Prompt for CAPTURE's request, or defer it if it is too long to prompt."
  (let ((raw (plist-get capture :raw)))
    (condition-case err
        (if (pichat-chat--ui-request-long-p raw)
            (progn
              (pichat-chat--defer-ui-request capture)
              (message "Pi waits for your answer: %s"
                       (pichat-chat--ui-request-reason raw)))
          (pichat-chat--deliver-ui-answer
           capture
           (condition-case nil
               (cons 'answer (pichat-chat--read-ui-answer raw))
             (quit '(cancel)))))
      (user-error
       (pichat-chat--defer-ui-request capture)
       (message "%s" (error-message-string err)))
      (error (pichat-chat--fail-ui-request capture 'prompt err)))))

(defun pichat-chat--release-active-ui-request (capture)
  "Finish interacting with CAPTURE's request and publish the result."
  (let ((buffer (plist-get capture :buffer)))
    (when (buffer-live-p buffer)
      (with-current-buffer buffer
        (when (eq capture pichat-chat--active-ui-request)
          (setq pichat-chat--active-ui-request nil))
        (pichat-chat--update-pending-ui-count)
        (pichat-chat--maybe-start-next-ui-request)))))

(defun pichat-chat--run-extension-ui-request
    (buffer session id generation)
  "Activate SESSION request ID in BUFFER for scheduling GENERATION."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (when (and (= generation pichat-chat--ui-schedule-generation)
                 (equal id pichat-chat--scheduled-ui-request))
        (setq pichat-chat--scheduled-ui-request nil
              pichat-chat--scheduled-ui-timer nil)
        (when (pichat-chat--ui-request-eligible-p session id)
          (let* ((raw (gethash id pichat-chat--pending-ui-requests))
                 (capture (pichat-chat--ui-request-capture raw)))
            (setq pichat-chat--active-ui-request capture)
            (pichat-chat--remove-queued-ui-request id)
            (unwind-protect
                (if (pichat-bridge-transport-request-p raw)
                    (pichat-chat--start-bridge-request capture)
                  (pichat-chat--start-ui-request capture))
              (pichat-chat--release-active-ui-request capture))))))))

(defun pichat-chat--resume-ui-on-focus ()
  "Schedule queued dialogs when the selected frame gains focus."
  (when (eq (frame-focus-state (selected-frame)) t)
    (pichat-chat--maybe-start-next-ui-request)))

(defun pichat-chat--maybe-start-next-ui-request (&optional session)
  "Schedule SESSION's next queued dialog if its chat is selected.
A request that waits for a review holds back the ones after it."
  (let* ((session (or session pichat-chat-session))
         (raw (car pichat-chat--pending-ui-queue))
         (id (and raw (plist-get raw :id))))
    (when (and session id
               (null pichat-chat--scheduled-ui-request)
               (pichat-chat--ui-request-eligible-p session id)
               (not (pichat-chat--ui-request-blocked)))
      (let ((generation (cl-incf pichat-chat--ui-schedule-generation)))
        (setq pichat-chat--scheduled-ui-request id
              pichat-chat--scheduled-ui-timer
              (run-at-time 0 nil #'pichat-chat--run-extension-ui-request
                           (current-buffer) session id generation))))))

;;; Summaries

(defun pichat-chat-pending-user-input-count (session)
  "Return how many requests of SESSION wait for the user.
Include requests that arrived while the runtime had no chat."
  (let ((buffer (pichat-chat-owned-buffer session)))
    (+ (if buffer (buffer-local-value 'pichat-chat--pending-ui-count buffer) 0)
       (if session (length (pichat-rpc-unclaimed-ui-requests session)) 0))))

(defun pichat-chat-pending-user-input-reason (session)
  "Return a short reason for SESSION's oldest waiting request, or nil.
It never holds the full text the extension asks about."
  (let* ((buffer (pichat-chat-owned-buffer session))
         (raw (or (and buffer
                       (with-current-buffer buffer
                         (car (pichat-chat--ui-request-pending))))
                  (caar (pichat-rpc-unclaimed-ui-requests session)))))
    (and raw (pichat-chat--ui-request-reason raw))))

(defun pichat-chat-pending-user-input-summary (session)
  "Return a bounded attention summary for SESSION, or nil.
Reading this never activates a dialog or selects its owning chat."
  (let ((count (pichat-chat-pending-user-input-count session))
        (reason (pichat-chat-pending-user-input-reason session)))
    (when (> count 0)
      (format "%d pending request%s%s" count (if (= count 1) "" "s")
              (if reason (concat " — " reason) "")))))

(defun pichat-chat-request-remind ()
  "Say so if an extension of the current chat still waits for an answer."
  (when-let* ((raw (cl-find-if-not #'pichat-bridge-transport-request-p
                                   (pichat-chat--ui-request-pending))))
    (message "Pi still waits for your answer: %s"
             (pichat-chat--ui-request-reason raw))))

(defvar pichat-chat-request-panel-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "RET") #'pichat-chat-review-request)
    (define-key map [return] #'pichat-chat-review-request)
    map)
  "Keymap of the waiting-request panel above the prompt.")

(defun pichat-chat--request-panel-text ()
  "Return the panel text for a request that waits for a review, or nil."
  (when-let* ((raw (pichat-chat--ui-request-blocked)))
    (let ((more (1- (hash-table-count pichat-chat--pending-ui-requests))))
      (concat
       (propertize "├ waiting for your answer ────────────\n" 'face 'shadow)
       (propertize
        (concat (pichat-chat--ui-request-reason raw)
                (if (eq 'failed (pichat-chat--ui-request-get
                                 (plist-get raw :id) :state))
                    " · failed" "")
                (if (> more 0) (format " · %d more" more) "")
                "\n")
        'face 'warning 'keymap pichat-chat-request-panel-map
        'mouse-face 'highlight 'help-echo "RET: review the request")
       (propertize "RET on item / C-c C-a v: review\n" 'face 'shadow)))))

(defun pichat-chat-request-insert-panel ()
  "Insert the waiting-request panel at point.
The caller owns region protection."
  (let ((text (pichat-chat--request-panel-text)))
    (setq pichat-chat--request-panel text)
    (when text (insert text))))

(defun pichat-chat--refresh-request-panel ()
  "Redraw the waiting-request panel if its text changed.
A failed redraw leaves the requests as they are."
  (unless (equal (pichat-chat--request-panel-text) pichat-chat--request-panel)
    (condition-case err
        (pichat-chat--render-extension-widgets)
      (error
       (pichat-chat--record-ui-request-failure
        pichat-chat-session 'prompt err)))))

;;; Review

(defvar-local pichat-chat--review-capture nil
  "Capture of the request this review shows.")

(defvar pichat-chat-request-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map pichat-view-mode-map)
    (define-key map (kbd "a") #'pichat-chat-request-answer)
    (define-key map (kbd "k") #'pichat-chat-request-cancel)
    (define-key map (kbd "g") #'revert-buffer)
    (define-key map (kbd "q") #'quit-window)
    (define-key map (kbd "?") #'describe-mode)
    map)
  "Keymap for `pichat-chat-request-mode'.")

(define-derived-mode pichat-chat-request-mode pichat-view-mode "PiChat-Request"
  "Read a Pi extension's request in full before answering it.

\\<pichat-chat-request-mode-map>\\[pichat-chat-request-answer] reads your \
answer and sends it.  \\[pichat-chat-request-cancel] cancels
the request without an answer.  Closing this view sends nothing: the
request stays pending until you answer or cancel it.

\\{pichat-chat-request-mode-map}"
  (setq-local truncate-lines nil)
  (setq-local revert-buffer-function
              (lambda (&rest _) (pichat-chat--render-request-review)))
  (setq-local header-line-format
              '(:eval (pichat-chat--request-review-header))))

(defun pichat-chat--request-review-header ()
  "Return the header line of a request review."
  (concat
   (propertize
    (format " Pi asks (%s)"
            (if (pichat-bridge-transport-request-p
                 (plist-get pichat-chat--review-capture :raw))
                "tool call"
              (plist-get (plist-get pichat-chat--review-capture :raw) :method)))
    'face 'bold)
   (if (pichat-chat--ui-request-current-p pichat-chat--review-capture)
       (substitute-command-keys
        " · \\<pichat-chat-request-mode-map>\\[pichat-chat-request-answer]: answer")
     " · no longer waiting")))

(defun pichat-chat--request-review-text (raw problem)
  "Return the full text of request RAW, after a note about PROBLEM."
  (let* ((bridge (pichat-bridge-transport-request-p raw))
         (title (pichat-chat--ui-request-text raw :title))
         (message (pichat-chat--ui-request-text raw :message))
         (options (pichat-chat--ui-request-options raw))
         (extra (or (pichat-chat--ui-request-text raw :placeholder)
                    (pichat-chat--ui-request-text raw :prefill))))
    (string-join
     (delq nil
           (list
            (pcase problem
              ('reply (propertize
                       (if bridge
                           "The reply failed. The tool may have run, so this call can only be cancelled."
                         "The last reply failed. Pi may have received it.")
                       'face 'warning))
              ('prompt (propertize "The prompt for this request failed."
                                   'face 'warning)))
            (if bridge "Emacs-defined tool call" title)
            message
            (and options
                 (concat (propertize "Options" 'face 'bold) "\n"
                         (cl-loop for option in options for number from 1
                                  concat (format "%d  %s\n" number option))))
            (and extra
                 (concat (propertize (if bridge "Arguments" "Suggested text")
                                     'face 'bold)
                         "\n" extra))))
     "\n\n")))

(defun pichat-chat--render-request-review ()
  "Draw the current review's request, keeping point."
  (let* ((inhibit-read-only t)
         (position (point))
         (capture pichat-chat--review-capture)
         (problem (and (pichat-chat--ui-request-tracked-p capture)
                       (with-current-buffer (plist-get capture :buffer)
                         (pichat-chat--ui-request-get
                          (plist-get capture :id) :problem)))))
    (erase-buffer)
    (insert (pichat-chat--request-review-text (plist-get capture :raw) problem))
    (unless (bolp) (insert "\n"))
    (goto-char (min position (point-max)))
    (set-buffer-modified-p nil)))

(defun pichat-chat--show-request-review (capture)
  "Show CAPTURE's request in its runtime's review view."
  (let ((buffer (get-buffer-create
                 (pichat-buffer-name
                  "Request" (pichat-session-runtime-id
                             (plist-get capture :session))))))
    (with-current-buffer buffer
      (unless (derived-mode-p 'pichat-chat-request-mode)
        (pichat-chat-request-mode))
      (unless (eq (plist-get capture :raw)
                  (plist-get pichat-chat--review-capture :raw))
        (goto-char (point-min)))
      (setq pichat-chat--review-capture capture)
      (pichat-chat--render-request-review))
    (pichat-view-display buffer 'pichat-details)))

(defun pichat-chat--review-session ()
  "Return the runtime whose request the current buffer can review."
  (or (and (derived-mode-p 'pichat-chat-mode) pichat-chat-session)
      (plist-get pichat-chat--review-capture :session)
      (user-error "Open a PiChat chat first")))

;;;###autoload
(defun pichat-chat-review-request (&optional session)
  "Show the oldest request that waits for you in runtime SESSION.
SESSION defaults to the current chat's runtime.  The view shows the full
text; answer or cancel the request from there.  Use this as well after a
prompt or reply failed.  A call of an Emacs-defined tool asks in its chat
instead."
  (interactive (list (pichat-chat--review-session)))
  (let ((session (or session (pichat-chat--review-session))))
    (when (zerop (pichat-chat-pending-user-input-count session))
      (user-error "No request waits for your answer"))
    (let ((chat (pichat-chat-ensure session)))
      (with-current-buffer chat
        (when pichat-chat--active-ui-request
          (user-error "Finish the open prompt for this chat first"))
        (let* ((raw (or (car (pichat-chat--ui-request-pending))
                        (user-error "No request waits for your answer")))
               (id (plist-get raw :id))
               (failed (eq 'failed (pichat-chat--ui-request-get id :state))))
          (if (and (pichat-bridge-transport-request-p raw) (not failed))
              (progn
                (pichat-view-pop-to-buffer chat 'pichat-chat)
                (pichat-chat--maybe-start-next-ui-request session))
            (pichat-chat--remove-queued-ui-request id)
            (unless failed
              (pichat-chat--ui-request-put id :state 'deferred))
            (pichat-chat--refresh-request-panel)
            (pichat-chat--show-request-review
             (pichat-chat--ui-request-capture raw))))))))

(defun pichat-chat--review-target ()
  "Return the current review's capture if its request can be answered."
  (unless (derived-mode-p 'pichat-chat-request-mode)
    (user-error "Review a request first"))
  (let ((capture pichat-chat--review-capture))
    (unless (pichat-chat--ui-request-current-p capture)
      (user-error "This request no longer waits for an answer here. Review the chat's next one"))
    (when (buffer-local-value 'pichat-chat--active-ui-request
                              (plist-get capture :buffer))
      (user-error "Finish the open prompt for this chat first"))
    capture))

(defun pichat-chat--decide-request (reader)
  "Send the decision READER returns for the reviewed request.
Close the review once it was sent.  If READER quits or signals, send
nothing and leave the request pending."
  (let* ((view (current-buffer))
         (capture (pichat-chat--review-target))
         (chat (plist-get capture :buffer))
         sent)
    (with-current-buffer chat (setq pichat-chat--active-ui-request capture))
    (unwind-protect
        (setq sent (pichat-chat--deliver-ui-answer capture (funcall reader capture)))
      (when (buffer-live-p view)
        (if sent
            (pichat-view-close view t)
          (with-current-buffer view (pichat-chat--render-request-review))))
      (pichat-chat--release-active-ui-request capture))))

(defun pichat-chat-request-answer ()
  "Read your answer to the reviewed request and send it.
Quitting the prompt sends nothing."
  (interactive nil pichat-chat-request-mode)
  (when (pichat-bridge-transport-request-p
         (plist-get (pichat-chat--review-target) :raw))
    (user-error "The tool may have run. Cancel this call instead"))
  (pichat-chat--decide-request
   (lambda (capture)
     (cons 'answer (pichat-chat--read-ui-answer (plist-get capture :raw) t)))))

(defun pichat-chat-request-cancel ()
  "Cancel the reviewed request after confirmation.
The extension is told that you gave no answer."
  (interactive nil pichat-chat-request-mode)
  (pichat-chat--decide-request
   (lambda (_capture)
     (if (y-or-n-p "Cancel this request without an answer? ")
         '(cancel)
       (user-error "The request stays pending")))))

(provide 'pichat-chat-request)
;;; pichat-chat-request.el ends here
