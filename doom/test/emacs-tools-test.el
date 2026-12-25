;;; emacs-tools-test.el --- tests for doom/lisp/emacs-tools.el -*- lexical-binding: t; -*-

;; Run (no Doom, no daemon, nothing to install):
;;   emacs -Q --batch -l doom/test/emacs-tools-test.el -f ert-run-tests-batch-and-exit
;; The MCP tests go through mcp-server-lib's own entry point, as the
;; emacsclient script does, so they need the package Doom installed.

(require 'ert)
(require 'json)

(defconst my/test-dir (file-name-directory (or load-file-name buffer-file-name)))
(let ((build (car (file-expand-wildcards "~/.config/emacs/.local/straight/build-*/mcp-server-lib"))))
  (when build (add-to-list 'load-path build)))

;; Doom's macro, reduced to what these files use
(defmacro after! (feature &rest body) `(with-eval-after-load ',feature ,@body))
(defvar doom-user-dir (expand-file-name "../" my/test-dir))
(defvar org-directory "~/org/")
(defvar savehist-save-hook nil)
(load (expand-file-name "../lisp/secrets.el" my/test-dir) nil t)
(load (expand-file-name "../lisp/emacs-tools.el" my/test-dir) nil t)

(defconst my/test-enc (concat "." "gpg") "Spelled apart, as in agents/pi/test.")

(defun my/test-documented-fn (a &optional b)
  "Return A and B. A test function."
  (list a b))
(defvar my/test-token "TOKEN-12345" "A test variable holding a secret value.")

;;; Looking around

(ert-deftest emacs-tools-describe-function ()
  (global-set-key (kbd "C-c z") #'my/test-documented-fn)
  (let ((text (my/emacs-describe-function "my/test-documented-fn")))
    (should (string-match-p "(a &optional b)" text))
    (should (string-match-p "Keys: C-c z" text))
    (should (string-match-p "A test function" text)))
  (should (string-match-p "C source" (my/emacs-describe-function "car")))
  (should-error (my/emacs-describe-function "no-such-function-xyz")))

(ert-deftest emacs-tools-function-source ()
  (let ((text (my/emacs-function-source "my/emacs-tools--cap")))
    (should (string-match-p "emacs-tools\\.el, line [0-9]+" text))
    (should (string-match-p "(defun my/emacs-tools--cap" text)))
  (should-error (my/emacs-function-source "car")))

(ert-deftest emacs-tools-describe-variable-never-shows-the-value ()
  (let ((text (my/emacs-describe-variable "my/test-token")))
    (should (string-match-p "A test variable" text))
    (should (string-match-p "Value: a string" text))
    (should-not (string-match-p "TOKEN-12345" text))))

(ert-deftest emacs-tools-apropos ()
  (should (string-match-p "my/emacs-eval (function)" (my/emacs-apropos "^my/emacs-eval$")))
  (should (string-match-p "Nothing matches" (my/emacs-apropos "^no-such-symbol-xyz$"))))

(ert-deftest emacs-tools-messages-leave-out-the-secrets ()
  (message "hello from the test")
  (message "Wrote ~/org/secrets/plan.org%s" my/test-enc)
  (let ((text (my/emacs-messages 20)))
    (should (string-match-p "hello from the test" text))
    ;; The path, not the word: in batch, *Messages* also holds ERT's lines,
    ;; and this test's name says "secrets"
    (should-not (string-match-p "org/secrets" text)))
  (should (string-match-p "hello from the test" (my/emacs-messages "20"))))

(ert-deftest emacs-tools-backtrace-has-no-arguments ()
  (with-current-buffer (get-buffer-create "*Backtrace*")
    (erase-buffer)
    (insert "Debugger entered--Lisp error: (error \"boom\")\n"
            "  error(\"boom\")\n"
            "  my-fn(\"decrypted note text\")\n"
            "  (my-other-fn \"more text\")\n"))
  (let ((text (my/emacs-backtrace)))
    (should (string-match-p "boom" text))
    (should (string-match-p "  my-fn" text))
    (should (string-match-p "  my-other-fn" text))
    (should-not (string-match-p "decrypted\\|more text" text)))
  (kill-buffer "*Backtrace*")
  (should (string-match-p "No backtrace" (my/emacs-backtrace))))

;;; Eval

(defvar my/test-asked nil "The code the stubbed prompt was shown.")

(defmacro my/test-with-answer (answer &rest body)
  "Run BODY with the approval prompt answering ANSWER."
  (declare (indent 1))
  `(let ((my/test-asked nil)
         (my/emacs-eval-ask-function (lambda (code) (push code my/test-asked) ,answer)))
     ,@body))

(ert-deftest emacs-tools-eval-runs-only-on-yes ()
  (defvar my/test-counter 0)
  (my/test-with-answer t
    (should (equal (my/emacs-eval "(setq my/test-counter (1+ my/test-counter)) (* 6 7)") "42"))
    (should (= my/test-counter 1))
    (should (= (length my/test-asked) 1)))
  (my/test-with-answer nil
    (should-error (my/emacs-eval "(setq my/test-counter 100)") :type 'error)
    (should (= my/test-counter 1))))

(ert-deftest emacs-tools-eval-refuses-secrets-without-asking ()
  (my/test-with-answer t
    (dolist (code (list "(find-file \"~/org/secrets/plan.org\")"
                        (format "(insert-file-contents \"notes%s\")" my/test-enc)
                        "(epa-decrypt-file \"x\")"
                        "(shell-command \"gpg -d x\")"))
      (should-error (my/emacs-eval code)))
    (should (null my/test-asked))))

(ert-deftest emacs-tools-eval-reports-errors ()
  (my/test-with-answer t
    (should (string-prefix-p "Error:" (my/emacs-eval "(car 1)"))))
  (my/test-with-answer t
    (should-error (my/emacs-eval "(car"))
    (should (null my/test-asked))))

(ert-deftest emacs-tools-eval-without-a-frame-refuses-instead-of-hanging ()
  ;; A daemon with no frame open: asking there would wait forever, and hold
  ;; every other client's request (found by a live test, not here)
  (cl-letf (((symbol-function 'my/emacs-eval--frame) #'ignore)
            ((symbol-function 'yes-or-no-p) (lambda (&rest _) (error "Asked"))))
    (should-error (my/emacs-eval--ask "(+ 1 2)"))
    (should (string-match-p "No Emacs frame"
                            (condition-case err (my/emacs-eval--ask "(+ 1 2)")
                              (error (error-message-string err)))))))

(ert-deftest emacs-tools-eval-closes-its-alert ()
  "The request's alert waits for the answer: once answered, it goes,
whatever the answer, a C-g included."
  (dolist (answer (list (lambda (&rest _) t)
                        (lambda (&rest _) nil)
                        (lambda (&rest _) (signal 'quit nil))))
    (let ((closed 0) (asked nil))
      (cl-letf (((symbol-function 'my/emacs-eval--frame) #'selected-frame)
                ((symbol-function 'my/alerts-attention)
                 (lambda (title body &rest _)
                   (push (list title body) asked)
                   (lambda () (cl-incf closed))))
                ((symbol-function 'yes-or-no-p) answer))
        (condition-case nil
            (my/emacs-eval--ask "(+ 1 2)")
          (quit nil)))
      (should (equal asked '(("Emacs" "An agent wants to evaluate Elisp"))))
      (should (= closed 1)))))

(ert-deftest emacs-tools-eval-is-logged ()
  (my/test-with-answer nil
    (ignore-errors (my/emacs-eval "(+ 1 2)")))
  (with-current-buffer "*AI eval log*"
    (should (string-match-p "declined\n(\\+ 1 2)" (buffer-string)))))

;;; MCP, through mcp-server-lib's entry point

(defun my/test-rpc (method &optional params)
  "Send METHOD with PARAMS to server \"emacs\"; return the parsed reply."
  (json-parse-string
   (mcp-server-lib-process-jsonrpc
    (json-encode `((jsonrpc . "2.0") (id . 1) (method . ,method)
                   ,@(when params `((params . ,params)))))
    "emacs")
   :object-type 'alist))

(ert-deftest emacs-tools-mcp-end-to-end ()
  (skip-unless (locate-library "mcp-server-lib"))
  (let* ((dir (make-temp-file "emacs-mcp-" t))
         (my/emacs-mcp-script (expand-file-name "emacs-mcp-stdio.sh" dir)))
    ;; lisp/agents.el's, which worktrees.el adds to
    (defvar my/agents-arrange-functions nil)
    (defvar my/agents-group-note-functions nil)
    (load (expand-file-name "../lisp/worktrees.el" my/test-dir) nil t)
    (my/emacs-mcp-setup)
    (should (file-executable-p my/emacs-mcp-script))
    (should (file-executable-p (expand-file-name "emacs-mcp-lib.sh" dir)))
    (let* ((tools (alist-get 'tools (alist-get 'result (my/test-rpc "tools/list"))))
           (names (mapcar (lambda (tool) (alist-get 'name tool)) tools))
           (describe (seq-find (lambda (tool) (equal (alist-get 'name tool) "describe_function")) tools)))
      (should (equal (sort names #'string<)
                     '("apropos" "backtrace" "close_worktree" "describe_function"
                       "describe_variable" "eval_elisp" "function_source"
                       "list_worktrees" "merge_worktree" "message_worktree"
                       "messages" "open_worktree")))
      (should (alist-get 'name (alist-get 'properties (alist-get 'inputSchema describe))))
      ;; agents/emacs-mcp.sh fills in the caller: an agent needn't
      (let ((open (seq-find (lambda (tool) (equal (alist-get 'name tool) "open_worktree")) tools)))
        (should (equal (alist-get 'required (alist-get 'inputSchema open))
                       ["name" "agent" "task"]))
        (should (alist-get 'caller (alist-get 'properties (alist-get 'inputSchema open))))
        (should (eq (alist-get 'readOnlyHint (alist-get 'annotations open)) :false))))
    (let ((result (alist-get 'result (my/test-rpc "tools/call"
                                                  '((name . "list_worktrees")
                                                    (arguments . ((caller . ""))))))))
      (should (string-match-p "Only an agent running in an Emacs terminal"
                              (alist-get 'text (aref (alist-get 'content result) 0)))))
    (let ((result (alist-get 'result (my/test-rpc "tools/call"
                                                  '((name . "describe_function")
                                                    (arguments . ((name . "my/test-documented-fn"))))))))
      (should (eq (alist-get 'isError result) :false))
      (should (string-match-p "A test function" (alist-get 'text (aref (alist-get 'content result) 0)))))
    ;; A refusal is a tool error the agent can read, not a protocol error
    (my/test-with-answer nil
      (let ((result (alist-get 'result (my/test-rpc "tools/call"
                                                    '((name . "eval_elisp")
                                                      (arguments . ((code . "(+ 1 2)"))))))))
        (should (eq (alist-get 'isError result) t))
        (should (string-match-p "declined" (alist-get 'text (aref (alist-get 'content result) 0))))))
    (mcp-server-lib-stop)
    (delete-directory dir t)))

;;; emacs-tools-test.el ends here
