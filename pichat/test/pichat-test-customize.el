;;; pichat-test-customize.el --- Option value boundaries -*- lexical-binding: t; -*-

;;; Commentary:
;; Check the values the Customize widgets accept, not their type expressions.

;;; Code:

(require 'ert)
(require 'wid-edit)
(require 'pichat)
(require 'pichat-artifact-mermaid)
(require 'pichat-consult)
(require 'pichat-job-executor)
(require 'pichat-mcp-discovery)
(require 'pichat-reference)

(defun pichat-test-customize--matches (option accepted rejected)
  "Check that OPTION's widget matches ACCEPTED but not REJECTED values."
  (ert-info ((format "Option: %S" option))
    (let ((widget (widget-convert (get option 'custom-type))))
      (should (widget-apply widget :match (default-value option)))
      (dolist (value accepted)
        (should (widget-apply widget :match value)))
      (dolist (value rejected)
        (should-not (widget-apply widget :match value))))))

(ert-deftest pichat-customize-archive-counts-respect-protocol-bounds ()
  (dolist (option '(pichat-consult-relations-limit
                    pichat-consult-session-search-limit))
    (pichat-test-customize--matches option '(1 200) '(-1 0 1.5 201 nil "1")))
  (pichat-test-customize--matches 'pichat-consult-session-search-per-session-limit
                                  '(1 20) '(-1 0 1.5 21 nil "1")))

(ert-deftest pichat-customize-jobs-distinguishes-capacity-from-tool-limits ()
  (dolist (option '(pichat-jobs-max-concurrency pichat-jobs-queue-limit))
    (pichat-test-customize--matches option '(1 2) '(-1 0 1.5 nil "1")))
  (dolist (option '(pichat-jobs-max-chain-runs pichat-jobs-max-notified-runs))
    (pichat-test-customize--matches option '(0 1) '(-1 1.5 nil "1"))))

(ert-deftest pichat-customize-deadlines-and-delays-keep-fractions-and-sentinels ()
  (dolist (option '(pichat-attachments-clipboard-timeout
                    pichat-jobs-control-timeout))
    (pichat-test-customize--matches option '(0.5 1) '(-1 0 nil "1")))
  (dolist (option '(pichat-archive-discovery-timeout
                    pichat-artifact-runner-timeout
                    pichat-artifact-runner-publication-timeout
                    pichat-chat-live-update-delay
                    pichat-chat-tool-call-update-delay
                    pichat-chat-extension-status-update-delay
                    pichat-rpc-remote-startup-delay
                    pichat-tool-discovery-timeout))
    (pichat-test-customize--matches option '(0 0.5 1) '(-1 nil "1")))
  (dolist (option '(pichat-archive-query-timeout
                    pichat-consult-session-search-debounce
                    pichat-consult-session-search-throttle
                    pichat-diagnostics-notice-timeout
                    pichat-rpc-request-timeout))
    (pichat-test-customize--matches option '(nil 0 0.5 1) '(-1 "1")))
  (dolist (option '(pichat-mcp-discovery-timeout
                    pichat-reconfigure-preflight-timeout
                    pichat-reconfigure-shutdown-timeout
                    pichat-reconfigure-phase-timeout
                    pichat-sessions-selection-timeout))
    (pichat-test-customize--matches option '(1 2) '(-1 0 1.5 nil "1"))))

(ert-deftest pichat-customize-counts-and-widths-keep-zero ()
  (dolist (option '(pichat-archive-output-limit
                    pichat-archive-stderr-limit
                    pichat-artifact-elisp-output-limit
                    pichat-artifact-mermaid-max-bytes
                    pichat-artifact-mermaid-max-dimension
                    pichat-artifact-result-share-limit
                    pichat-artifact-runner-output-limit
                    pichat-artifact-runner-output-max-bytes
                    pichat-attachments-max-count
                    pichat-attachments-max-file-bytes
                    pichat-attachments-max-total-bytes
                    pichat-attachments-summary-max-chars
                    pichat-chat-max-extension-notification-chars
                    pichat-chat-max-tool-args-chars
                    pichat-chat-max-tool-output-chars
                    pichat-diagnostics-stderr-limit
                    pichat-diagnostics-summary-width
                    pichat-diagnostics-view-event-limit
                    pichat-diagnostics-view-value-limit
                    pichat-reference-snapshot-large-threshold
                    pichat-session-manager-preview-max-entries
                    pichat-sessions-completion-title-width
                    pichat-transient-single-column-width))
    (pichat-test-customize--matches option '(0 1) '(-1 nil 1.5 "1")))
  (pichat-test-customize--matches 'pichat-chat-follow-bottom-threshold
                                  '(-1 0 1) '(nil 1.5 "1"))
  (pichat-test-customize--matches 'pichat-diagnostics-record-limit
                                  '(1 2) '(-1 0 1.5 nil "1"))
  (pichat-test-customize--matches 'pichat-rpc-event-log-limit
                                  '(nil 1) '(-1 0 1.5 "1")))

(provide 'pichat-test-customize)
;;; pichat-test-customize.el ends here
