;;; pichat-session-manager-actions.el --- Runtime manager Actions -*- lexical-binding: t; -*-

;;; Commentary:

;; Display cached choices for the exact runtime selected when Actions opens.
;; Existing manager commands own prompts, display policy and backend work.

;;; Code:

(require 'pichat)
(require 'pichat-session-manager)
(require 'pichat-transient)

(defun pichat-session-manager-actions--capture ()
  "Capture the manager buffer and any retained runtime at point."
  (unless (derived-mode-p 'pichat-session-manager-mode)
    (user-error "Open the PiChat runtime manager first"))
  (let* ((id (tabulated-list-get-id))
         (session (and id (pichat-session-by-runtime-id id))))
    (when (and id (not session))
      (user-error "Runtime row is stale. Refresh the manager and reopen Actions"))
    (list :origin (current-buffer) :runtime-id id :session session
          :source (and session (pichat-session-manager--preview-source-token session))
          :process (and session (pichat-session-process session))
          :generation (and session (pichat-session-process-generation session)))))

(defun pichat-session-manager-actions--available-p (action session)
  "Return non-nil if row ACTION is offered for SESSION."
  (and session
       (pcase action
         ('stop (pichat-session-alive-p session))
         ('forget (not (pichat-session-alive-p session)))
         ('prefer (and (pichat-session-alive-p session)
                       (not (pichat-session-default-p session))))
         ('review (> (pichat-chat-pending-user-input-count session) 0))
         ('diagnostics (pichat-backend-capable-p session 'diagnostics))
         (_ t))))

(defun pichat-session-manager-actions--origin (scope)
  "Return SCOPE's manager buffer or reject the stale menu."
  (let ((origin (plist-get scope :origin)))
    (pichat-transient-check-target
     (and (buffer-live-p origin)
          (with-current-buffer origin
            (and (derived-mode-p 'pichat-session-manager-mode) origin)))
     "Runtime manager changed. Reopen Actions")))

(defun pichat-session-manager-actions--current (scope action)
  "Return SCOPE's runtime after validating it for ACTION."
  (pichat-session-manager-actions--origin scope)
  (let* ((id (plist-get scope :runtime-id))
         (session (and id (pichat-session-by-runtime-id id))))
    (pichat-transient-check-target
     (and (eq session (plist-get scope :session))
          (pichat-session-manager-actions--available-p action session)
          (or (not (memq action '(stop forget prefer name review)))
              (and (eq (plist-get scope :process) (pichat-session-process session))
                   (equal (plist-get scope :generation)
                          (pichat-session-process-generation session))))
          (or (not (memq action '(name review)))
              (equal (plist-get scope :source)
                     (pichat-session-manager--preview-source-token session))))
     "Runtime or action changed. Reopen Actions")
    session))

(defun pichat-session-manager-actions-arguments (action)
  "Return interactive arguments for manager ACTION from an Actions menu.
Outside the menu, return nil so the command uses the current manager row."
  (when-let* ((scope (transient-scope 'pichat-session-manager-actions)))
    (pichat-session-manager-actions--arguments scope action)))

(defun pichat-session-manager-actions--arguments (scope action)
  "Read ACTION's arguments from the manager captured by SCOPE."
  (let* ((origin (pichat-session-manager-actions--origin scope))
         (row-action (not (or (memq action '(new launch))
                              (and (eq action 'browse)
                                   (not (plist-get scope :runtime-id))))))
         (validate (lambda ()
                     (if row-action
                         (pichat-session-manager-actions--current scope action)
                       (pichat-session-manager-actions--origin scope)
                       nil)))
         (session (funcall validate)))
    ;; Establish the actual view origin for commands that open another window.
    (unless (and (eq (current-buffer) origin)
                 (eq (window-buffer) origin))
      (pichat-view-pop-to-buffer origin 'pichat-manager)
      (setq session (funcall validate)))
    (pcase action
      ('new (list (pichat-session-manager--read-project-directory)))
      ('launch nil)
      ((or 'name 'stop) (list session validate))
      (_ (list session)))))

(defun pichat-session-manager-actions--offered-p (&optional action)
  "Return non-nil if the selected runtime offers ACTION."
  (pichat-session-manager-actions--available-p
   action (plist-get (transient-scope) :session)))

(defun pichat-session-manager-actions--heading ()
  "Name the Actions target."
  (let ((session (plist-get (transient-scope) :session)))
    (if session
        (truncate-string-to-width
         (format "Runtime · %s" (or (pichat-session-name session)
                                    (pichat-session-runtime-id session)))
         (max 1 (1- (frame-width))) nil nil "…")
      "Runtime manager")))

(defun pichat-session-manager-actions--stop-label ()
  "Label Stop according to its confirmation requirement."
  (if (pichat-session-manager--stop-prompt (plist-get (transient-scope) :session))
      "Stop…" "Stop"))

(defclass pichat-session-manager-action-suffix (transient-suffix)
  ((evil-key :initarg :evil-key :initform nil))
  "Manager action with an optional Normal state key.")

(cl-defmethod transient-init-scope ((obj pichat-session-manager-action-suffix))
  "Use OBJ's alternate key when the manager is in Normal state."
  (when-let* ((key (oref obj evil-key))
              (origin (plist-get (transient-scope) :origin)))
    (when (with-current-buffer origin (pichat-view-evil-normal-p))
      (oset obj key key))))

;;;###autoload (autoload 'pichat-session-manager-actions "pichat-session-manager-actions" nil t)
(transient-define-prefix pichat-session-manager-actions ()
  "Show actions for the selected runtime or for the manager itself."
  :class pichat-transient-prefix
  [:description pichat-session-manager-actions--heading
   ["Runtime" :if pichat-session-manager-actions--offered-p
    ("RET" "Open chat" pichat-session-manager-open-chat)
    ("v" "Review pending request" pichat-session-manager-review-request
     :class pichat-session-manager-action-suffix :evil-key "g v"
     :if (lambda () (pichat-session-manager-actions--offered-p 'review)))
    ("e" "Name…" pichat-session-manager-name
     :class pichat-session-manager-action-suffix :evil-key "r")
    ("m" "Make preferred" pichat-session-manager-make-default
     :class pichat-session-manager-action-suffix :evil-key "g m"
     :if (lambda () (pichat-session-manager-actions--offered-p 'prefer)))
    ("k" pichat-session-manager-stop :description pichat-session-manager-actions--stop-label
     :class pichat-session-manager-action-suffix :evil-key "g k"
     :if (lambda () (pichat-session-manager-actions--offered-p 'stop)))
    ("d" "Forget" pichat-session-manager-forget
     :class pichat-session-manager-action-suffix :evil-key "g d"
     :if (lambda () (pichat-session-manager-actions--offered-p 'forget)))]
   ["Inspect" :if pichat-session-manager-actions--offered-p
    ("C-o" "Toggle preview" pichat-session-manager-toggle-preview
     :class pichat-session-manager-action-suffix :evil-key "z v")
    ("i" "Full values" pichat-session-manager-show-details
     :class pichat-session-manager-action-suffix :evil-key "g i")
    ("D" "Diagnostics (cached)" pichat-session-manager-diagnostics
     :class pichat-session-manager-action-suffix :evil-key "g D"
     :if (lambda () (pichat-session-manager-actions--offered-p 'diagnostics)))]
   ["Start"
    ("n" "New in project…" pichat-session-manager-new
     :class pichat-session-manager-action-suffix :evil-key "g c")
    ("N" "New in this scope" pichat-session-manager-new-in-scope
     :class pichat-session-manager-action-suffix :evil-key "g C"
     :if pichat-session-manager-actions--offered-p)
    ("+" "Launch menu ›" pichat-session-manager-launch
     :class pichat-session-manager-action-suffix :evil-key "g L")
    ("b" "Open saved session…" pichat-session-manager-browse-saved
     :class pichat-session-manager-action-suffix :evil-key "g b")]]
  (interactive)
  (transient-setup 'pichat-session-manager-actions nil nil
                   :scope (pichat-session-manager-actions--capture)))

(provide 'pichat-session-manager-actions)
;;; pichat-session-manager-actions.el ends here
