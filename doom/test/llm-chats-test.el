;;; llm-chats-test.el --- tests for doom/lisp/llm-chats.el -*- lexical-binding: t; -*-

;; Run (no Doom, no daemon, no server):
;;   emacs -Q --batch -l doom/test/llm-chats-test.el -f ert-run-tests-batch-and-exit
;; It loads the gptel Doom installed, so the requests' states are gptel's own.

(require 'ert)
(require 'cl-lib)

(defconst my/test-dir (file-name-directory (or load-file-name buffer-file-name)))
(dolist (dir (file-expand-wildcards (format "~/.config/emacs/.local/straight/build-%s/*" emacs-version)))
  (add-to-list 'load-path dir t))

;; Doom's macros and variables, reduced to what these files use
(defmacro after! (feature &rest body) `(with-eval-after-load ',feature ,@body))
(defmacro map! (&rest _) nil)
(defvar doom-user-dir (expand-file-name "../" my/test-dir))
(defvar +workspaces-main "main")
;; From lisp/terminals.el, which needs all of Doom
(defun my/terminal-role (buffer-name)
  (and (string-match ".* :: \\(.+\\)\\'" buffer-name)
       (match-string 1 buffer-name)))
(defvar my/project-agents '("claude" "codex"))
(load (expand-file-name "../lisp/agent-tabs.el" my/test-dir) nil t)
(load (expand-file-name "../lisp/agents.el" my/test-dir) nil t)
(load (expand-file-name "../lisp/llm-chats.el" my/test-dir) nil t)

;; Asked now: the other tests need gptel loaded
(defconst my/test-rows-before-gptel
  (if (featurep 'gptel) 'loaded-too-early (my/gptel-chats--rows)))
(require 'gptel)
;; Its default backend, which starting a chat makes
(require 'gptel-openai)

(ert-deftest llm-chats-none-while-gptel-is-not-loaded ()
  (should-not my/test-rows-before-gptel))

(ert-deftest llm-chats-open-with-the-agents ()
  "`gptel' itself puts a chat over the agent on screen, and selects it."
  (let ((agent (get-buffer-create "proj :: codex"))
        (gptel-default-mode 'text-mode)
        (chat nil))
    (save-window-excursion
      (unwind-protect
          (progn
            (switch-to-buffer "*scratch*")
            (delete-other-windows)
            (let ((pane (split-window nil nil 'right)))
              (set-window-buffer pane agent)
              (setq chat (gptel "*a chat*" nil nil t))
              (should (eq (selected-window) pane))
              (should (eq (window-buffer pane) chat))))
        (delete-other-windows)
        (when chat (kill-buffer chat))
        (kill-buffer agent)))))

(ert-deftest llm-chats-named-after-the-workspace ()
  "`my/gptel-chat' asks for no name: one chat per workspace, in its project."
  (let* ((root (file-name-as-directory (make-temp-file "chat" t)))
         (gptel-default-mode 'text-mode)
         (workspace "proj")
         (project root)
         (secret nil))
    (cl-letf (((symbol-function '+workspace-current-name) (lambda () workspace))
              ((symbol-function 'my/workspace-project-root) (lambda () project))
              ((symbol-function 'my/secrets-buffer-p) (lambda () secret))
              ((symbol-function 'read-buffer) (lambda (&rest _) (error "Asked"))))
      (save-window-excursion
        (unwind-protect
            (with-temp-buffer
              (setq default-directory temporary-file-directory)
              (let ((chat (my/gptel-chat (my/gptel-chat-name))))
                (should (equal (buffer-name chat) "proj :: gptel"))
                (should (buffer-local-value 'gptel-mode chat))
                (should (equal (buffer-local-value 'default-directory chat) root))
                ;; Again, with a selection: the same chat, at its end
                (should (eq (my/gptel-chat (my/gptel-chat-name) "picked") chat))
                (with-current-buffer chat
                  (should (string-suffix-p "picked" (buffer-string)))
                  (should-not (bound-and-true-p my/gptel-holds-secrets)))
                ;; From a decrypted note: for the local model only, from now on
                (setq secret t)
                (my/gptel-chat (my/gptel-chat-name) "hidden")
                (should (buffer-local-value 'my/gptel-holds-secrets chat)))
              ;; No project: where you are
              (setq workspace "main" project nil)
              (let ((chat (my/gptel-chat (my/gptel-chat-name))))
                (should (equal (buffer-name chat) "main :: gptel"))
                (should (equal (buffer-local-value 'default-directory chat)
                               default-directory))))
          (dolist (name '("proj :: gptel" "main :: gptel"))
            (when (get-buffer name) (kill-buffer name)))
          (delete-directory root t))))))

(defmacro my/test-with-chat (state &rest body)
  "Run BODY in a chat out of sight, its last request, REQUEST, in STATE."
  (declare (indent 1))
  `(let ((default-directory temporary-file-directory)
         (request (and ,state (gptel-make-fsm :state ,state))))
     (with-temp-buffer
       (text-mode)
       (gptel-mode +1)
       (setq gptel--fsm-last request)
       ,@body)))

(defun my/test-state ()
  "Return the state the agents list shows for this chat."
  (plist-get (seq-find (lambda (row) (eq (plist-get row :buffer) (current-buffer)))
                       (my/gptel-chats--rows))
             :state))

(ert-deftest llm-chats-states ()
  (dolist (case '((nil "idle") (WAIT "working") (TYPE "working") (TOOL "working")
                  (DONE "done") (ERRS "error") (ABRT "idle")))
    (my/test-with-chat (car case)
      (should (equal (my/test-state) (cadr case))))))

(ert-deftest llm-chats-a-tool-call-waits-for-you ()
  (my/test-with-chat 'TOOL
    (insert "call")
    (let ((overlay (make-overlay (point-min) (point-max))))
      (overlay-put overlay 'gptel-tool '((tool args callback)))
      (should (equal (my/test-state) "waiting: tool"))
      ;; gptel's own cancel, from another buffer: its request stays in TOOL
      (with-temp-buffer (gptel--reject-tool-calls nil overlay))
      (should (equal (my/test-state) "idle"))
      ;; Resumed, it works again
      (setf (gptel-fsm-state request) 'WAIT)
      (should (equal (my/test-state) "working")))))

(ert-deftest llm-chats-done-until-looked-at ()
  (my/test-with-chat 'WAIT
    (save-window-excursion
      ;; Looked at while it works: the answer to come is still news
      (switch-to-buffer (current-buffer))
      (my/gptel-chats--arrived (selected-window))
      (switch-to-buffer "*scratch*"))
    (setf (gptel-fsm-state request) 'DONE)
    (run-hook-with-args 'gptel-post-response-functions 1 1)
    (should (equal (my/test-state) "done"))
    (save-window-excursion
      (switch-to-buffer (current-buffer))
      (run-hook-with-args 'window-selection-change-functions (selected-window)))
    (should (equal (my/test-state) "idle"))
    ;; The next request is news again
    (setq gptel--fsm-last (gptel-make-fsm :state 'DONE))
    (should (equal (my/test-state) "done"))))

(ert-deftest llm-chats-an-answer-you-watch-is-seen ()
  (my/test-with-chat 'DONE
    (save-window-excursion
      (switch-to-buffer (current-buffer))
      (run-hook-with-args 'gptel-post-response-functions 1 1))
    (should (equal (my/test-state) "idle"))))

(ert-deftest llm-chats-row ()
  (let ((root (file-name-as-directory (make-temp-file "chat" t))))
    (unwind-protect
        (progn
          (make-directory (expand-file-name ".git" root))
          (my/test-with-chat nil
            (insert "my secret question")
            (setq default-directory root)
            (let ((row (my/gptel-chats--row)))
              (should (equal (plist-get row :agent) "gptel"))
              (should (equal (plist-get row :workspace)
                             (file-name-nondirectory (directory-file-name root))))
              (should-not (string-match-p "secret" (plist-get row :task)))
              ;; Or a review could be sent to it
              (should-not (plist-get row :dir)))
            (setq default-directory "/ssh:nowhere:/tmp/")
            (should-not (plist-get (my/gptel-chats--row) :workspace))))
      (delete-directory root t))))

(ert-deftest llm-chats-only-chats-are-listed ()
  (with-temp-buffer
    (should-not (my/test-state)))
  (should (memq #'my/gptel-chats--rows my/agents-row-functions)))

(ert-deftest llm-chats-ret-goes-to-the-project-s-workspace ()
  (my/test-with-chat nil
    (let ((chat (current-buffer)) switched)
      (cl-letf (((symbol-function '+workspace-list-names) (lambda () '("main" "proj")))
                ((symbol-function '+workspace-current-name) (lambda () "main"))
                ((symbol-function '+workspace-switch)
                 (lambda (name) (setq switched name))))
        (save-window-excursion
          (my/agents--visit-row (list :buffer chat :workspace "proj"))
          (should (eq (window-buffer (selected-window)) chat))))
      (should (equal switched "proj")))))

;;; llm-chats-test.el ends here
