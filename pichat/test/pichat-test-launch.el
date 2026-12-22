;;; pichat-test-launch.el --- PiChat launch tests -*- lexical-binding: t; -*-

;;; Commentary:

;; Observable launch-profile and startup-boundary behavior.

;;; Code:

(require 'pichat-test-support)
(require 'pichat-session-manager)

(ert-deftest pichat-launch-and-history-load-without-saved-session-adapters ()
  ;; The suite itself loads optional adapters, so every entry starts cold.
  (dolist (entry '(pichat pichat-sessions))
    (pichat-test-eval-in-fresh-emacs
     `(progn
        (require ',entry)
        (with-temp-buffer (pichat-sessions-mode))
        ,@(when (eq entry 'pichat)
            '((with-temp-buffer (pichat-chat-mode))
              (should (commandp #'pichat))
              (should (commandp #'pichat-launch))
              (dolist (command '(pichat-archive-reset
                                 pichat-consult-load-session
                                 pichat-consult-switch-session
                                 pichat-consult-open-session-independently
                                 pichat-consult-jump-to-match
                                 pichat-consult-show-relations
                                 pichat-consult-show-selected-relations
                                 pichat-consult-select-session))
                (should (commandp command)))))
        (dolist (command '(pichat-sessions-list pichat-sessions-browse-files
                           pichat-sessions-switch-files
                           pichat-sessions-browse-related))
          (should (commandp command)))
        (dolist (feature '(pichat-archive pichat-consult consult
                          pichat-jobs pichat-job-executor))
          (should-not (featurep feature)))))))

(ert-deftest pichat-launch-optional-commands-load-their-owning-adapters ()
  (pichat-test-eval-in-fresh-emacs
   '(progn
      (require 'pichat)
      (should-not (featurep 'pichat-archive))
      (call-interactively #'pichat-archive-reset)
      (should (featurep 'pichat-archive))
      (should-not (featurep 'pichat-consult))
      ;; An invalid direct action loads its owner, then fails before any work.
      (should-error (pichat-consult-select-session "") :type 'user-error)
      (should (featurep 'pichat-consult))
      (should-not pichat-archive--processes)
      (should-not (featurep 'pichat-jobs)))))

(ert-deftest pichat-launch-preset-reader-does-not-filter-to-current-preset ()
  (let ((pichat-presets '((standard :description "Default tools")
                          (review :description "Read-only tools"))))
    (cl-letf (((symbol-function 'completing-read)
               (lambda (_prompt choices _predicate require-match initial _history default &rest _)
                 (should require-match)
                 (should-not initial)
                 (should (equal default "standard"))
                 (should (equal choices '("standard" "review")))
                 "review")))
      (should (equal (pichat-read-configuration-preset "Preset: " "standard" nil)
                     "review")))))

(ert-deftest pichat-thinking-reader-and-launcher-option ()
  (let (read-args read-category)
    (cl-letf (((symbol-function 'completing-read)
               (lambda (&rest args)
                 (setq read-args args
                       read-category
                       (plist-get completion-extra-properties :category))
                 "high")))
      (should (equal "high"
                     (pichat-read-thinking-level "Thinking: " "low" nil)))
      (pcase-let ((`(,prompt ,collection ,predicate ,require-match
                     ,initial ,history ,default)
                   read-args))
        (should (equal "Thinking: " prompt))
        (should (equal pichat-session-thinking-levels collection))
        (should-not predicate)
        (should require-match)
        (should (equal "low" initial))
        (should (eq 'pichat-thinking-history history))
        (should-not default)
        (should (eq 'pichat-thinking-level read-category))))
    (let (history)
      (cl-letf (((symbol-function 'completing-read)
                 (lambda (&rest args)
                   (setq history (nth 5 args))
                   "off")))
        (should (equal "off" (pichat-read-thinking-level "T: " nil 'my-history)))
        (should (eq 'my-history history)))))
  (let* ((transient--prefix (transient--init-prefix 'pichat-launch))
         (transient--layout (transient--init-suffixes 'pichat-launch))
         (transient--suffixes (transient--flatten-suffixes transient--layout))
         (map (transient--make-transient-map))
         (suffix (cl-find 'pichat-launch-thinking transient--suffixes
                          :key (lambda (obj) (oref obj command)))))
    (should (eq 'pichat-launch-thinking (lookup-key map (kbd "k"))))
    (should suffix)
    (should (cl-typep suffix 'transient-option))
    (should (equal "--thinking=" (oref suffix argument)))
    (should (equal pichat-session-thinking-levels (oref suffix choices)))
    (should (eq #'pichat-read-thinking-level (oref suffix reader)))
    (should-not (oref suffix value))
    (with-temp-buffer
      (cl-letf (((symbol-function 'pichat--launch-menu-context)
                 (lambda (&rest _) nil))
                ((symbol-function 'transient-get-value) (lambda (&rest _) nil)))
        (transient--insert-groups))
      (should (string-match-p "k Thinking (--thinking)" (buffer-string)))))
  (let* ((context (list :directory "/tmp/"))
         (transient--prefix (transient--init-prefix
                             'pichat-launch
                             (list :draft (pichat--launcher-draft-create
                                           :context context
                                           :arguments '("--thinking=high")))))
         (transient--layout (transient--init-suffixes 'pichat-launch))
         (transient--suffixes (transient--flatten-suffixes transient--layout)))
    (should (equal '("--thinking=high") (transient-get-value)))
    (with-temp-buffer
      (transient--insert-groups)
      (let* ((rendered (buffer-string))
             (value-pos (string-match "high" rendered)))
        (should (string-match-p "k Thinking (--thinking=high)" rendered))
        (should (eq 'transient-value
                    (get-text-property value-pos 'face rendered)))))))

(ert-deftest pichat-start-session-copies-normalized-persistence ()
  (pichat-test-with-clean-state
    (let ((pichat-rpc-command nil)
          started)
      (cl-letf (((symbol-function 'pichat-rpc-start)
                 (lambda (session) (setq started session))))
        (let ((session
               (pichat-start-session
                "/tmp/pichat-launch/" nil
                '(:persistence ephemeral :model "run/model"))))
          (should (eq session started))
          (should (eq 'ephemeral (pichat-session-persistence session)))
          (should (equal "run/model" (pichat-session-startup-model session)))
          (should (memq session (pichat-session-list))))))))

(ert-deftest pichat-start-session-rejects-ephemeral-complete-command-before-side-effects ()
  (pichat-test-with-clean-state
    (let ((pichat-rpc-command '("docker" "run" "image" "pi" "--mode" "rpc"))
          rpc-started)
      (cl-letf (((symbol-function 'pichat-rpc-start)
                 (lambda (_session) (setq rpc-started t))))
        (let ((error
               (should-error
                (pichat-start-session
                 "/tmp/pichat-launch/" nil '(:persistence ephemeral))
                :type 'user-error)))
          (should (string-match-p
                   "Ephemeral PiChat runtimes are not yet supported with"
                   (cadr error))))
        (should-not rpc-started)
        (should-not (pichat-session-list))))))

(ert-deftest pichat-start-session-rejects-run-model-wrapper-before-side-effects ()
  (pichat-test-with-clean-state
    (let ((pichat-rpc-command '("docker" "run" "image" "pi" "--mode" "rpc"))
          rpc-started)
      (cl-letf (((symbol-function 'pichat-rpc-start)
                 (lambda (_session) (setq rpc-started t))))
        (let ((error
               (should-error
                (pichat-start-session
                 "/tmp/pichat-launch/" nil
                 '(:persistence persistent :model "run/model"))
                :type 'user-error)))
          (should (string-match-p
                   "Run-local PiChat models are not yet supported with"
                   (cadr error))))
        (should-not rpc-started)
        (should-not (pichat-session-list))))))

(ert-deftest pichat-start-session-rejects-manual-runner-wrapper-before-side-effects ()
  (pichat-test-with-clean-state
    (let ((pichat-rpc-command '("docker" "run" "image" "pi" "--mode" "rpc"))
          rpc-started)
      (cl-letf (((symbol-function 'pichat-rpc-start)
                 (lambda (_session) (setq rpc-started t))))
        (should-error
         (pichat-start-session
          "/tmp/pichat-launch/" nil '(:preset manual))
         :type 'user-error)
        (should-not rpc-started)
        (should-not (pichat-session-list))))))

(ert-deftest pichat-startup-thinking-validator-and-normalization ()
  (should (equal '("off" "minimal" "low" "medium" "high" "xhigh" "max")
                 pichat-session-thinking-levels))
  (should-not (pichat-session-normalize-thinking-level nil))
  (dolist (level pichat-session-thinking-levels)
    (let ((normalized (pichat-session-normalize-thinking-level level)))
      (should (equal level normalized))
      (should-not (eq normalized
                      (car (member level pichat-session-thinking-levels)))))
    (let ((session (pichat-prepare-session
                    "/tmp/pichat-launch/" nil (list :thinking level))))
      (should (equal level (pichat-session-startup-thinking session)))
      (should-not (pichat-session-thinking-level session))
      (should (equal (list "--thinking" level)
                     (last (pichat-rpc-build-command session) 2)))))
  (dolist (bad '(high default "default" "" "HIGH" " high" "high " "unknown"))
    (should-error (pichat-session-normalize-thinking-level bad)
                  :type 'user-error)
    (should-error (pichat-prepare-session
                   "/tmp/pichat-launch/" nil (list :thinking bad))
                  :type 'user-error))
  (let ((session (pichat-prepare-session
                  "/tmp/pichat-launch/" nil '(:thinking nil))))
    (should-not (pichat-session-startup-thinking session))
    (should-not (member "--thinking" (pichat-rpc-build-command session))))
  (let ((error
         (should-error
          (pichat-prepare-session
           "/tmp/pichat-launch/" nil
           '(:restore-saved-model t :thinking "high"))
          :type 'user-error)))
    (should (string-match-p ":thinking" (error-message-string error))))
  (should-not
   (pichat-session-startup-thinking
    (pichat-prepare-session
     "/tmp/pichat-launch/" nil '(:restore-saved-model t :thinking nil)))))

(ert-deftest pichat-start-session-copies-normalized-startup-thinking ()
  (pichat-test-with-clean-state
    (let ((pichat-rpc-command nil)
          started)
      (cl-letf (((symbol-function 'pichat-rpc-start)
                 (lambda (session &rest _args) (setq started session))))
        (let ((session
               (pichat-start-session
                "/tmp/pichat-launch/" nil '(:thinking "off"))))
          (should (eq session started))
          (should (equal "off" (pichat-session-startup-thinking session)))
          (should-not (pichat-session-thinking-level session))
          (should (memq session (pichat-session-list))))))))

(ert-deftest pichat-start-session-rejects-thinking-wrapper-before-side-effects ()
  (pichat-test-with-clean-state
    (let ((pichat-rpc-command '("docker" "run" "image" "pi" "--mode" "rpc"))
          rpc-started)
      (cl-letf (((symbol-function 'pichat-rpc-start)
                 (lambda (&rest _args) (setq rpc-started t))))
        (let ((error
               (should-error
                (pichat-start-session
                 "/tmp/pichat-launch/" nil '(:thinking "off"))
                :type 'user-error)))
          (should (string-match-p
                   "thinking levels are not yet supported with"
                   (error-message-string error))))
        (should-not rpc-started)
        (should-not (pichat-session-list))))))

(ert-deftest pichat-rpc-normalize-launch-options-keeps-thinking-only-when-set ()
  (let ((pichat-rpc-command nil))
    (should-not (plist-member
                 (pichat-rpc-normalize-launch-options nil) :thinking))
    (should-not (plist-member
                 (pichat-rpc-normalize-launch-options '(:thinking nil))
                 :thinking))
    (let* ((normalized
            (pichat-rpc-normalize-launch-options '(:thinking "medium")))
           (value (plist-get normalized :thinking)))
      (should (equal "medium" value))
      (should-not (eq value
                      (car (member "medium" pichat-session-thinking-levels)))))))

(ert-deftest pichat-rpc-build-command-revalidates-session-thinking ()
  (let ((pichat-rpc-command nil)
        (pichat-pi-executable "pi")
        (pichat-pi-default-args '("--mode" "rpc"))
        (pichat-pi-extra-args nil)
        (pichat-default-model nil)
        (pichat-pi-session-dir nil)
        (pichat-bridge-extension-file nil))
    (dolist (bad '(high "High" " high" "unknown"))
      (should-error
       (pichat-rpc-build-command
        (pichat-session-make :startup-thinking bad))
       :type 'user-error))
    (let ((pichat-rpc-command '("docker" "run" "image" "pi" "--mode" "rpc")))
      (should-error
       (pichat-rpc-build-command
        (pichat-session-make :startup-thinking "high"))
       :type 'user-error))
    (should (equal '("pi" "--mode" "rpc")
                   (pichat-rpc-build-command (pichat-session-make))))))

(ert-deftest pichat-rpc-build-command-appends-thinking-last-locally ()
  (let ((pichat-rpc-command nil)
        (pichat-pi-executable "/opt/pi")
        (pichat-pi-default-args (list "--mode" "rpc"))
        (pichat-default-model "default/model")
        (pichat-pi-session-dir nil)
        (pichat-bridge-extension-file nil)
        (pichat-pi-extra-args
         (list "--model" "extra/model" "--thinking" "low" "--offline")))
    (should (equal '("/opt/pi" "--mode" "rpc"
                     "--model" "default/model"
                     "--model" "extra/model" "--thinking" "low" "--offline")
                   (pichat-rpc-build-command (pichat-session-make))))
    (should (equal '("--mode" "rpc") pichat-pi-default-args))
    (should (equal '("--model" "extra/model" "--thinking" "low" "--offline")
                   pichat-pi-extra-args))
    (should (equal '("/opt/pi" "--mode" "rpc"
                     "--model" "extra/model" "--thinking" "low" "--offline"
                     "--model" "run/model"
                     "--thinking" "high")
                   (pichat-rpc-build-command
                    (pichat-session-make :startup-model "run/model"
                                         :startup-thinking "high"))))
    (should (equal '("/opt/pi" "--mode" "rpc"
                     "--model" "default/model"
                     "--model" "extra/model" "--thinking" "low" "--offline"
                     "--thinking" "off")
                   (pichat-rpc-build-command
                    (pichat-session-make :startup-thinking "off"))))))

(ert-deftest pichat-rpc-build-command-appends-thinking-last-over-ssh ()
  (let* ((pichat-targets
          '((devbox :kind ssh :tramp-prefix "/ssh:devbox:"
                    :pi-executable "/remote/bin/pi"
                    :pi-args ("--remote-flag" "r"))))
         (transport (pichat-transport-resolve "/ssh:devbox:/tmp/" 'devbox))
         (pichat-rpc-command '("docker" "run" "image" "pi" "--mode" "rpc"))
         (pichat-pi-default-args (list "--mode" "rpc"))
         (pichat-pi-extra-args (list "--host-only" "--thinking" "minimal"))
         (pichat-default-model "default/model")
         (pichat-pi-session-dir "/tmp/sessions")
         (pichat-bridge-extension-file "/tmp/bridge.ts"))
    (should (equal '("/remote/bin/pi" "--mode" "rpc" "--remote-flag" "r"
                     "--model" "remote/model")
                   (pichat-rpc-build-command
                    (pichat-session-make :transport transport
                                         :startup-model "remote/model"))))
    (should (equal '("/remote/bin/pi" "--mode" "rpc" "--remote-flag" "r"
                     "--model" "remote/model"
                     "--thinking" "xhigh")
                   (pichat-rpc-build-command
                    (pichat-session-make :transport transport
                                         :startup-model "remote/model"
                                         :startup-thinking "xhigh"))))
    (should (equal '("/remote/bin/pi" "--mode" "rpc" "--remote-flag" "r"
                     "--thinking" "max")
                   (pichat-rpc-build-command
                    (pichat-session-make :transport transport
                                         :startup-thinking "max"))))
    (should (equal '("--host-only" "--thinking" "minimal")
                   pichat-pi-extra-args))
    (should (equal "/tmp/bridge.ts" pichat-bridge-extension-file))))

(ert-deftest pichat-start-session-retains-valid-startup-failure-in-registry ()
  (pichat-test-with-clean-state
    (let ((pichat-default-preset 'standard)
          (pichat-rpc-command '("/definitely/missing/pichat-pi")))
      (let ((session (pichat-start-session "/tmp/pichat-launch/")))
        (should (eq 'error (pichat-session-state session)))
        (should (memq session (pichat-session-list)))))))

(ert-deftest pichat-launch-profile-defaults-are-orthogonal-and-explicit ()
  (should (equal '(:backend pi :scope current :target inferred :reuse preferred
                   :persistence persistent :preset default :tools nil :model default
                   :display-function pichat-chat-open)
                 (pichat-normalize-launch-profile nil)))
  (should (eq 'new
              (plist-get
               (pichat-normalize-launch-profile '(:persistence ephemeral))
               :reuse)))
  (should (eq 'new
              (plist-get
               (pichat-normalize-launch-profile '(:model prompt))
               :reuse)))
  (should (eq 'new
              (plist-get
               (pichat-normalize-launch-profile '(:model "run/model"))
               :reuse)))
  (should (eq 'new
              (plist-get
               (pichat-normalize-launch-profile '(:preset manual))
               :reuse))))

(ert-deftest pichat-launch-profile-normalizes-thinking-and-routing ()
  (let ((default (pichat-normalize-launch-profile nil)))
    (dolist (profile '((:thinking nil) (:thinking default)))
      (let ((normalized (pichat-normalize-launch-profile profile)))
        (should-not (plist-member normalized :thinking))
        (should (equal default normalized))))
    (dolist (level pichat-session-thinking-levels)
      (let* ((profile (pichat-normalize-launch-profile
                       (list :thinking level)))
             (thinking (plist-get profile :thinking)))
        (should (equal level thinking))
        (should-not (eq thinking
                        (car (member level pichat-session-thinking-levels))))
        (should (eq 'new (plist-get profile :reuse)))
        (should (equal profile (pichat-normalize-launch-profile profile)))))
    (dolist (bad '(high "default" "" "HIGH" " high" "high " "unknown"))
      (should-error (pichat-normalize-launch-profile (list :thinking bad))
                    :type 'user-error))
    (should (eq 'preferred
                (plist-get (pichat-normalize-launch-profile '(:thinking nil))
                           :reuse)))
    (should (eq 'new
                (plist-get (pichat-normalize-launch-profile
                            '(:thinking nil :preset manual))
                           :reuse)))
    (should (eq 'new
                (plist-get (pichat-normalize-launch-profile
                            '(:thinking "high" :preset manual))
                           :reuse)))
    (let ((error (should-error
                  (pichat-normalize-launch-profile
                   '(:reuse preferred :thinking "high"))
                  :type 'user-error)))
      (should (string-match-p "independent runtime"
                              (error-message-string error))))
    (should (eq 'preferred
                (plist-get (pichat-normalize-launch-profile
                            '(:reuse preferred :thinking nil))
                           :reuse)))))

(ert-deftest pichat-launch-arguments-parse-thinking ()
  (dolist (level pichat-session-thinking-levels)
    (let ((profile (pichat--launch-profile-from-arguments
                    (list (concat "--thinking=" level)))))
      (should (equal level (plist-get profile :thinking)))
      (should (eq 'new (plist-get profile :reuse)))))
  (dolist (bad '(("--thinking=") ("--thinking=HIGH") ("--thinking= high")
                 ("--thinking=high ") ("--thinking=default")
                 ("--thinking=unknown")
                 ("--thinking=high" "--thinking=low")))
    (should-error (pichat--launch-profile-from-arguments bad)
                  :type 'user-error))
  (let ((profile (pichat--launch-profile-from-arguments nil)))
    (should-not (plist-member profile :thinking))
    (should (eq 'preferred (plist-get profile :reuse))))
  (let ((cleared (pichat--launch-profile-from-arguments '("--preset=manual"))))
    (should (eq 'new (plist-get cleared :reuse)))
    (should-not (plist-member cleared :thinking))))

(ert-deftest pichat-launch-thinking-forces-independent-from-origin-chat ()
  (pichat-test-with-clean-state
    (with-temp-buffer
      (let* ((default-directory "/tmp/launcher-project/")
             (key "project|local|/tmp/launcher-project/")
             (preferred (pichat-session-create :owner-scope-key key))
             (origin (pichat-session-create :buffer (current-buffer)
                                            :owner-scope-key key))
             (pichat-current-session preferred)
             opened)
        (puthash key preferred pichat--sessions-by-scope)
        (setq-local major-mode 'pichat-chat-mode
                    pichat-chat-session origin)
        (let ((context (pichat--make-launch-context #'ignore)))
          (cl-letf (((symbol-function 'pichat-project-root)
                     (lambda (_) default-directory))
                    ((symbol-function 'pichat-session-alive-p) (lambda (_) t))
                    ((symbol-function 'pichat--open-launch-profile)
                     (lambda (profile directory)
                       (setq opened (list profile directory))
                       nil))
                    ((symbol-function 'pichat--launch-menu-context)
                     (lambda (&rest _) context))
                    ((symbol-function 'transient-get-value) (lambda () nil)))
            (should (eq origin (pichat-test-launch-ret nil context)))
            (should (equal "Open current chat"
                           (pichat--launch-action-description)))
            (dolist (args '(("--thinking=high") ("--thinking=off")))
              (setq opened nil)
              (should-not (pichat-test-launch-ret args context))
              (should opened)
              (should (eq 'new (plist-get (car opened) :reuse)))
              (should (equal (substring (car args) (length "--thinking="))
                             (plist-get (car opened) :thinking))))
            (let ((profile (pichat--launch-profile-from-arguments nil context)))
              (should-not (plist-member profile :thinking))
              (should (eq 'preferred (plist-get profile :reuse))))))))))

(ert-deftest pichat-launch-open-paths-forward-explicit-thinking ()
  (pichat-test-with-clean-state
    (let* ((default-directory "/tmp/project/")
           (captured nil)
           (verifies 0)
           (session (pichat-session-make :cwd "/tmp/project/")))
      (cl-letf (((symbol-function 'pichat-project-root)
                 (lambda (&optional _directory) "/tmp/project/"))
                ((symbol-function 'pichat--launch-baseline-mcp)
                 (lambda (&rest _) t))
                ((symbol-function 'pichat--verify-launch-mcp)
                 (lambda (_profile _directory continue)
                   (cl-incf verifies)
                   (let ((pichat--launch-mcp-verified t))
                     (funcall continue))))
                ((symbol-function 'pichat-start-session)
                 (lambda (_cwd _scope &optional options)
                   (setq captured options)
                   session))
                ((symbol-function 'pichat-session-alive-p) (lambda (_) t))
                ((symbol-function 'pichat-backend-get-state)
                 (lambda (&rest _) nil))
                ((symbol-function 'pichat-chat-open) #'ignore))
        (pichat--open-launch-profile
         '(:scope current :reuse new :model default :thinking "high")
         "/tmp/project/")
        (should (= 1 verifies))
        (should (equal "high" (plist-get captured :thinking)))
        (dolist (value '(nil default))
          (setq captured :unset)
          (pichat--open-launch-profile
           (list :scope 'current :reuse 'new :model 'default :thinking value)
           "/tmp/project/")
          (should-not (eq captured :unset))
          (should-not (plist-member captured :thinking)))))
    (pichat-test-with-temp-dir dir
      (let* ((file (expand-file-name "saved.jsonl" dir))
             (selection (pichat-sessions-selection
                         file dir pichat-transport-local))
             (scope (list "global|local|saved-thinking-test" dir "test"))
             captured
             (pichat--source-reservations (make-hash-table :test #'equal)))
        (write-region "{}\n" nil file nil 'silent)
        (cl-letf (((symbol-function 'pichat-saved-session-file-writer)
                   (lambda (_key) nil))
                  ((symbol-function 'pichat-sessions-open-file-independently)
                   (lambda (_file &rest keys)
                     (setq captured (plist-get keys :launch-options))
                     (funcall (plist-get keys :error-callback)
                              '(:error "injected stop") nil)
                     'pending))
                  ((symbol-function 'message) (lambda (&rest _) nil)))
          (dolist (case '(("high" . "high")
                          (nil . nil)
                          (default . nil)))
            (setq captured :unset)
            (pichat--open-launch-profile
             (list :scope scope :target 'local :reuse 'new
                   :persistence 'persistent
                   :conversation (list :kind 'saved :selection selection)
                   :thinking (car case))
             dir)
            (should-not (eq captured :unset))
            (if (cdr case)
                (should (equal (cdr case) (plist-get captured :thinking)))
              (should-not (plist-member captured :thinking)))))))))

(ert-deftest pichat-launch-thinking-survives-draft-returns ()
  (with-temp-buffer
    (let* ((context (list :directory "/tmp/"))
           (args '("--preset=manual" "--thinking=high"))
           (selection (pichat-sessions-selection
                       "/tmp/example.jsonl" "/tmp" pichat-transport-local))
           staged)
      (cl-letf (((symbol-function 'pichat--launch-menu-context)
                 (lambda (&rest _) context))
                ((symbol-function 'pichat--launch-suffix-context)
                 (lambda (&rest _) context))
                ((symbol-function 'transient-args) (lambda (&rest _) args))
                ((symbol-function 'transient-setup)
                 (lambda (_prefix _layout _edit &rest keys)
                   (push (plist-get keys :draft) staged)))
                ((symbol-function 'pichat-sessions-select-file)
                 (cl-function (lambda (callback &key _session)
                                (funcall callback selection))))
                ((symbol-function 'pichat-tool-picker-open)
                 (lambda (_preset _selection _directory _transport _executable
                                  callback &rest _)
                   (funcall callback '(:builtins ("read") :mcp nil))))
                ((symbol-function 'pichat-launch-extensions-open)
                 (lambda (_checked _draft _discovery callback)
                   (funcall callback '(("ext.ts" . t)))))
                ((symbol-function 'pichat--launch-read-model-async)
                 (lambda (_directory _transport _prompt callback)
                   (funcall callback "test/chosen"))))
        (call-interactively #'pichat-launch-conversation)
        (should (equal args (pichat--launcher-draft-arguments (car staged))))
        (setq staged nil)
        (call-interactively #'pichat-launch-tools)
        (should (equal args (pichat--launcher-draft-arguments (car staged))))
        (setq staged nil)
        (call-interactively #'pichat-launch-extensions)
        (should (equal args (pichat--launcher-draft-arguments (car staged))))
        (setq staged nil)
        (call-interactively #'pichat-launch-model)
        (let ((draft (car staged)))
          (should (equal args (pichat--launcher-draft-arguments draft)))
          (should (equal "test/chosen"
                         (plist-get (pichat--launcher-draft-context draft)
                                    :model))))))))

(ert-deftest pichat-launch-profile-rejects-incompatible-preferred-policy ()
  (dolist (profile '((:reuse preferred :persistence ephemeral)
                     (:reuse preferred :model prompt)
                     (:reuse preferred :model "run/model")
                     (:reuse preferred :preset manual)))
    (should-error (pichat-normalize-launch-profile profile)
                  :type 'user-error)))

(ert-deftest pichat-launch-profile-current-preferred-reuses-exact-runtime ()
  (pichat-test-with-clean-state
    (let ((preferred (pichat-session-make :cwd "/tmp/project/"))
          opened synchronized starts)
      (setf (pichat-session-owner-scope-key preferred) "project:/tmp/project/")
      (puthash "project:/tmp/project/" preferred pichat--sessions-by-scope)
      (cl-letf (((symbol-function 'pichat-scope-for-directory)
                 (lambda (&rest _args)
                   '("project:/tmp/project/" "/tmp/project/" "project@test")))
                ((symbol-function 'pichat-session-alive-p) (lambda (_session) t))
                ((symbol-function 'pichat-start-session)
                 (lambda (&rest _args) (setq starts t)))
                ((symbol-function 'pichat-chat-open)
                 (lambda (session) (setq opened session)))
                ((symbol-function 'pichat-rpc-get-state)
                 (lambda (session _callback &optional _error)
                   (setq synchronized session))))
        (should (eq preferred
                    (pichat--open-launch-profile nil "/tmp/project/file.el")))
        (should-not starts)
        (should (eq preferred opened))
        (should (eq preferred synchronized))))))

(ert-deftest pichat-launch-profile-global-preferred-forces-global-owner ()
  (pichat-test-with-clean-state
    (let ((pichat-global-directory "/tmp/global/")
          captured-scope)
      (cl-letf (((symbol-function 'pichat-session-alive-p) (lambda (_session) t))
                ((symbol-function 'pichat-start-session)
                 (lambda (cwd scope &optional _options)
                   (setq captured-scope (list cwd scope))
                   (pichat-session-make :cwd cwd)))
                ((symbol-function 'pichat-chat-open) #'ignore)
                ((symbol-function 'pichat-rpc-get-state) #'ignore))
        (pichat--open-launch-profile '(:scope global) "/tmp/a-project/")
        (should (equal '("/tmp/global/" ("global|local" "/tmp/global/" "global"))
                       captured-scope))))))

(ert-deftest pichat-launch-profile-independent-matrix-preserves-scope-and-persistence ()
  (pichat-test-with-clean-state
    (let ((pichat-rpc-command nil)
          (pichat-global-directory "/tmp/global/")
          calls opened synchronized)
      (cl-letf (((symbol-function 'pichat-rpc-start)
                 (lambda (session)
                   (setf (pichat-session-state session) 'starting)
                   session))
                ((symbol-function 'pichat-chat-open)
                 (lambda (session) (push session opened)))
                ((symbol-function 'pichat-rpc-get-state)
                 (lambda (session _callback &optional _error)
                   (push session synchronized))))
        (dolist (case '((current persistent)
                        (current ephemeral)
                        (global persistent)
                        (global ephemeral)))
          (pcase-let ((`(,scope ,persistence) case))
            (cl-letf (((symbol-function 'pichat-project-root)
                       (lambda (&optional _directory) "/tmp/project/")))
              (let ((session
                     (pichat--open-launch-profile
                      (list :scope scope :reuse 'new
                            :persistence persistence :model 'default)
                      "/tmp/project/")))
                (push (list (pichat-session-owner-scope-key session)
                            (pichat-session-persistence session))
                      calls)
                (should-not (pichat-session-default-p session))))))
        (should (equal '(("project|local|/tmp/project/" persistent)
                         ("project|local|/tmp/project/" ephemeral)
                         ("global|local" persistent)
                         ("global|local" ephemeral))
                       (nreverse calls)))
        (should (= 4 (length (pichat-session-list))))
        (should (= 4 (length opened)))
        (should (equal (sort (mapcar #'pichat-session-runtime-id opened) #'string<)
                       (sort (mapcar #'pichat-session-runtime-id synchronized)
                             #'string<)))))))

(ert-deftest pichat-launch-profile-independent-does-not-replace-preferred ()
  (pichat-test-with-clean-state
    (let ((preferred (pichat-session-make :cwd "/tmp/project/"))
          (pichat-rpc-command nil))
      (setf (pichat-session-owner-scope-key preferred) "project:/tmp/project/")
      (puthash "project:/tmp/project/" preferred pichat--sessions-by-scope)
      (cl-letf (((symbol-function 'pichat-project-root)
                 (lambda (&optional _directory) "/tmp/project/"))
                ((symbol-function 'pichat-rpc-start) #'identity)
                ((symbol-function 'pichat-chat-open) #'ignore)
                ((symbol-function 'pichat-rpc-get-state) #'ignore))
        (let ((independent
               (pichat--open-launch-profile
                '(:scope current :reuse new
                  :persistence persistent :model default)
                "/tmp/project/")))
          (should-not (eq independent preferred))
          (should (eq preferred
                      (gethash "project:/tmp/project/"
                               pichat--sessions-by-scope))))))))

(ert-deftest pichat-launch-explicit-preset-retains-preferred-and-captures-name ()
  (pichat-test-with-clean-state
    (let ((preferred (pichat-session-make :cwd "/tmp/project/"))
          (pichat-rpc-command nil))
      (setf (pichat-session-owner-scope-key preferred) "project:/tmp/project/")
      (puthash "project:/tmp/project/" preferred pichat--sessions-by-scope)
      (cl-letf (((symbol-function 'pichat-project-root)
                 (lambda (&optional _directory) "/tmp/project/"))
                ((symbol-function 'pichat-rpc-start) #'identity)
                ((symbol-function 'pichat-chat-open) #'ignore)
                ((symbol-function 'pichat-rpc-get-state) #'ignore))
        (let ((manual
               (pichat--open-launch-profile
                '(:scope current :preset manual) "/tmp/project/")))
          (should (eq 'manual (pichat-session-preset-name manual)))
          (should-not (pichat-session-preset-name preferred))
          (should (eq preferred (gethash "project:/tmp/project/"
                                         pichat--sessions-by-scope)))
          (should (not (eq preferred manual))))))))

(ert-deftest pichat-launch-profile-current-outside-project-resolves-global ()
  (let ((pichat-global-directory "/tmp/global/"))
    (cl-letf (((symbol-function 'pichat-project-root)
               (lambda (&optional _directory) nil)))
      (should (equal '("global|local" "/tmp/global/" "global")
                     (pichat--resolve-launch-scope 'current "/tmp/outside/"))))))

(ert-deftest pichat-selected-model-launch-matrix-starts-independent-exact-runtimes ()
  (pichat-test-with-clean-state
    (let ((pichat-rpc-command nil)
          (pichat-global-directory "/tmp/global/")
          (pichat-default-model "unchanged/default")
          displayed)
      (cl-letf (((symbol-function 'pichat-project-root)
                 (lambda (&optional _directory) "/tmp/project/"))
                ((symbol-function 'pichat-rpc-start) #'identity)
                ((symbol-function 'pichat-session-alive-p) (lambda (_session) t))
                ((symbol-function 'pichat-rpc-set-model)
                 (lambda (&rest _args) (ert-fail "launch used set_model")))
                ((symbol-function 'pichat-rpc-get-state)
                 (lambda (session success &optional _failure)
                   (funcall success
                            '(:success t :data
                              (:model (:provider "test" :id "chosen")))
                            session))))
        (dolist (case '((current persistent "project|local|/tmp/project/")
                        (current ephemeral "project|local|/tmp/project/")
                        (global persistent "global|local")
                        (global ephemeral "global|local")))
          (pcase-let ((`(,scope ,persistence ,owner) case))
            (let ((session
                   (pichat--open-launch-profile
                    (list :scope scope :persistence persistence
                          :model "test/chosen"
                          :display-function
                          (lambda (target) (push target displayed)))
                    "/tmp/project/")))
              (should (eq persistence (pichat-session-persistence session)))
              (should (equal "test/chosen"
                             (pichat-session-startup-model session)))
              (should (equal owner (pichat-session-owner-scope-key session)))
              (should-not (pichat-session-default-p session)))))
        (should (= 4 (length displayed)))
        (should (= 4 (length (pichat-session-list))))
        (should (equal "unchanged/default" pichat-default-model))))))

(ert-deftest pichat-launch-model-prompt-accepts-listed-or-manual-known-provider-id ()
  (let ((models '(("TestProvider" . "listed")
                  ("other" . "model")))
        (answers '("TestProvider/listed"
                   " testprovider/vendor/new/model "))
        require-match-values)
    (cl-letf (((symbol-function 'completing-read)
               (lambda (_prompt choices _predicate require-match &rest _args)
                 (should (equal '("TestProvider/listed" "other/model")
                                (mapcar #'car choices)))
                 (push require-match require-match-values)
                 (pop answers))))
      (should (equal "TestProvider/listed"
                     (pichat-read-model-table-choice "Model: " models t)))
      (should (equal "TestProvider/vendor/new/model"
                     (pichat-read-model-table-choice "Model: " models t))))
    (should (equal '(nil nil) (nreverse require-match-values)))))

(ert-deftest pichat-launch-model-prompt-rejects-invalid-manual-references ()
  (let ((models '(("test" . "listed"))))
    (dolist (choice '("" "   " "listed" "/model" "test/"
                      "unknown/model" "test/model id" "te st/model"
                      "test/unlisted:high" "test/unlisted:max"))
      (should-error (pichat--normalize-launch-model-choice choice models)
                    :type 'user-error))))

(ert-deftest pichat-selected-model-prompt-precedes-runtime-creation ()
  (pichat-test-with-clean-state
    (let ((previous (pichat-session-make :cwd "/tmp/previous/"))
          (profile '(:scope current :reuse new
                     :persistence persistent :preset manual
                     :model prompt))
          opened-profile opened-directory)
      (setq pichat-current-session previous)
      (cl-letf (((symbol-function 'pichat-list-models-async)
                 (lambda (_search callback)
                   (funcall callback '(("test" . "chosen")))))
                ((symbol-function 'run-at-time)
                 (lambda (_time _repeat function &rest args)
                   (apply function args)))
                ((symbol-function 'completing-read)
                 (lambda (_prompt _choices _predicate require-match &rest _args)
                   (should-not require-match)
                   "TEST/vendor/chosen"))
                ((symbol-function 'pichat--open-launch-profile)
                 (lambda (selected directory)
                   (setq opened-profile selected
                         opened-directory directory))))
        (pichat--select-model-before-launch profile "/tmp/project/"))
      (should (equal "test/vendor/chosen" (plist-get opened-profile :model)))
      (should (eq 'manual (plist-get opened-profile :preset)))
      (should (equal "/tmp/project/" opened-directory))
      (should (eq previous pichat-current-session))
      (should-not (pichat-session-list)))))

(ert-deftest pichat-selected-model-transaction-displays-only-after-state-confirmation ()
  (pichat-test-with-clean-state
    (let ((previous (pichat-session-make :cwd "/tmp/previous/"))
          readiness session displayed)
      (setq pichat-current-session previous)
      (cl-letf (((symbol-function 'pichat-project-root)
                 (lambda (&optional _directory) "/tmp/project/"))
                ((symbol-function 'pichat-rpc-start) #'identity)
                ((symbol-function 'pichat-session-alive-p) (lambda (_session) t))
                ((symbol-function 'pichat-rpc-set-model)
                 (lambda (&rest _args) (ert-fail "launch used set_model")))
                ((symbol-function 'pichat-rpc-get-state)
                 (lambda (target success &optional _failure)
                   (setq session target readiness success))))
        (pichat--open-launch-profile
         (list :scope 'current :reuse 'new :persistence 'persistent
               :model "test/chosen"
               :display-function (lambda (target) (setq displayed target)))
         "/tmp/project/")
        (should session)
        (should-not displayed)
        (should (eq previous pichat-current-session))
        (funcall readiness
                 '(:success t :data (:model (:provider "test" :id "chosen")))
                 session)
        (should (eq session displayed))
        (should (eq session pichat-current-session))))))

(ert-deftest pichat-selected-model-cancellation-creates-no-runtime ()
  (dolist (persistence '(persistent ephemeral))
    (pichat-test-with-clean-state
      (let ((profile (list :scope 'current :reuse 'new
                           :persistence persistence :model 'prompt))
            opened)
        (cl-letf (((symbol-function 'pichat-list-models-async)
                   (lambda (_search callback)
                     (funcall callback '(("test" . "chosen")))))
                  ((symbol-function 'run-at-time)
                   (lambda (_time _repeat function &rest args)
                     (apply function args)))
                  ((symbol-function 'completing-read)
                   (lambda (&rest _args) (signal 'quit nil)))
                  ((symbol-function 'pichat--open-launch-profile)
                   (lambda (&rest _args) (setq opened t))))
          (pichat--select-model-before-launch profile "/tmp/project/")
          (should-not opened)
          (should-not (pichat-session-list)))))))

(ert-deftest pichat-selected-model-startup-failures-clean-runtime ()
  (dolist (stage '(readiness mismatch display))
    (pichat-test-with-clean-state
      (let (session stopped displayed)
        (cl-letf (((symbol-function 'pichat-project-root)
                   (lambda (&optional _directory) "/tmp/project/"))
                  ((symbol-function 'pichat-rpc-start) #'identity)
                  ((symbol-function 'pichat-session-alive-p) (lambda (_session) t))
                  ((symbol-function 'pichat-rpc-stop)
                   (lambda (target) (setq stopped target)))
                  ((symbol-function 'pichat-rpc-get-state)
                   (lambda (target success &optional failure)
                     (setq session target)
                     ;; Startup's own state request has no failure callback.
                     (if (eq stage 'readiness)
                         (when failure
                           (funcall failure '(:success nil :error "state failed") target))
                       (funcall success
                                (list :success t :data
                                      (list :model
                                            (if (eq stage 'mismatch)
                                                '(:provider "test" :id "other")
                                              '(:provider "test" :id "chosen"))))
                                target)))))
          (pichat--open-launch-profile
           (list :scope 'current :reuse 'new :model "test/chosen"
                 :display-function
                 (lambda (_target)
                   (if (eq stage 'display)
                       (error "display failed")
                     (setq displayed t))))
           "/tmp/project/")
          (should (eq session stopped))
          (should-not displayed)
          (should-not (pichat-session-by-runtime-id
                       (pichat-session-runtime-id session))))))))

(ert-deftest pichat-selected-model-stale-callback-cannot-display-forgotten-runtime ()
  (pichat-test-with-clean-state
    (let (session readiness displayed)
      (cl-letf (((symbol-function 'pichat-project-root)
                 (lambda (&optional _directory) "/tmp/project/"))
                ((symbol-function 'pichat-rpc-start) #'identity)
                ((symbol-function 'pichat-session-alive-p) (lambda (_session) t))
                ((symbol-function 'pichat-rpc-get-state)
                 (lambda (target success &optional _failure)
                   (setq session target readiness success))))
        (pichat--open-launch-profile
         (list :scope 'current :reuse 'new :model "test/chosen"
               :display-function (lambda (_target) (setq displayed t)))
         "/tmp/project/")
        (pichat-forget-session session)
        (funcall readiness
                 '(:success t :data (:model (:provider "test" :id "chosen")))
                 session)
        (should-not displayed)))))

(defun pichat-test-launch--state-data (model level)
  "Return Pi state data for MODEL reference and LEVEL."
  (let ((parts (split-string model "/")))
    (append (list :model (list :provider (car parts) :id (cadr parts)))
            (when level (list :thinkingLevel level)))))

(ert-deftest pichat-selected-launch-reports-thinking-and-verifies-model ()
  (dolist (case '((matching "high" "high" "test/chosen" "test/chosen" nil)
                  (clamped "high" "off" "test/chosen" "test/chosen"
                           "Requested high thinking. Pi reports off")
                  (missing "high" nil "test/chosen" "test/chosen"
                           "Requested high thinking. Pi reports unknown")
                  (invalid "high" "loud" "test/chosen" "test/chosen"
                           "Requested high thinking. Pi reports unknown")
                  (thinking-only "high" "off" nil "test/arbitrary"
                                "Requested high thinking. Pi reports off")
                  (thinking-only-matching "high" "high" nil "test/arbitrary" nil)))
    (pcase-let ((`(,name ,requested ,actual-level ,model ,actual-model ,warning)
                 case))
      (ert-info ((format "Case: %s" name))
        (pichat-test-with-clean-state
          (let ((previous (pichat-session-make :cwd "/tmp/previous/"))
                (preferred (pichat-session-make :cwd "/tmp/global/"))
                (pichat-global-directory "/tmp/global/")
                (pichat-default-model "unchanged/default")
                (pichat-rpc-command nil)
                messages displayed stopped session readiness)
            (setq pichat-current-session previous)
            (setf (pichat-session-owner-scope-key preferred) "global|local")
            (puthash "global|local" preferred pichat--sessions-by-scope)
            (cl-letf (((symbol-function 'pichat-project-root)
                       (lambda (&optional _directory) "/tmp/project/"))
                      ((symbol-function 'pichat-rpc-start) #'identity)
                      ((symbol-function 'pichat-session-alive-p)
                       (lambda (_session) t))
                      ((symbol-function 'pichat-rpc-stop)
                       (lambda (target) (setq stopped target)))
                      ((symbol-function 'pichat-rpc-set-model)
                       (lambda (&rest _args)
                         (ert-fail "launch used set_model")))
                      ((symbol-function 'pichat-rpc-get-state)
                       (lambda (target success &optional _failure)
                         (setq session target readiness success)))
                      ((symbol-function 'message)
                       (lambda (format &rest args)
                         (push (apply #'format format args) messages))))
              (pichat--open-launch-profile
               (append
                (list :scope 'global :reuse 'new :persistence 'persistent
                      :thinking requested
                      :display-function
                      (lambda (target) (push target displayed)))
                (when model (list :model model)))
               "/tmp/project/")
              (should (eq previous pichat-current-session))
              (should session)
              (should-not displayed)
              (should-not stopped)
              (funcall readiness
                       (list :success t :data
                             (pichat-test-launch--state-data actual-model
                                                            actual-level))
                       session)
              (should (equal (delq nil
                                   (list (and warning warning)))
                             (cl-remove-if-not
                              (lambda (text) (string-prefix-p "Requested " text))
                              messages)))
              (should (equal (list session) displayed))
              (should (eq session pichat-current-session))
              (should-not stopped)
              (should (eq session (pichat-session-by-runtime-id
                                   (pichat-session-runtime-id session))))
              (should (eq preferred (gethash "global|local"
                                             pichat--sessions-by-scope)))
              (should (pichat-session-default-p preferred))
              (should (equal "unchanged/default" pichat-default-model)))))))))

(ert-deftest pichat-selected-launch-wrong-model-cleans-up-without-thinking-warning ()
  (pichat-test-with-clean-state
    (let ((previous (pichat-session-make :cwd "/tmp/previous/"))
          (preferred (pichat-session-make :cwd "/tmp/global/"))
          (pichat-global-directory "/tmp/global/")
          (pichat-rpc-command nil)
          messages displayed stopped session readiness)
      (setq pichat-current-session previous)
      (setf (pichat-session-owner-scope-key preferred) "global|local")
      (puthash "global|local" preferred pichat--sessions-by-scope)
      (cl-letf (((symbol-function 'pichat-project-root)
                 (lambda (&optional _directory) "/tmp/project/"))
                ((symbol-function 'pichat-rpc-start) #'identity)
                ((symbol-function 'pichat-session-alive-p) (lambda (_session) t))
                ((symbol-function 'pichat-rpc-stop)
                 (lambda (target) (setq stopped target)))
                ((symbol-function 'pichat-rpc-get-state)
                 (lambda (target success &optional _failure)
                   (setq session target readiness success)))
                ((symbol-function 'message)
                 (lambda (format &rest args)
                   (push (apply #'format format args) messages))))
        (pichat--open-launch-profile
         (list :scope 'global :reuse 'new :persistence 'persistent
               :model "test/chosen" :thinking "high"
               :display-function (lambda (target) (push target displayed)))
         "/tmp/project/")
        (should (eq previous pichat-current-session))
        (funcall readiness
                 (list :success t :data
                       (pichat-test-launch--state-data "test/other" "off"))
                 session)
        (should-not (cl-find-if (lambda (text) (string-prefix-p "Requested " text))
                                messages))
        (should (member
                 "PiChat launch failed during startup model verification: expected test/chosen, got test/other"
                 messages))
        (should-not displayed)
        (should (eq stopped session))
        (should-not (pichat-session-by-runtime-id
                     (pichat-session-runtime-id session)))
        (should (eq previous pichat-current-session))
        (should (eq preferred (gethash "global|local" pichat--sessions-by-scope)))))))

(ert-deftest pichat-thinking-launch-rpc-failure-cleans-runtime ()
  (pichat-test-with-clean-state
    (let ((previous (pichat-session-make :cwd "/tmp/previous/"))
          (preferred (pichat-session-make :cwd "/tmp/global/"))
          (pichat-global-directory "/tmp/global/")
          (pichat-rpc-command nil)
          messages displayed stopped session readiness failure)
      (setq pichat-current-session previous)
      (setf (pichat-session-owner-scope-key preferred) "global|local")
      (puthash "global|local" preferred pichat--sessions-by-scope)
      (cl-letf (((symbol-function 'pichat-project-root)
                 (lambda (&optional _directory) "/tmp/project/"))
                ((symbol-function 'pichat-rpc-start) #'identity)
                ((symbol-function 'pichat-session-alive-p) (lambda (_session) t))
                ((symbol-function 'pichat-rpc-stop)
                 (lambda (target) (setq stopped target)))
                ((symbol-function 'pichat-rpc-get-state)
                 (lambda (target success &optional error)
                   (setq session target readiness success failure error)))
                ((symbol-function 'message)
                 (lambda (format &rest args)
                   (push (apply #'format format args) messages))))
        (pichat--open-launch-profile
         (list :scope 'global :reuse 'new :persistence 'persistent
               :thinking "high"
               :display-function (lambda (target) (push target displayed)))
         "/tmp/project/")
        (funcall failure '(:success nil :error "state failed") session)
        (should-not (cl-find-if (lambda (text) (string-prefix-p "Requested " text))
                                messages))
        (should (member
                 "PiChat launch failed during startup readiness: state failed"
                 messages))
        (should-not displayed)
        (should (eq stopped session))
        (should-not (pichat-session-by-runtime-id
                     (pichat-session-runtime-id session)))
        (should (eq previous pichat-current-session))
        (should (eq preferred (gethash "global|local" pichat--sessions-by-scope)))))))

(ert-deftest pichat-thinking-launch-stale-callback-does-not-report-or-display ()
  (pichat-test-with-clean-state
    (let ((previous (pichat-session-make :cwd "/tmp/previous/"))
          (pichat-global-directory "/tmp/global/")
          (pichat-rpc-command nil)
          messages displayed stopped session readiness)
      (setq pichat-current-session previous)
      (cl-letf (((symbol-function 'pichat-project-root)
                 (lambda (&optional _directory) "/tmp/project/"))
                ((symbol-function 'pichat-rpc-start) #'identity)
                ((symbol-function 'pichat-session-alive-p) (lambda (_session) t))
                ((symbol-function 'pichat-rpc-stop)
                 (lambda (target) (setq stopped target)))
                ((symbol-function 'pichat-rpc-get-state)
                 (lambda (target success &optional _failure)
                   (setq session target readiness success)))
                ((symbol-function 'message)
                 (lambda (format &rest args)
                   (push (apply #'format format args) messages))))
        (pichat--open-launch-profile
         (list :scope 'global :reuse 'new :persistence 'persistent
               :thinking "high"
               :display-function (lambda (target) (push target displayed)))
         "/tmp/project/")
        (pichat-forget-session session)
        (funcall readiness
                 (list :success t :data
                       (pichat-test-launch--state-data "test/other" "off"))
                 session)
        (should-not messages)
        (should-not displayed)
        (should-not stopped)
        (should (eq previous pichat-current-session))))))

(ert-deftest pichat-prompted-profile-defers-all-runtime-creation ()
  (pichat-test-with-clean-state
    (let (selected started)
      (cl-letf (((symbol-function 'pichat--select-model-before-launch)
                 (lambda (profile directory)
                   (setq selected (list profile directory))))
                ((symbol-function 'pichat-start-session)
                 (lambda (&rest _args) (setq started t))))
        (should-not
         (pichat--open-launch-profile
          '(:scope current :reuse new :model prompt) "/tmp/project/"))
        (should selected)
        (should-not started)
        (should-not (pichat-session-list))))))

(ert-deftest pichat-model-list-command-loads-launch-environment ()
  (let ((pichat-pi-executable "/opt/pi")
        (pichat-bridge-extension-file "/tmp/bridge.ts")
        (pichat-pi-extra-args '("--offline" "-e" "/tmp/provider.ts")))
    (should (equal '("/opt/pi" "-e" "/tmp/bridge.ts"
                     "--offline" "-e" "/tmp/provider.ts"
                     "--list-models" "sonnet")
                   (pichat--model-list-command " sonnet ")))))

(ert-deftest pichat-model-list-process-applies-extra-pi-environment ()
  (let ((process-environment
         (cons "PICHAT_MODEL_ENV=inherited" process-environment))
        (pichat-pi-extra-env '(("PICHAT_MODEL_ENV" . "models")))
        captured buffers)
    (unwind-protect
        (cl-letf (((symbol-function 'pichat-transport-make-process)
                   (lambda (_transport _runtime-cwd &rest args)
                     (setq captured (getenv "PICHAT_MODEL_ENV")
                           buffers (list (plist-get args :buffer)
                                         (plist-get args :stderr)))
                     'fake-process)))
          (pichat-list-models-async nil #'ignore temporary-file-directory 'local)
          (should (equal "models" captured)))
      (dolist (buffer buffers)
        (when (buffer-live-p buffer) (kill-buffer buffer))))))

(ert-deftest pichat-selected-model-rejects-complete-wrapper-before-listing ()
  (let ((pichat-rpc-command '("docker" "run" "pi"))
        listed)
    (cl-letf (((symbol-function 'pichat-list-models-async)
               (lambda (&rest _args) (setq listed t))))
      (should-error
       (pichat--select-model-before-launch
        '(:scope current :reuse new :model prompt) "/tmp/project/")
       :type 'user-error)
      (should-not listed))))

(ert-deftest pichat-launch-transient-arguments-compose-and-imply-independent ()
  (dolist (case '((nil current preferred persistent default default)
                  (("--global") global preferred persistent default default)
                  (("--new") current new persistent default default)
                  (("--ephemeral") current new ephemeral default default)
                  (("--model") current new persistent default prompt)
                  (("--preset=manual") current new persistent manual default)
                  (("--global" "--ephemeral" "--model" "--preset=review")
                   global new ephemeral review prompt)))
    (pcase-let* ((`(,arguments ,scope ,reuse ,persistence ,preset ,model) case)
                 (profile (pichat--launch-profile-from-arguments arguments)))
      (should (eq scope (plist-get profile :scope)))
      (should (eq reuse (plist-get profile :reuse)))
      (should (eq persistence (plist-get profile :persistence)))
      (should (eq preset (plist-get profile :preset)))
      (should (eq model (plist-get profile :model))))))

(ert-deftest pichat-launch-context-uses-configured-display-policy ()
  (let* ((display (lambda (_session) nil))
         (pichat-launch-display-chat-function display)
         (context (pichat--make-launch-context))
         (profile (pichat--launch-profile-from-arguments nil context)))
    (should (eq display (plist-get profile :display-function)))
    (should (eq #'pichat-chat-open
                (plist-get
                 (pichat--launch-profile-from-arguments
                  nil (pichat--make-launch-context #'pichat-chat-open))
                 :display-function)))))

(ert-deftest pichat-launch-transient-selects-a-configured-target ()
  (let ((pichat-targets '((lima-devbox :kind ssh
                           :tramp-prefix "/ssh:lima-devbox:"))))
    (let ((profile
           (pichat--launch-profile-from-arguments
            '("--target=lima-devbox"))))
      (should (eq 'lima-devbox (plist-get profile :target)))
      (should (equal 'lima-devbox
                     (plist-get (pichat-normalize-launch-profile profile)
                                :target))))))

(ert-deftest pichat-launch-transient-description-shows-normalized-profile ()
  (cl-letf (((symbol-function 'transient-get-value)
             (lambda () '("--global" "--ephemeral" "--model" "--preset=review")))
            ((symbol-function 'pichat--launch-menu-context) (lambda (&rest _args) nil)))
    (should (equal "Launch independent (review)"
                   (pichat--launch-action-description)))))

(ert-deftest pichat-launch-selected-conversation-without-directory-uses-owner-target ()
  "A launcher opened without a directory, as from the manager, still
checks a saved session's target against its resolved owner scope."
  (let* ((default-directory temporary-file-directory)
         (transport (pichat-transport-resolve default-directory))
         (scope nil))
    (cl-letf (((symbol-function 'pichat--launch-menu-context) (lambda (&rest _) scope))
              ((symbol-function 'transient-get-value) (lambda (&rest _) nil)))
      (dolist (case (list (cons transport "Launch independent")
                          (cons 'other "Blocked · session on another target")))
        (setq scope (list :directory nil
                          :conversation
                          (list :kind 'saved
                                :selection (list :transport (car case)))))
        (should (string-prefix-p (cdr case)
                                 (pichat--launch-action-description)))))))

(ert-deftest pichat-launch-selected-conversation-details-are-full-width ()
  (let* ((selection (list :title "what tools are available here"
                          :session-id "01a16663abcdef"
                          :cwd "/home/mojo"))
         (scope (list :directory "/home/mojo/"
                      :conversation (list :kind 'saved :selection selection)))
         (transient--prefix (transient--init-prefix 'pichat-launch))
         (transient--layout (transient--init-suffixes 'pichat-launch))
         (transient--suffixes (transient--flatten-suffixes transient--layout)))
    (cl-letf (((symbol-function 'pichat--launch-menu-context)
               (lambda (&rest _) scope))
              ((symbol-function 'transient-get-value)
               (lambda (&rest _) nil))
              ((symbol-function 'pichat--resolve-launch-scope)
               (lambda (&rest _) (list "global|local" "/home/mojo/" "global"))))
      (should (equal "Selected saved conversation"
                     (pichat--launch-conversation-description)))
      (should (equal (concat "Selected: what tools are available here\n"
                             "ID: 01a16663abc… · owner: global\n"
                             "Saved cwd: /home/mojo\nAction")
                     (pichat--launch-action-heading)))
      (with-temp-buffer
        (transient--insert-groups)
        (let ((rendered (buffer-string)))
          (should (string-match-p "^Conversation +Configuration" rendered))
          (should (string-match-p "Selected saved conversation" rendered))
          (should (string-match-p "^Selected: what tools" rendered))
          (should (string-match-p "^Saved cwd: /home/mojo" rendered))
          (should (string-match-p "^Action$" rendered)))))))

(ert-deftest pichat-launch-transient-accepts-terminal-and-gui-return ()
  (let* ((transient--prefix (transient--init-prefix 'pichat-launch))
         (transient--layout (transient--init-suffixes 'pichat-launch))
         (transient--suffixes (transient--flatten-suffixes transient--layout)))
    (dolist (key '("RET" "<return>"))
      (should (eq (lookup-key (transient--make-transient-map) (kbd key))
                  'pichat-launch-execute)))
    (with-temp-buffer
      (cl-letf (((symbol-function 'pichat--launch-menu-context) (lambda (&rest _) nil))
                ((symbol-function 'transient-get-value) (lambda (&rest _) nil)))
        (transient--insert-groups))
      (should (string-match-p "s Default conversation" (buffer-string)))
      (should (string-match-p "RET Launch preferred" (buffer-string)))
      (should (string-match-p "<return> Same as RET" (buffer-string))))))

(ert-deftest pichat-launch-suffix-refuses-another-prefixs-context ()
  (let ((transient-current-prefix
         (transient-prefix :command 'pichat-job-edit-menu
                           :scope (list :directory "/tmp/foreign/")))
        (transient--prefix nil))
    (cl-letf (((symbol-function 'pichat--open-launch-profile)
               (lambda (&rest _) (ert-fail "Launched from a foreign scope"))))
      (let ((err (should-error (call-interactively #'pichat-launch-execute)
                               :type 'user-error)))
        (should (string-match-p "Launcher closed" (error-message-string err)))))))

(defun pichat-test-launch-prefix (context &optional arguments)
  "Initialize a launcher for CONTEXT with ARGUMENTS without displaying it."
  (transient--init-prefix
   'pichat-launch (list :scope (plist-get context :origin-buffer)
                        :draft (pichat--launcher-draft-create
                                :context context :arguments arguments))))

(defun pichat-test-reconfigure-prefix (scope)
  "Initialize a reconfiguration menu for restart state SCOPE."
  (transient--init-prefix
   'pichat-reconfigure-menu
   (list :draft (pichat--launcher-draft-create :context (list :reconfigure scope)))))

(ert-deftest pichat-launch-transient-initializes-with-safe-empty-value ()
  (let ((object (clone (get 'pichat-launch 'transient--prefix))))
    (oset object value '("--ephemeral" "--model" "--preset=manual"
                         "--thinking=high"))
    (transient-init-value object)
    (should-not (oref object value))))

(ert-deftest pichat-launch-transient-keeps-draft-separate-from-target ()
  (with-temp-buffer
    (let ((context (pichat--make-launch-context)) first second)
      (cl-letf (((symbol-function 'transient-setup)
                 (lambda (prefix _layout _edit &rest params)
                   (transient--init-prefix prefix params))))
        (setq first (pichat--launch-show context '("--global"))
              second (pichat--launch-stage context '("--ephemeral")
                                           :model "provider/m")))
      (let ((transient--prefix first) (transient-current-prefix nil))
        (should (eq (transient-scope 'pichat-launch) (current-buffer)))
        (should (equal (oref first value) '("--global")))
        (should-not (plist-get (pichat--launch-menu-context) :model)))
      ;; The invoking prefix still exists while its replacement is rendered.
      (let ((transient--prefix second) (transient-current-prefix first))
        (should (eq (transient-scope 'pichat-launch) (current-buffer)))
        (should (equal (oref second value) '("--ephemeral")))
        (should (equal (plist-get (pichat--launch-menu-context) :model) "provider/m"))))))

(ert-deftest pichat-launch-transient-setup-has-no-runtime-side-effects ()
  (let (started draft)
    (cl-letf (((symbol-function 'transient-setup)
               (lambda (_prefix _layout _edit &rest keys)
                 (setq draft (plist-get keys :draft))))
              ((symbol-function 'pichat--open-launch-profile)
               (lambda (&rest _args) (setq started t))))
      (call-interactively #'pichat-launch)
      (should-not started)
      (should draft)
      (should-not (pichat--launcher-draft-arguments draft)))))

(ert-deftest pichat-prefix-opens-launch-transient-without-starting-runtime ()
  (let (opened started)
    (cl-letf (((symbol-function 'pichat-launch)
               (lambda (&optional _context) (setq opened t)))
              ((symbol-function 'pichat--open-launch-profile)
               (lambda (&rest _args) (setq started t))))
      (let ((current-prefix-arg '(4)))
        (call-interactively #'pichat))
      (should opened)
      (should-not started))))

(ert-deftest pichat-launch-removed-native-backend-is-rejected ()
  (should-error (pichat-normalize-launch-profile '(:backend llm))
                :type 'user-error)
  (should-error (pichat--launch-profile-from-arguments '("--native"))
                :type 'user-error))

(ert-deftest pichat-launch-saved-selection-composes-with-scope-and-preset ()
  (let* ((conversation '(:kind saved :selection (:file "/tmp/saved.jsonl")))
         (profile (pichat--launch-profile-from-arguments
                   '("--global" "--preset=review")
                   (list :conversation conversation))))
    (should (equal conversation (plist-get profile :conversation)))
    (should (eq 'new (plist-get profile :reuse)))
    (should (eq 'global (plist-get profile :scope)))
    (should (eq 'review (plist-get profile :preset))))
  (should-not (plist-get (pichat--launch-profile-from-arguments '("--new"))
                         :conversation))
  (should-error (pichat-normalize-launch-profile
                 '(:reuse new :conversation (:kind unsupported)))
                :type 'user-error))

(defun pichat-test-launch-ret (arguments context)
  "Run the launcher RET suffix for ARGUMENTS and captured CONTEXT."
  (cl-letf (((symbol-function 'transient-args) (lambda (_) arguments))
            ((symbol-function 'pichat--launch-menu-context) (lambda (&rest _) context)))
    (call-interactively #'pichat-launch-execute)))

(ert-deftest pichat-launch-untouched-opens-independent-chat-without-rpc ()
  (pichat-test-with-clean-state
    (with-temp-buffer
      (let* ((default-directory "/tmp/launcher-project/")
             (pichat-global-directory "/tmp/launcher-global/")
             (key "project|local|/tmp/launcher-project/")
             (preferred (pichat-session-create :owner-scope-key key))
             (origin (pichat-session-create :buffer (current-buffer)
                                            :owner-scope-key key))
             (pichat-current-session preferred)
             args displayed
             (context (pichat--make-launch-context
                       (lambda (session)
                         (should (eq origin pichat-current-session))
                         (push session displayed)))))
        (puthash key preferred pichat--sessions-by-scope)
        (setq-local major-mode 'pichat-chat-mode
                    pichat-chat-session origin)
        (cl-letf (((symbol-function 'pichat-project-root) (lambda (_) default-directory))
                  ((symbol-function 'pichat-session-alive-p) (lambda (_) t))
                  ((symbol-function 'pichat-start-session)
                   (lambda (&rest _) (ert-fail "Started a runtime")))
                  ((symbol-function 'pichat-backend-get-state)
                   (lambda (&rest _) (ert-fail "Requested RPC state")))
                  ((symbol-function 'pichat--launch-menu-context) (lambda (&rest _) context))
                  ((symbol-function 'transient-get-value) (lambda () args)))
          (dolist (case `((nil . ,key)
                          (("--target=local") . ,key)
                          (("--global") . "global|local")))
            (ert-info ((format "Launch arguments: %S" (car case)))
              (setq args (car case) displayed nil
                    pichat-current-session preferred)
              (setf (pichat-session-owner-scope-key origin) (cdr case))
              (should (equal "Current chat" (pichat--launch-conversation-description)))
              (should (equal "Open current chat" (pichat--launch-action-description)))
              (should (eq origin (pichat-test-launch-ret args context)))
              (should (equal (list origin) displayed))
              (should (eq origin pichat-current-session))
              (should (eq preferred (gethash key pichat--sessions-by-scope))))))))))

(ert-deftest pichat-launch-touched-draft-keeps-normal-profile-from-chat ()
  (with-temp-buffer
    (let* ((default-directory "/tmp/launcher-project/")
           (pichat-default-preset 'manual)
           (pichat-targets '((devbox :kind ssh :tramp-prefix "/ssh:devbox:")))
           (key "project|local|/tmp/launcher-project/")
           (conversation '(:kind saved :selection (:file "/tmp/saved.jsonl")))
           (origin (pichat-session-create :buffer (current-buffer)
                                          :owner-scope-key key))
           (context (pichat--make-launch-context
                     (lambda (_) (ert-fail "Displayed the origin chat"))))
           launched)
      (setq-local major-mode 'pichat-chat-mode
                  pichat-chat-session origin)
      (cl-letf (((symbol-function 'pichat-project-root) (lambda (_) default-directory))
                ((symbol-function 'pichat-session-alive-p) (lambda (_) t))
                ((symbol-function 'pichat--open-launch-profile)
                 (lambda (profile directory)
                   (should (equal directory default-directory))
                   (setq launched profile))))
        (dolist (case `((("--new") nil :reuse new)
                        (("--ephemeral") nil :reuse new :persistence ephemeral)
                        (("--preset=review") nil :reuse new :preset review)
                        (("--model") nil :reuse new :model prompt)
                        (nil (:model "fixture/model") :reuse new :model "fixture/model")
                        (nil (:tool-selection ("read")
                              :tool-target (,default-directory current inferred))
                             :reuse new :tools ("read"))
                        (nil (:conversation ,conversation)
                             :reuse new :conversation ,conversation)
                        (("--global") nil :reuse preferred :scope global)
                        (("--target=devbox") nil :reuse preferred :target devbox)))
          (pcase-let ((`(,args ,staged . ,expected) case))
            (ert-info ((format "Draft: %S %S" args staged))
              (setq launched nil)
              (pichat-test-launch-ret args (append staged context))
              (should launched)
              (cl-loop for (key value) on expected by #'cddr
                       do (should (equal value (plist-get launched key)))))))))))

(ert-deftest pichat-launch-unusable-current-chat-falls-back-with-reason ()
  (pichat-test-with-clean-state
    (with-temp-buffer
      (let* ((default-directory "/tmp/launcher-project/")
             (scope '("project|local|/tmp/launcher-project/" "/tmp/launcher-project/" "project"))
             (origin (pichat-session-create :buffer (current-buffer)))
             (preferred (pichat-session-create :state 'idle))
             (previous (pichat-session-create))
             (pichat-current-session previous)
             (context (pichat--make-launch-context
                       (lambda (session)
                         (should (eq preferred session))
                         (should (eq preferred pichat-current-session)))))
             (synchronized nil)
             alive notice)
        (pichat-register-session origin scope)
        (puthash (car scope) preferred pichat--sessions-by-scope)
        (setq-local major-mode 'pichat-chat-mode
                    pichat-chat-session origin)
        (cl-letf (((symbol-function 'pichat-project-root) (lambda (_) default-directory))
                  ((symbol-function 'pichat-session-alive-p)
                   (lambda (session) (or (eq session preferred) alive)))
                  ((symbol-function 'pichat-start-session)
                   (lambda (&rest _) (ert-fail "Started a runtime")))
                  ((symbol-function 'pichat-backend-get-state)
                   (lambda (session &rest _) (setq synchronized session)))
                  ((symbol-function 'message)
                   (lambda (fmt &rest values) (setq notice (apply #'format fmt values)))))
          (dolist (case '((nil stopped nil "runtime is not live")
                          (t error nil "runtime is in error")
                          (t idle failed "restart or recovery is pending")
                          (t idle starting "restart or recovery is pending")))
            (pcase-let ((`(,live ,state ,phase ,reason) case))
              (ert-info ((format "Origin status: %S" case))
                (setq alive live notice nil synchronized nil
                      pichat-current-session previous)
                (setf (pichat-session-state origin) state
                      (pichat-session-restart-operation origin) (and phase (list :phase phase)))
                (if (eq phase 'starting)
                    (progn
                      (should (string-match-p
                               "A PiChat runtime is restarting in this scope"
                               (cadr (should-error (pichat-test-launch-ret nil context)
                                                   :type 'user-error))))
                      (should-not synchronized)
                      (should (eq previous pichat-current-session)))
                  (should (eq preferred (pichat-test-launch-ret nil context)))
                  (should (eq preferred synchronized))
                  (should (eq preferred pichat-current-session)))
                (should (equal (format "PiChat: current chat unavailable (%s). Using preferred launch"
                                       reason)
                               notice))))))))))

(ert-deftest pichat-launch-non-chat-and-manager-keep-preferred-launch ()
  (with-temp-buffer
    (let* ((scope '("project|local|/tmp/manager-choice/" "/tmp/manager-choice/" "choice"))
           captured context directory)
      (cl-letf (((symbol-function 'pichat--open-launch-profile)
                 (lambda (profile cwd) (setq captured profile directory cwd)))
                ((symbol-function 'pichat-session-manager--read-project-directory)
                 (lambda () (nth 1 scope)))
                ((symbol-function 'pichat-launch) (lambda (draft) (setq context draft))))
        (pichat-test-launch-ret nil (pichat--make-launch-context))
        (should (eq 'preferred (plist-get captured :reuse)))
        (should (eq 'current (plist-get captured :scope)))
        (should (equal default-directory directory))
        (pichat-session-manager-mode)
        (call-interactively #'pichat-session-manager-launch)
        (pichat-test-launch-ret nil context)
        (should (eq 'preferred (plist-get captured :reuse)))
        (should (equal (seq-take (plist-get captured :scope) 2) (seq-take scope 2)))
        (should (eq #'pichat-session-manager--display (plist-get captured :display-function)))
        (should-not directory)))))

(ert-deftest pichat-launch-conversation-direct-picker-and-clear ()
  (with-temp-buffer
    (let* ((context (pichat--make-launch-context))
           (draft context)
           (args '("--global" "--target=local"))
           (selection (pichat-sessions-selection
                       "/tmp/example.jsonl" "/tmp" pichat-transport-local))
           (picks 0)
           (reopens 0)
           working accept)
      (cl-letf (((symbol-function 'pichat--launch-menu-context) (lambda (&rest _) draft))
                ((symbol-function 'transient-args) (lambda (_) args))
                ((symbol-function 'transient-setup)
                 (lambda (_prefix _child _keys &rest options)
                   (cl-incf reopens)
                   (setq working (plist-get options :draft)
                         draft (pichat--launcher-draft-context working))))
                ((symbol-function 'pichat-sessions-select-file)
                 (cl-function
                  (lambda (callback &key session)
                    (should-not session)
                    (cl-incf picks)
                    (when accept (funcall callback selection))))))
        (call-interactively #'pichat-launch-conversation) ; No callback on cancel.
        (should (= picks 1))
        (should (= reopens 0))
        (should (eq draft context))
        (should-not (plist-get draft :conversation))
        (should (equal "Default conversation" (pichat--launch-conversation-description)))
        (setq accept t)
        (call-interactively #'pichat-launch-conversation)
        (should (= picks 2))
        (should (= reopens 1))
        (should (equal (list :kind 'saved :selection selection)
                       (plist-get draft :conversation)))
        (should (equal args (pichat--launcher-draft-arguments working)))
        (should-not (plist-get context :conversation))
        (should (equal "Selected saved conversation"
                       (pichat--launch-conversation-description)))
        (call-interactively #'pichat-launch-conversation)
        (should (= picks 2))
        (should (= reopens 2))
        (should (equal args (pichat--launcher-draft-arguments working)))
        (should-not (plist-get draft :conversation))
        (should (equal "Default conversation"
                       (pichat--launch-conversation-description)))))))

(ert-deftest pichat-launch-conversation-ssh-requires-same-target-origin ()
  (with-temp-buffer
    (let* ((pichat-targets '((devbox :kind ssh :tramp-prefix "/ssh:devbox:")))
           (context (pichat--make-launch-context))
           (transport (pichat-transport-resolve "/ssh:devbox:/tmp/" 'devbox))
           (runtime (pichat-session-create :buffer (current-buffer)
                                           :transport transport))
           (picked nil))
      (cl-letf (((symbol-function 'pichat--launch-menu-context) (lambda (&rest _) context))
                ((symbol-function 'transient-args) (lambda (_) '("--target=devbox")))
                ((symbol-function 'pichat--resolve-launch-scope)
                 (lambda (&rest _) '("scope" "/ssh:devbox:/tmp/" "test")))
                ((symbol-function 'pichat-sessions-select-file)
                 (cl-function (lambda (_callback &key session) (setq picked session)))))
        (should-error (call-interactively #'pichat-launch-conversation) :type 'user-error)
        (setq-local pichat-chat-session
                    (pichat-session-create :transport pichat-transport-local))
        (should-error (call-interactively #'pichat-launch-conversation) :type 'user-error)
        (should-not picked)
        (setq-local pichat-chat-session runtime)
        (call-interactively #'pichat-launch-conversation)
        (should (eq picked runtime))))))

(ert-deftest pichat-launch-source-key-collapses-local-file-aliases ()
  (pichat-test-with-temp-dir dir
    (let ((file (expand-file-name "conversation.jsonl" dir))
          (alias (expand-file-name "alias.jsonl" dir)))
      (write-region "{}\n" nil file nil 'silent)
      (make-symbolic-link file alias)
      (should (equal (pichat-saved-session-file-key pichat-transport-local file)
                     (pichat-saved-session-file-key pichat-transport-local alias))))))

(ert-deftest pichat-launch-selected-file-claim-release-requires-owner-token ()
  (let* ((pichat--source-reservations (make-hash-table :test #'equal))
         (key '(local . "/tmp/selected.jsonl"))
         (token (pichat-reserve-saved-session-file key)))
    (should (eq token (pichat-saved-session-file-reserved-p key)))
    (should-error (pichat-reserve-saved-session-file key) :type 'user-error)
    (pichat-release-saved-session-file key (make-symbol "stale"))
    (should (eq token (pichat-saved-session-file-reserved-p key)))
    (pichat-release-saved-session-file key token)
    (should-not (pichat-saved-session-file-reserved-p key))))

(ert-deftest pichat-launch-hosted-saved-session-offers-only-open-or-cancel ()
  (pichat-test-with-temp-dir dir
    (let* ((file (expand-file-name "saved.jsonl" dir))
           (selection (pichat-sessions-selection file dir pichat-transport-local))
           (profile (list :scope (list "global|local|hosted-test" dir "test")
                          :target 'local :reuse 'new :persistence 'persistent
                          :conversation (list :kind 'saved :selection selection)))
           (host (pichat-session-make)))
      (write-region "{}\n" nil file nil 'silent)
      (dolist (choice '(?c ?o))
        (let (opened)
          (cl-letf (((symbol-function 'pichat-saved-session-file-writer) (lambda (_) host))
                    ((symbol-function 'read-multiple-choice)
                     (lambda (prompt choices &rest _)
                       (should (equal prompt (format "Open in runtime %s: "
                                                     (pichat-session-runtime-id host))))
                       (should (equal choices '((?o "Open") (?c "Cancel"))))
                       (list choice)))
                    ((symbol-function 'pichat-chat-open) (lambda (owner) (setq opened owner)))
                    ((symbol-function 'pichat-sessions-open-file-independently)
                     (lambda (&rest _) (ert-fail "Started another writer"))))
            (should-error (pichat--open-launch-profile profile dir) :type 'user-error))
          (should (eq opened (and (eq choice ?o) host))))))))

(ert-deftest pichat-launch-selected-file-reservation-blocks-racing-writers ()
  (pichat-test-with-temp-dir dir
    (let* ((file (expand-file-name "saved.jsonl" dir))
           (selection (pichat-sessions-selection
                       file dir pichat-transport-local
                       '(:session-id "saved" :title "Saved title")))
           (profile (list :scope (list "global|local|reservation-test"
                                       dir "reservation-test")
                          :target 'local :reuse 'new :persistence 'persistent
                          :conversation (list :kind 'saved :selection selection)))
           (pichat--source-reservations (make-hash-table :test #'equal))
           (starts 0)
           failure)
      (write-region "{}\n" nil file nil 'silent)
      (cl-letf (((symbol-function 'pichat-saved-session-file-writer)
                 (lambda (_key) nil))
                ((symbol-function 'pichat-sessions-open-file-independently)
                 (lambda (_file &rest keys)
                   (cl-incf starts)
                   (setq failure (plist-get keys :error-callback))
                   'pending)))
        (pichat--open-launch-profile profile dir)
        (should (= starts 1))
        (should-error (pichat--open-launch-profile profile dir)
                      :type 'user-error)
        (should (= starts 1))
        (funcall failure '(:error "injected startup failure") nil)
        (should (= 0 (hash-table-count pichat--source-reservations)))
        (pichat--open-launch-profile profile dir)
        (should (= starts 2))))))

(ert-deftest pichat-selected-conversation-reports-thinking-and-releases-reservation ()
  (dolist (case '((matching "high" "test/chosen" "test/chosen" nil)
                  (clamped "off" "test/chosen" "test/chosen"
                           "Requested high thinking. Pi reports off")
                  (missing nil "test/chosen" "test/chosen"
                           "Requested high thinking. Pi reports unknown")
                  (thinking-only "off" nil "test/arbitrary"
                                "Requested high thinking. Pi reports off")))
    (pcase-let ((`(,name ,actual-level ,model ,actual-model ,warning) case))
      (ert-info ((format "Case: %s" name))
        (pichat-test-with-clean-state
          (pichat-test-with-temp-dir dir
            (let* ((file (expand-file-name "saved.jsonl" dir))
                   (selection (pichat-sessions-selection
                               file dir pichat-transport-local
                               (list :session-id "saved" :title "Saved")))
                   (scope (list "global|local|selected-thinking" dir "test"))
                   (pichat--source-reservations (make-hash-table :test #'equal))
                   (previous (pichat-session-make :cwd "/tmp/previous/"))
                   (preferred (pichat-session-make :cwd "/tmp/preferred/"))
                   (pichat-default-model "unchanged/default")
                   messages displayed stopped created opened)
              (write-region "{}\n" nil file nil 'silent)
              (setq pichat-current-session previous)
              (puthash "preferred|local" preferred pichat--sessions-by-scope)
              (cl-letf (((symbol-function 'pichat-saved-session-file-writer)
                         (lambda (_key) nil))
                        ((symbol-function 'pichat-start-session)
                         (lambda (cwd owner-scope launch-options)
                           (setq created
                                 (pichat-session-make
                                  :cwd cwd
                                  :owner-scope-key (nth 0 owner-scope)
                                  :startup-model (plist-get launch-options :model)
                                  :startup-thinking (plist-get launch-options :thinking)))
                           (pichat-register-session created owner-scope)
                           created))
                        ((symbol-function 'pichat-session-alive-p)
                         (lambda (_session) t))
                        ((symbol-function 'pichat-stop-session)
                         (lambda (target) (setq stopped target)))
                        ((symbol-function 'pichat-rpc-switch-session)
                         (lambda (session _file callback &optional _error)
                           (funcall callback '(:success t :data nil) session)))
                        ((symbol-function 'pichat-rpc-get-state)
                         (lambda (session callback &optional _error)
                           (let ((data (append
                                        (list :sessionId "saved"
                                              :sessionFile file)
                                        (pichat-test-launch--state-data
                                         actual-model actual-level))))
                             (pichat-session-apply-rpc-state session data)
                             (funcall callback (list :success t :data data)
                                      session))))
                        ((symbol-function 'pichat-rpc-get-entries)
                         (lambda (session _cursor callback &optional _error)
                           (funcall callback nil session)))
                        ((symbol-function 'pichat-chat-ensure) #'ignore)
                        ((symbol-function 'pichat-chat-apply-selected-source-sync)
                         #'ignore)
                        ((symbol-function 'message)
                         (lambda (format &rest args)
                           (push (apply #'format format args) messages))))
                (setq opened
                      (pichat--open-launch-profile
                       (append
                        (list :scope scope :target 'local :reuse 'new
                              :persistence 'persistent
                              :thinking "high"
                              :conversation (list :kind 'saved
                                                  :selection selection)
                              :display-function
                              (lambda (target) (push target displayed)))
                        (when model (list :model model)))
                       dir))
                (should (eq opened created))
                (should (equal (delq nil (list (and warning warning)))
                               (cl-remove-if-not
                                (lambda (text)
                                  (string-prefix-p "Requested " text))
                                messages)))
                (should (equal (list created) displayed))
                (should (eq created pichat-current-session))
                (should-not stopped)
                (should (eq created (pichat-session-by-runtime-id
                                     (pichat-session-runtime-id created))))
                (should (= 0 (hash-table-count pichat--source-reservations)))
                (should (eq preferred
                            (gethash "preferred|local"
                                     pichat--sessions-by-scope)))
                (should (equal "unchanged/default" pichat-default-model))))))))))

(ert-deftest pichat-selected-conversation-failures-release-reservation-and-cleanup ()
  (dolist (mode '(wrong-model state-error))
    (ert-info ((format "Mode: %s" mode))
      (pichat-test-with-clean-state
        (pichat-test-with-temp-dir dir
          (let* ((file (expand-file-name "saved.jsonl" dir))
                 (selection (pichat-sessions-selection
                             file dir pichat-transport-local
                             (list :session-id "saved" :title "Saved")))
                 (scope (list "global|local|selected-failure" dir "test"))
                 (pichat--source-reservations (make-hash-table :test #'equal))
                 (previous (pichat-session-make :cwd "/tmp/previous/"))
                 (preferred (pichat-session-make :cwd "/tmp/preferred/"))
                 messages displayed stopped created)
            (write-region "{}\n" nil file nil 'silent)
            (setq pichat-current-session previous)
            (puthash "preferred|local" preferred pichat--sessions-by-scope)
            (cl-letf (((symbol-function 'pichat-saved-session-file-writer)
                       (lambda (_key) nil))
                      ((symbol-function 'pichat-start-session)
                       (lambda (cwd owner-scope launch-options)
                         (setq created
                               (pichat-session-make
                                :cwd cwd
                                :owner-scope-key (nth 0 owner-scope)
                                :startup-model (plist-get launch-options :model)
                                :startup-thinking (plist-get launch-options :thinking)))
                         (pichat-register-session created owner-scope)
                         created))
                      ((symbol-function 'pichat-session-alive-p)
                       (lambda (_session) t))
                      ((symbol-function 'pichat-stop-session)
                       (lambda (target) (setq stopped target)))
                      ((symbol-function 'pichat-rpc-switch-session)
                       (lambda (session _file callback &optional _error)
                         (funcall callback '(:success t :data nil) session)))
                      ((symbol-function 'pichat-rpc-get-state)
                       (lambda (session callback &optional failure)
                         (if (eq mode 'state-error)
                             (funcall failure '(:success nil :error "state failed")
                                      session)
                           (let ((data (append
                                        (list :sessionId "saved"
                                              :sessionFile file)
                                        (pichat-test-launch--state-data
                                         "test/other" "off"))))
                             (pichat-session-apply-rpc-state session data)
                             (funcall callback (list :success t :data data)
                                      session)))))
                      ((symbol-function 'pichat-rpc-get-entries)
                       (lambda (session _cursor callback &optional _error)
                         (funcall callback nil session)))
                      ((symbol-function 'pichat-chat-ensure) #'ignore)
                      ((symbol-function 'pichat-chat-apply-selected-source-sync)
                       #'ignore)
                      ((symbol-function 'message)
                       (lambda (format &rest args)
                         (push (apply #'format format args) messages))))
              (pichat--open-launch-profile
               (list :scope scope :target 'local :reuse 'new
                     :persistence 'persistent :model "test/chosen"
                     :thinking "high"
                     :conversation (list :kind 'saved :selection selection)
                     :display-function
                     (lambda (target) (push target displayed)))
               dir)
              (should-not (cl-find-if (lambda (text)
                                        (string-prefix-p "Requested " text))
                                      messages))
              (should (cl-some
                      (lambda (text)
                        (string-prefix-p
                         (if (eq mode 'state-error)
                             "PiChat selected conversation launch failed: state failed"
                           "PiChat selected conversation launch failed: Loaded Pi session identity or selected model differs")
                         text))
                      messages))
              (should-not displayed)
              (should (eq stopped created))
              (should-not (pichat-session-by-runtime-id
                           (pichat-session-runtime-id created)))
              (should (eq previous pichat-current-session))
              (should (= 0 (hash-table-count pichat--source-reservations)))
              (should (eq preferred
                          (gethash "preferred|local"
                                   pichat--sessions-by-scope))))))))))

(ert-deftest pichat-launch-selected-conversation-rejects-ephemeral-and-cross-target ()
  (pichat-test-with-temp-dir dir
    (let* ((selection (pichat-sessions-selection
                       (expand-file-name "saved.jsonl" dir) dir
                       pichat-transport-local))
           (profile (list :scope (list "global|local|selected-test" dir "test")
                          :target 'local :reuse 'new :persistence 'ephemeral
                          :conversation (list :kind 'saved :selection selection))))
      (should-error (pichat--open-launch-profile profile dir) :type 'user-error)
      (setq profile (plist-put profile :persistence 'persistent))
      (setq selection (plist-put selection :transport-id 'different-target))
      (should-error (pichat--open-launch-profile profile dir)
                    :type 'user-error))))

(ert-deftest pichat-sessions-selector-returns-structured-record-without-loading ()
  (let (chosen)
    (cl-letf (((symbol-function 'pichat-sessions--choose-basic-file)
               (lambda (&optional _session _record)
                 (list "/saved/test.jsonl" "/saved/cwd"
                       '(:session-id "exact-id" :candidate "bounded title"))))
              ((symbol-function 'pichat-sessions-open-file-independently)
               (lambda (&rest _) (ert-fail "Selection opened a runtime")))
              ((symbol-function 'pichat-sessions-switch-file)
               (lambda (&rest _) (ert-fail "Selection switched a runtime"))))
      (pichat-sessions-select-file (lambda (selection) (setq chosen selection))
                                   :basic t)
      (should (equal 'local (plist-get chosen :transport-id)))
      (should (equal "/saved/test.jsonl" (plist-get chosen :file)))
      (should (equal "exact-id" (plist-get chosen :session-id)))
      (should (equal "/saved/cwd" (plist-get chosen :cwd))))))

(ert-deftest pichat-reconfigure-transient-renders-blocked-restart ()
  (let* ((base (list :preset-spec (pichat-presets-resolve 'manual)))
         (draft (pichat-reconfigure-select-preset base 'coding))
         (session (pichat-session-create :id "test" :name "Conversation"
                                         :transport pichat-transport-local))
         (scope (list :origin (list :session session)
                      :base base :draft draft :blockers '("Pi is busy"))))
    (let* ((transient--prefix (pichat-test-reconfigure-prefix scope))
           (transient--layout (transient--init-suffixes 'pichat-reconfigure-menu))
           (transient--suffixes (transient--flatten-suffixes transient--layout)))
      (should (string-match-p "Blocked.*Pi is busy"
                              (pichat--reconfigure-action-heading)))
      (with-temp-buffer
        (transient--insert-groups)
        (should (string-match-p "Blocked.*Pi is busy" (buffer-string)))))))

(ert-deftest pichat-reconfigure-transient-distinguishes-tools-and-definition-changes ()
  (let* ((base (pichat-reconfigure-select-preset
                (list :preset-spec (pichat-presets-resolve 'standard)) 'manual))
         (tools (copy-tree base t))
         (definition (copy-tree base t))
         (scope (list :base base :draft tools))
         (transient--prefix (pichat-test-reconfigure-prefix scope)))
    (plist-put tools :tool-selection
               (pichat-tool-selection-resolve
                (pichat-presets-resolve 'manual) '("read")))
    (should (string-match-p "new tools" (pichat--reconfigure-action-description)))
    (plist-put (plist-get definition :preset-spec)
               :append-system-prompt "A genuinely different prompt")
    (plist-put scope :draft definition)
    (should (string-match-p "new manual definition"
                            (pichat--reconfigure-action-description)))))

(ert-deftest pichat-reconfigure-transient-labels-new-empty-pi-session ()
  (let* ((base (pichat-reconfigure-select-preset
                (list :preset-spec (pichat-presets-resolve 'standard)) 'manual))
         (draft (pichat-reconfigure-select-preset base 'coding))
         (scope (list :base base :draft draft :empty-unwritten t))
         (transient--prefix (pichat-test-reconfigure-prefix scope)))
    (should (string-match-p "New empty Pi session, keep chat and draft"
                            (pichat--reconfigure-action-heading)))))

(ert-deftest pichat-reconfigure-empty-restart-confirms-concisely ()
  (pichat-test-with-unit-session (session proc)
    (let ((pichat-chat-stop-session-on-kill nil)
          buffer prompt)
      (unwind-protect
          (progn
            (setq buffer (pichat-chat-open session))
            (let* ((base (pichat-reconfigure-select-preset
                          (list :preset-spec (pichat-presets-resolve 'standard))
                          'manual))
                   (scope (list :origin (pichat-reconfigure-capture-origin session)
                                :base base
                                :draft (pichat-reconfigure-select-preset
                                        base 'coding)
                                :empty-unwritten t)))
              (cl-letf (((symbol-function 'yes-or-no-p)
                         (lambda (question) (setq prompt question) nil))
                        ((symbol-function 'pichat-reconfigure-restart)
                         (lambda (&rest _) (ert-fail "Confirmation declined"))))
                (pichat-reconfigure-execute scope)
                (should (equal "Restart runtime? " prompt))
                (should (process-live-p proc)))))
        (when (buffer-live-p buffer) (kill-buffer buffer))))))

(ert-deftest pichat-reconfigure-saved-restart-and-recovery-prompts-are-concise ()
  (pichat-test-with-unit-session (session proc)
    (let ((pichat-chat-stop-session-on-kill nil)
          buffer prompt scope)
      (unwind-protect
          (progn
            (setq buffer (pichat-chat-open session))
            (let ((base (pichat-reconfigure-select-preset
                         (list :preset-spec (pichat-presets-resolve 'standard))
                         'manual)))
              (setq scope (list :origin (pichat-reconfigure-capture-origin session)
                                :base base
                                :draft (pichat-reconfigure-select-preset
                                        base 'coding))))
            (cl-letf (((symbol-function 'transient-scope)
                       (lambda (&rest _) scope))
                      ((symbol-function 'yes-or-no-p)
                       (lambda (question) (setq prompt question) nil))
                      ((symbol-function 'pichat-reconfigure-restart)
                       (lambda (&rest _) (ert-fail "Confirmation declined"))))
              (pichat-reconfigure-execute scope)
              (should (equal "Restart runtime? " prompt))
              (dolist (empty '(nil t))
                (let ((operation (list :phase 'failed :failure "Startup failed"
                                       :empty-unwritten empty)))
                  (setf (pichat-session-restart-operation session) operation
                        scope (list :session session :operation operation)))
                (should (string-match-p
                         (if empty "new Pi session" "Snapshot retained\\'")
                         (pichat--reconfigure-recovery-description)))
                (let (choices)
                  (cl-letf (((symbol-function 'yes-or-no-p)
                             (lambda (&rest _) (ert-fail "Recovery needs no confirmation")))
                            ((symbol-function 'pichat-reconfigure-recover)
                             (lambda (owner choice _callback)
                               (should (eq session owner))
                               (push choice choices))))
                    (pichat--reconfigure-recovery-run 'retry)
                    (pichat--reconfigure-recovery-run 'restore)
                    (setf (pichat-session-restart-operation session)
                          (copy-sequence (plist-get scope :operation)))
                    (let ((err (should-error (pichat-reconfigure-retry) :type 'user-error)))
                      (should (string-match-p "Runtime recovery changed"
                                              (error-message-string err)))))
                  (should (equal '(restore retry) choices))))
              (should (process-live-p proc))))
        (when (buffer-live-p buffer) (kill-buffer buffer))))))

(ert-deftest pichat-reconfigure-transient-noop-does-not-confirm-or-stop ()
  (pichat-test-with-unit-session (session proc)
    (let ((pichat-chat-stop-session-on-kill nil)
          buffer)
      (unwind-protect
          (progn
            (setq buffer (pichat-chat-open session))
            (let* ((base (pichat-reconfigure-select-preset
                          (list :preset-spec (pichat-presets-resolve 'standard))
                          'manual))
                   (scope (list :origin (pichat-reconfigure-capture-origin session)
                                :base base :draft (copy-tree base t)
                                :blockers '("Busy"))))
              (cl-letf (((symbol-function 'yes-or-no-p)
                         (lambda (&rest _) (ert-fail "No-op prompted to restart")))
                        ((symbol-function 'pichat-reconfigure-restart)
                         (lambda (&rest _) (ert-fail "No-op restarted"))))
                (pichat-reconfigure-execute scope)
                (should (process-live-p proc)))))
        (when (buffer-live-p buffer) (kill-buffer buffer))))))

(ert-deftest pichat-reconfigure-transient-ret-and-cancellation-are-side-effect-free ()
  (let* ((base (pichat-reconfigure-select-preset
                (list :preset-spec (pichat-presets-resolve 'standard)) 'manual))
         (scope (list :origin (list :session-id "session"
                                    :session (pichat-session-create
                                              :name "Test conversation"
                                              :transport pichat-transport-local))
                      :base base :draft (copy-tree base t)
                      :blockers nil))
         (transient--prefix (pichat-test-reconfigure-prefix scope))
         (transient--layout (transient--init-suffixes 'pichat-reconfigure-menu))
         (transient--suffixes (transient--flatten-suffixes transient--layout)))
    (dolist (key '("RET" "<return>"))
      (should (eq 'pichat-reconfigure-execute
                  (lookup-key (transient--make-transient-map) (kbd key)))))
    (with-temp-buffer
      (transient--insert-groups)
      (should (string-match-p "No changes · keep runtime" (buffer-string)))))
  (pichat-test-with-unit-session (session proc)
    (let ((pichat-chat-stop-session-on-kill nil)
          (started nil)
          buffer)
      (unwind-protect
          (progn
            (setq buffer (pichat-chat-open session))
            (let ((scope (list :origin-buffer buffer :directory default-directory)))
              (cl-letf (((symbol-function 'pichat--launch-menu-context)
                         (lambda (&rest _) scope))
                        ((symbol-function 'transient-args) (lambda (&rest _) nil))
                        ((symbol-function 'pichat--reconfigure-show)
                         (lambda (draft)
                           (let* ((state (pichat--reconfigure-menu-state draft))
                                  (origin (plist-get state :origin)))
                             (should (eq session (plist-get origin :session))))))
                        ((symbol-function 'pichat-rpc-stop)
                         (lambda (&rest _) (setq started t))))
                (call-interactively #'pichat-launch-reconfigure)
                (should-not started))))
        (when (buffer-live-p buffer) (kill-buffer buffer))))))

(ert-deftest pichat-launch-reconfigure-routes-failed-and-left-stopped-runtimes-to-recovery ()
  (pichat-test-with-unit-session (session proc)
    (let ((pichat-chat-stop-session-on-kill nil)
          opened buffer)
      (unwind-protect
          (progn
            (setq buffer (pichat-chat-open session))
            (let ((context (list :origin-buffer buffer :directory default-directory)))
              (cl-letf (((symbol-function 'pichat--launch-menu-context) (lambda (&rest _) context))
                        ((symbol-function 'transient-setup)
                         (lambda (prefix &rest args)
                           (push (cons prefix (plist-get args :scope)) opened))))
                (dolist (phase '(failed left-stopped))
                  (setf (pichat-session-restart-operation session) (list :phase phase))
                  (call-interactively #'pichat-launch-reconfigure)
                  (should (eq 'pichat-reconfigure-recovery (caar opened)))
                  (should (eq session (plist-get (cdar opened) :session)))))))
        (when (buffer-live-p buffer) (kill-buffer buffer))))))

(ert-deftest pichat-launch-reconfigure-keeps-drafts-separate ()
  (pichat-test-with-unit-session (session proc)
    (let ((pichat-chat-stop-session-on-kill nil)
          (launch-args '("--global" "--target=local" "--preset=coding"))
          (captured (pichat-presets-resolve 'manual))
          buffer context requests opened
          (transient--prefix nil)
          (transient-current-prefix nil))
      (unwind-protect
          (progn
            (setf (pichat-session-preset-spec session) captured
                  (pichat-session-extensions session) '("./active.ts")
                  (pichat-session-model session) '(:provider "test" :id "active"))
            (setq buffer (pichat-chat-open session)
                  context (list :origin-buffer buffer :directory default-directory
                                :model "test/launch" :extensions '(("./launch.ts" . t))))
            (setq transient--prefix (pichat-test-launch-prefix context launch-args))
            (cl-letf (((symbol-function 'transient-args)
                       (lambda (prefix)
                         (should (eq prefix 'pichat-launch))
                         (should (eq prefix (oref transient--prefix command)))
                         (oref transient--prefix value)))
                      ((symbol-function 'transient-setup)
                       (lambda (prefix _layout _edit &rest options)
                         (push prefix opened)
                         (setq transient--prefix (transient--init-prefix prefix options)
                               context (pichat--launcher-draft-context
                                        (plist-get options :draft)))))
                      ((symbol-function 'pichat-reconfigure-request-preflight)
                       (lambda (_origin callback) (push callback requests))))
              (setf (pichat-session-input-guard session) 'job)
              (should (equal (pichat--launch-reconfigure-blocker)
                             pichat-reconfigure--job-blocker))
              (should-error (pichat-launch-reconfigure) :type 'user-error)
              (should-not opened)
              (setf (pichat-session-input-guard session) nil)
              (pichat-launch-reconfigure)
              (let ((scope (pichat--reconfigure-menu-state))
                    (first-request (car requests)))
                (should (eq 'pichat-reconfigure-menu (car opened)))
                (should-not (oref transient--prefix value))
                (should (equal captured (plist-get (plist-get scope :draft) :preset-spec)))
                (should (equal '("./active.ts") (pichat-launch-extensions-checked
                                                   (plist-get scope :extensions))))
                (should (equal "test/active" (plist-get (plist-get scope :base) :model)))
                (should (equal "Back to launch" (pichat--launch-reconfigure-description)))
                (cl-letf (((symbol-function 'pichat-read-configuration-preset)
                           (lambda (&rest _) "coding"))
                          ((symbol-function 'pichat-tool-picker-open)
                           (lambda (_spec _tools _cwd _transport _exec callback
                                    _model _discovery extensions)
                             (should (equal '("./restart.ts") extensions))
                             (funcall callback '(:builtins ("read")))))
                          ((symbol-function 'pichat--launch-read-model-async)
                           (lambda (_cwd _transport _prompt callback)
                             (funcall callback "test/restart")))
                          ((symbol-function 'pichat-launch-extensions-open)
                           (lambda (_added _discovery _probe callback)
                             (funcall callback '(("./restart.ts" . t) ("./active.ts"))))))
                  (pichat-reconfigure-extensions)
                  (should (equal "Restart · new extensions"
                                 (pichat--reconfigure-action-description)))
                  (pichat-reconfigure-preset)
                  (pichat-reconfigure-tools)
                  (pichat-reconfigure-model))
                (pichat-launch-reconfigure)
                (should (eq 'pichat-launch (car opened)))
                (should-not (pichat--reconfigure-menu-state))
                (should (equal launch-args (oref transient--prefix value)))
                (should (equal "test/launch" (plist-get context :model)))
                (should (equal '(("./launch.ts" . t)) (plist-get context :extensions)))
                (pichat-launch-reconfigure)
                (should (eq scope (pichat--reconfigure-menu-state)))
                (should (eq 'coding (plist-get (plist-get (plist-get scope :draft)
                                                          :preset-spec) :name)))
                (should (equal '("read") (plist-get (plist-get (plist-get scope :draft)
                                                               :tool-selection) :builtins)))
                (should (equal "test/restart" (pichat-reconfigure-effective-model
                                                (plist-get scope :draft))))
                (should (equal '(("./restart.ts" . t) ("./active.ts"))
                               (plist-get scope :extensions)))
                (should (equal '("./restart.ts")
                               (plist-get (plist-get scope :draft) :extensions)))
                (should (equal '("./active.ts") (pichat-session-extensions session)))
                (funcall (car requests) '("A prompt submission is pending or in flight") nil)
                (funcall first-request nil nil)
                (should (pichat--reconfigure-action-inapt-p))
                (should (string-match-p "^Blocked: A prompt submission"
                                        (pichat--reconfigure-action-heading))))))
        (when (buffer-live-p buffer) (kill-buffer buffer))))))

(ert-deftest pichat-launch-reconfigure-preset-keeps-staged-model ()
  (pichat-test-with-unit-session (session proc)
    (setf (pichat-session-preset-spec session) (pichat-presets-resolve 'manual)
          (pichat-session-model session) '(:provider "test" :id "active"))
    (let* ((scope (pichat--launch-capture-reconfigure-scope session))
           (pichat-presets (copy-tree pichat-presets))
           (transient--prefix (pichat-test-reconfigure-prefix scope)))
      (pichat-make-preset 'pinned :model "test/pinned")
      (cl-letf (((symbol-function 'pichat--reconfigure-show) #'ignore)
                ((symbol-function 'pichat--launch-read-model-async)
                 (lambda (_cwd _transport _prompt callback)
                   (funcall callback "test/override")))
                ((symbol-function 'pichat-read-configuration-preset)
                 (lambda (&rest _) "pinned")))
        (should (equal "No changes · keep runtime" (pichat--reconfigure-action-description)))
        (pichat-reconfigure-model)
        (should (equal "Restart · new model" (pichat--reconfigure-action-description)))
        (pichat-reconfigure-preset)
        (should (equal "Model test/override" (pichat--reconfigure-launch-model-description)))
        (pichat-reconfigure-model)
        (should (equal "Model test/pinned" (pichat--reconfigure-launch-model-description)))
        (cl-letf (((symbol-function 'pichat-read-configuration-preset)
                   (lambda (&rest _) "manual")))
          (pichat-reconfigure-preset))
        (should (equal "Model test/active" (pichat--reconfigure-launch-model-description)))))))

(ert-deftest pichat-launch-reconfigure-key-requires-an-unguarded-owning-chat ()
  (pichat-test-with-unit-session (session proc)
    (let ((pichat-chat-stop-session-on-kill nil)
          (chat (pichat-chat-open session)))
      (unwind-protect
          (cl-flet ((check (origin reason)
                      (let* ((context (list :origin-buffer origin :directory default-directory))
                             (transient--prefix
                              (pichat-test-launch-prefix context))
                             (layout (transient--init-suffixes 'pichat-launch))
                             (toggle (cl-find 'pichat-launch-reconfigure
                                              (transient--flatten-suffixes layout)
                                              :key (lambda (obj) (oref obj command)))))
                        (should toggle)
                        (if reason
                            (progn
                              (should (transient--inapt-suffix-p toggle))
                              (should (string-match-p (regexp-quote reason)
                                                      (pichat--launch-reconfigure-description))))
                          (should-not (transient--inapt-suffix-p toggle))))))
            (with-temp-buffer (check (current-buffer) "Requires owning chat"))
            (check chat nil)
            (setf (pichat-session-input-guard session) 'job)
            (check chat pichat-reconfigure--job-blocker))
        (setf (pichat-session-input-guard session) nil)
        (kill-buffer chat)))))

(ert-deftest pichat-launch-reconfigure-renders-active-keys-and-blocked-action ()
  (let* ((base (list :preset-spec (pichat-presets-resolve 'manual)))
         (scope (list :base base :draft (pichat-reconfigure-select-preset base 'coding)
                      :blockers '("A prompt submission is pending or in flight")))
         (transient--prefix (pichat-test-reconfigure-prefix scope))
         (transient--layout (transient--init-suffixes 'pichat-reconfigure-menu))
         (transient--suffixes (transient--flatten-suffixes transient--layout))
         (map (transient--make-transient-map)))
    (dolist (entry '(("p" . pichat-reconfigure-preset) ("m" . pichat-reconfigure-model)
                     ("x" . pichat-reconfigure-tools) ("l" . pichat-reconfigure-extensions)
                     ("r" . pichat-launch-reconfigure)))
      (should (eq (cdr entry) (lookup-key map (kbd (car entry))))))
    (let ((keys (mapcar (lambda (obj) (oref obj key)) transient--suffixes)))
      (should (equal keys (delete-dups (copy-sequence keys))))
      (dolist (key '("g" "n" "t" "e" "s" "c"))
        (should-not (member key keys))))
    (dolist (key '("RET" "<return>"))
      (let ((suffix (cl-find key transient--suffixes :key (lambda (obj) (oref obj key))
                             :test #'equal)))
        (should (eq 'pichat-reconfigure-execute (oref suffix command)))
        (should (transient--inapt-suffix-p suffix))))
    (with-temp-buffer
      (transient--insert-groups)
      (let ((rendered (buffer-substring-no-properties (point-min) (point-max))))
        (dolist (text '("Back to launch" "Restart · manual → coding"
                        "Blocked: A prompt submission"))
          (should (string-match-p (regexp-quote text) rendered)))
        (should (string-match-p "Reconfigure · Current runtime" rendered))
        (should-not (string-match-p "Pi session:" rendered))))))

(ert-deftest pichat-launch-reconfigure-executes-only-confirmed-changed-draft ()
  (let* ((base (list :preset-spec (pichat-presets-resolve 'manual)))
         (draft (pichat-reconfigure-select-preset base 'coding))
         (origin (list :session-id "captured"))
         (scope (list :base base :draft base :origin origin :blockers '("Busy")))
         accept prompts restarts)
    (cl-letf (((symbol-function 'pichat-reconfigure-origin-current-p) (lambda (_) t))
              ((symbol-function 'yes-or-no-p)
               (lambda (prompt) (push prompt prompts) accept))
              ((symbol-function 'pichat-reconfigure-restart)
               (lambda (origin draft _callback) (push (list origin draft) restarts))))
      (pichat-reconfigure-execute scope)
      (should-not prompts)
      (plist-put scope :draft draft)
      (should-error (pichat-reconfigure-execute scope) :type 'user-error)
      (should-not prompts)
      (plist-put scope :blockers nil)
      (pichat-reconfigure-execute scope)
      (should (equal '("Restart runtime? ") prompts))
      (should-not restarts)
      (setq accept t)
      (pichat-reconfigure-execute scope)
      (should (equal (list (list origin draft)) restarts)))))

(ert-deftest pichat-launch-reconfigure-only-redraws-its-visible-draft ()
  (let* ((scope (list :base 'captured))
         (transient--prefix (pichat-test-reconfigure-prefix scope))
         (draft (pichat-transient-prefix-draft transient--prefix))
         reopened)
    (cl-letf (((symbol-function 'transient-setup)
               (lambda (prefix _layout _edit &rest args)
                 (push (cons prefix (plist-get args :draft)) reopened))))
      (pichat--reconfigure-refresh-visible-menu (list :base 'captured))
      (should-not reopened)
      (pichat--reconfigure-refresh-visible-menu scope)
      (should (equal (list (cons 'pichat-reconfigure-menu draft)) reopened))
      (setq transient--prefix (pichat-test-launch-prefix (list :reconfigure scope)))
      (pichat--reconfigure-refresh-visible-menu scope)
      (should (= 1 (length reopened))))))

(provide 'pichat-test-launch)
;;; pichat-test-launch.el ends here
