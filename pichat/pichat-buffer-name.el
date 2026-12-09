;;; pichat-buffer-name.el --- PiChat buffer names -*- lexical-binding: t; -*-

;;; Commentary:

;; Name visible PiChat buffers without depending on modes or runtime state.

;;; Code:

(defun pichat-buffer-name (thing &optional detail)
  "Return a PiChat buffer name for THING, with optional DETAIL."
  (if detail
      (format "*pi %s: %s*" thing detail)
    (format "*pi %s*" thing)))

(defun pichat-buffer-chat-name (number &optional project)
  "Return a chat buffer name for runtime NUMBER, with optional PROJECT name."
  (format "*pi: %s*" (if project (format "%s %s" project number) number)))

(provide 'pichat-buffer-name)
;;; pichat-buffer-name.el ends here
