;;; pichat-telegram.el --- Telegram prompts for one PiChat chat -*- lexical-binding: t; -*-

;;; Commentary:

;; Emacs side of the Telegram worker.  `my/pichat-telegram-bind' chooses the
;; chat.  The worker writes prompts to the inbox directory, then runs
;;
;;   emacsclient --eval '(my/pichat-telegram-poll)'
;;
;; which prints the binding ID, or nil without one.  Message text is only ever
;; read from files, never from a command line.
;;
;; NAME is a hexadecimal string chosen by the worker, once per prompt:
;; - inbox/NAME.json: {"id", "binding", "prompt", "deadline", "images"}, where
;;   images lists the paths of checked image files to send with the prompt
;; - outbox/NAME.started: the prompt is about to be sent
;; - outbox/NAME.waiting: the agent run waits for an answer in the chat
;; - outbox/NAME.json: {"id", "status", "text"}, the final result
;;
;; The worker writes elsewhere and renames into inbox/, and deletes what it has
;; read from outbox/.  After Emacs restarts the binding is gone: a prompt with
;; a started file but no result may have run, and must not be repeated.

;;; Code:

(require 'json)
(require 'seq)
(require 'subr-x)

(declare-function pichat-attachments-read-image-file "pichat-attachments")
(declare-function pichat-attachments-wire-images "pichat-attachments")
(declare-function pichat-external-bind "pichat-external")
(declare-function pichat-external-find-binding "pichat-external")
(declare-function pichat-external-submit "pichat-external")
(declare-function pichat-external-unbind "pichat-external")
(defvar pichat-chat-session)

(defvar my/pichat-telegram-directory
  (expand-file-name "pichat-telegram/"
                    (or (getenv "XDG_STATE_HOME") "~/.local/state"))
  "Directory shared with the Telegram worker.")

(defvar my/pichat-telegram--binding nil
  "ID of the chat binding used for Telegram, or nil.")

(defun my/pichat-telegram--directory (name)
  "Return the exchange directory NAME, creating it privately."
  (let ((directory (expand-file-name (file-name-as-directory name)
                                     my/pichat-telegram-directory)))
    (with-file-modes #o700 (make-directory directory t))
    directory))

(defun my/pichat-telegram--write (file bytes)
  "Write BYTES to FILE so that readers never see part of it."
  (let ((temporary (concat file ".tmp"))
        ;; `json-serialize' returns encoded text.  Any other coding system
        ;; could ask a question and block the server.
        (coding-system-for-write 'no-conversion))
    (with-file-modes #o600
      (write-region bytes nil temporary nil 'silent))
    (rename-file temporary file t)))

(defun my/pichat-telegram--images (paths)
  "Return the image files at PATHS for a prompt, checked by PiChat's limits."
  (require 'pichat-attachments)
  (let (attachments)
    (seq-doseq (path paths)
      (setq attachments
            (append attachments
                    (list (pichat-attachments-read-image-file path attachments)))))
    (and attachments (pichat-attachments-wire-images attachments))))

(defun my/pichat-telegram--accept (file)
  "Submit the prompt in inbox FILE and delete it."
  (let* ((message (with-temp-buffer
                    (let ((coding-system-for-read 'utf-8-unix))
                      (insert-file-contents file))
                    (json-parse-buffer :object-type 'plist)))
         (result (expand-file-name (file-name-base file)
                                   (my/pichat-telegram--directory "outbox")))
         (report (lambda (id status text)
                   (if (memq status '(started waiting))
                       (my/pichat-telegram--write (format "%s.%s" result status) "")
                     (my/pichat-telegram--write
                      (concat result ".json")
                      (json-serialize (list :id id :status (symbol-name status) :text text))))))
         (images (condition-case err
                     (my/pichat-telegram--images (plist-get message :images))
                   (error (funcall report (plist-get message :id) 'rejected
                                   (error-message-string err))
                          'failed))))
    (delete-file file)
    (unless (eq images 'failed)
      (pichat-external-submit
       (plist-get message :binding) (plist-get message :id)
       (plist-get message :prompt) (plist-get message :deadline) report images))))

(defun my/pichat-telegram-poll ()
  "Submit waiting Telegram prompts and return the binding ID, or nil.
This is the worker's only entry point."
  (when (and my/pichat-telegram--binding
             (not (pichat-external-find-binding my/pichat-telegram--binding)))
    (setq my/pichat-telegram--binding nil))
  (when (featurep 'pichat-external)
    (dolist (file (directory-files (my/pichat-telegram--directory "inbox") t
                                   "\\`[0-9a-f]+\\.json\\'"))
      (condition-case nil
          (my/pichat-telegram--accept file)
        (error (message "Telegram prompt %s could not be read" (file-name-base file))))))
  my/pichat-telegram--binding)

(defun my/pichat-telegram-bind (session)
  "Answer Telegram prompts in SESSION's chat, by default the current one.
This replaces the chat used before.  It lasts until you run
\\[my/pichat-telegram-unbind], the chat closes, its runtime stops or
restarts, or the runtime loads another Pi session."
  (interactive
   (list (or (bound-and-true-p pichat-chat-session)
             (user-error "Not in a PiChat chat"))))
  (require 'pichat-external)
  (let ((binding (pichat-external-bind session)))
    (my/pichat-telegram-unbind)
    (setq my/pichat-telegram--binding binding)
    (message "Telegram prompts now go to this chat")))

(defun my/pichat-telegram-unbind ()
  "Stop answering Telegram prompts.
An agent run in progress continues in the chat."
  (interactive)
  (when my/pichat-telegram--binding
    (pichat-external-unbind my/pichat-telegram--binding)
    (setq my/pichat-telegram--binding nil)
    (when (called-interactively-p 'interactive)
      (message "Telegram prompts are off"))))

(provide 'pichat-telegram)
;;; pichat-telegram.el ends here
