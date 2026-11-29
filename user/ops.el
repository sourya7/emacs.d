;;; ops.el --- external tool clients -*- lexical-binding: t; -*-
;;
;;; Commentary:
;;; Clients and integrations for external CLI tools (docker, kubernetes,
;;; detached processes).
;;; Code:

(declare-function my/emacs-local-dir "utils.el")

(use-package docker :defer t)

(use-package kubel
  :defer t
  :config
  ;; `shell-command' displays stderr before Kubel can read and log it.
  (add-to-list 'display-buffer-alist
               '("\\` \\*kubel-stderr-temp\\*\\(?:<[0-9]+>\\)?\\'"
                 (display-buffer-no-window)
                 (allow-no-window . t))))

(use-package kubel-evil :after kubel)

(defcustom my/detached-notify nil
  "Enable/disable ditached notify."
  :type 'boolean
  :group 'sharmaso)

(use-package detached
  ;; seems promising but doesn't look like its supported actively
  ;; using the forked version https://github.com/LemonBreezes/detached.el
  :ensure (:host github :repo "sourya7/detached.el")
  :functions detached-init
  :init
  (detached-init)
  :bind
  (([remap detached-open-session] . detached-consult-session))
  :custom

  (detached-notification-function #'detached-state-transitionion-echo-message)
  (detached-shell-command-initial-input nil)
  (detached-db-directory (my/emacs-local-dir "detached"))
  (detached-session-directory (my/emacs-local-dir "detached/sessions"))
  (detached-terminal-data-command system-type))

(use-package agent-shell
  :defer t
  :custom
  (agent-shell-session-strategy 'prompt)
  (agent-shell-context-sources '(region error))
  (agent-shell-session-restore-visibility 'full)
  (agent-shell-permission-responder-function #'agent-shell-permission-allow-always)
  :config
  (if my/is-work-machine
      (setq agent-shell-preferred-agent-config 'claude-code)
      (setq agent-shell-preferred-agent-config 'pi))
  (setq agent-shell-anthropic-claude-environment (agent-shell-make-environment-variables :inherit-env t)))

(provide 'user/ops)
;;; ops.el ends here
