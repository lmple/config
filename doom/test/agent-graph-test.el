;;; agent-graph-test.el --- tests for doom/lisp/agent-graph.el -*- lexical-binding: t; -*-

;; Run (no Doom, no daemon, no zoe):
;;   emacs -Q --batch -l doom/test/agent-graph-test.el -f ert-run-tests-batch-and-exit
;; The terminal is a stand-in that runs `cat'; the windows are real.

(require 'ert)
(require 'cl-lib)
(require 'json)

(defconst my/test-dir (file-name-directory (or load-file-name buffer-file-name)))
(defvar-keymap my/agents-mode-map)
(defvar-local ghostel-identity nil)
(define-derived-mode ghostel-mode fundamental-mode "Terminal")
(defun my/terminal-role (buffer-name)
  (and (string-match ".* :: \\(.+\\)\\'" buffer-name)
       (match-string 1 buffer-name)))
;; From lisp/agent-tabs.el, chats aside
(defun my/agent-buffer-p (buffer)
  (my/terminal-role (buffer-name buffer)))
(load (expand-file-name "../lisp/open-file.el" my/test-dir) nil t)
(load (expand-file-name "../lisp/agent-graph.el" my/test-dir) nil t)

(defun my/test-exec (buffer program &optional args)
  "Stand in for `ghostel-exec': note PROGRAM and ARGS, and run `cat'."
  (with-current-buffer buffer
    (ghostel-mode)
    (setq ghostel-identity `((kind . exec) (command . (,program . ,args))))
    (make-process :name "graph" :buffer buffer :command '("cat") :noquery t)))

(defmacro my/test-with-agent (name &rest body)
  "Run BODY with `agent', the terminal NAME of an agent of process 42, and
`my/agent-graph-claude-dir' a folder of its own."
  (declare (indent 1))
  `(let ((agent (get-buffer-create ,name))
         (my/agent-graph-claude-dir (make-temp-file "claude-sessions" t)))
     (unwind-protect
         (cl-letf (((symbol-function 'ghostel-foreground-pid)
                    (lambda () (and (eq (current-buffer) agent) 42)))
                   ((symbol-function 'ghostel-exec) #'my/test-exec))
           (with-current-buffer agent (ghostel-mode))
           ,@body)
       (delete-directory my/agent-graph-claude-dir t)
       (dolist (buffer (buffer-list))
         (when (string-match-p "\\`\\*zoe\\|::" (buffer-name buffer))
           (kill-buffer buffer))))))

(defun my/test-claude-says (id)
  "Write session ID as the one of the Claude of process 42."
  (with-temp-file (expand-file-name "42.json" my/agent-graph-claude-dir)
    (insert (json-encode `((pid . 42) (sessionId . ,id) (cwd . "/tmp/proj"))))))

(defun my/test-row (agent buffer &rest more)
  (append more (list :agent agent :buffer buffer :workspace "proj" :dir "/tmp/")))

;;; Which session

(ert-deftest my/agent-graph-claude-is-its-own-session ()
  "The one its process says, of several Claudes in the project."
  (my/test-with-agent "proj :: claude-ide:two"
    (my/test-claude-says "abc-1")
    (with-temp-file (expand-file-name "43.json" my/agent-graph-claude-dir)
      (insert "{\"sessionId\": \"other\"}"))
    (should (equal (my/agent-graph--session (my/test-row "claude-ide:two" agent))
                   '("--provider" "claude" "abc-1")))))

(ert-deftest my/agent-graph-claude-says-nothing ()
  (my/test-with-agent "proj :: claude-ide"
    (should-error (my/agent-graph--session (my/test-row "claude-ide" agent))
                  :type 'user-error)))

(ert-deftest my/agent-graph-codex-is-the-last-in-its-folder ()
  (my/test-with-agent "proj :: codex"
    (cl-letf (((symbol-function 'my/codex-last-session)
               (lambda (dir) (and (equal dir "/tmp/") "/s/rollout-1.jsonl"))))
      (should (equal (my/agent-graph--session (my/test-row "codex" agent))
                     '("--provider" "codex" "/s/rollout-1.jsonl"))))
    (cl-letf (((symbol-function 'my/codex-last-session) #'ignore))
      (should-error (my/agent-graph--session (my/test-row "codex" agent))
                    :type 'user-error))))

(defun my/test-helper-row (agent session)
  "Return the row of helper AGENT, which has no terminal, in SESSION or nil."
  (my/test-row agent nil :helper t :session (lambda () session)))

(ert-deftest my/agent-graph-helper-is-its-own-session ()
  "A helper has no terminal: its row says its session."
  (should (equal (my/agent-graph--session (my/test-helper-row "codex #x1" "01a2"))
                 '("--provider" "codex" "01a2")))
  (should (equal (my/agent-graph--session (my/test-helper-row "claude #x2" "77-ab"))
                 '("--provider" "claude" "77-ab"))))

(ert-deftest my/agent-graph-refuses-what-zoe-cannot-read ()
  "pi, gptel, a pi helper, one that hasn't said its session, a worktree
nobody works in."
  (my/test-with-agent "proj :: pi"
    (dolist (row (list (my/test-row "pi" agent)
                       (my/test-row "gptel" agent)
                       (my/test-helper-row "pi-local #x1" nil)
                       (my/test-helper-row "codex #x2" nil)
                       (my/test-row "" nil)
                       (my/test-row "codex" nil)))
      (should-error (my/agent-graph--session row) :type 'user-error))))

;;; Its tab

(ert-deftest my/agent-graph-tab-goes-with-the-project-s-files ()
  "Its tab bar is the one of a file in the agent's folder; other buffers
keep theirs."
  (let ((default-directory "/tmp/proj/"))
    (cl-letf (((symbol-function 'centaur-tabs-project-name)
               (lambda () (and (buffer-file-name)
                               (concat "Project: " (file-name-directory
                                                    (buffer-file-name)))))))
      (with-temp-buffer
        (rename-buffer "*zoe: proj codex*")
        (should (equal (my/agent-graph--tab-group) "Project: /tmp/proj/"))
        (should-not (buffer-file-name)))
      (with-temp-buffer
        (should-not (my/agent-graph--tab-group))))))

;;; Showing it

(defun my/test-graph-command (name)
  (alist-get 'command (buffer-local-value 'ghostel-identity (get-buffer name))))

(defmacro my/test-with-code-and-agent (&rest body)
  "Run BODY with a file's window on the left, and in the `agent''s, on the
right, where `my/agents--go-to' leaves you."
  `(let ((file (find-file-noselect (make-temp-file "code"))))
     (unwind-protect
         (progn
           (delete-other-windows)
           (switch-to-buffer file)
           (select-window (split-window nil nil 'right))
           (switch-to-buffer agent)
           ,@body)
       (delete-other-windows)
       (kill-buffer file))))

(ert-deftest my/agent-graph-shows-over-the-code ()
  "Beside the agent, which stays, in the agent's folder, and selected."
  (my/test-with-agent "proj :: claude-ide"
    (my/test-with-code-and-agent
     (my/agent-graph--show "*zoe: a*" "/tmp" '("zoe" "x"))
     (should (equal (buffer-name (window-buffer)) "*zoe: a*"))
     (should (equal default-directory "/tmp/"))
     (should (get-buffer-window agent))
     (should-not (get-buffer-window file))
     (should (= (length (window-list)) 2)))))

(ert-deftest my/agent-graph-again-keeps-it ()
  "The same session is shown where it was; another one takes its place."
  (my/test-with-agent "proj :: claude-ide"
    (my/test-with-code-and-agent
     (my/agent-graph--show "*zoe: a*" "/tmp" '("zoe" "x"))
     (let ((first (get-buffer "*zoe: a*")))
       (my/agent-graph--show "*zoe: a*" "/tmp" '("zoe" "x"))
       (should (eq (window-buffer) first))
       (my/agent-graph--show "*zoe: a*" "/tmp" '("zoe" "y"))
       (should-not (buffer-live-p first))
       (should (equal (my/test-graph-command "*zoe: a*") '("zoe" "y")))
       (should (= (length (window-list)) 2))))))

(ert-deftest my/agent-graph-closed-brings-the-code-back ()
  "The buffer it covered, not the next tab, where centaur-tabs goes from
`kill-buffer-hook'."
  (my/test-with-agent "proj :: claude-ide"
    (my/test-with-code-and-agent
     (let* ((graph nil)
            (next-tab (lambda ()
                        (when (and (eq (current-buffer) graph)
                                   (eq (window-buffer) graph))
                          (switch-to-buffer "*Messages*")))))
       (unwind-protect
           (progn
             (add-hook 'kill-buffer-hook next-tab)
             (my/agent-graph--show "*zoe: a*" "/tmp" '("zoe" "x"))
             (setq graph (current-buffer))
             (kill-buffer graph)
             (should (eq (window-buffer) file)))
         (remove-hook 'kill-buffer-hook next-tab))))))

(ert-deftest my/agent-graph-of-another-agent-takes-the-window ()
  "The first one stays, a tab away; no window is added."
  (my/test-with-agent "proj :: claude-ide"
    (my/test-with-code-and-agent
     (my/agent-graph--show "*zoe: a*" "/tmp" '("zoe" "x"))
     (select-window (get-buffer-window agent))
     (my/agent-graph--show "*zoe: b*" "/tmp" '("zoe" "y"))
     (should (equal (buffer-name (window-buffer)) "*zoe: b*"))
     (should (get-buffer "*zoe: a*"))
     (should (get-buffer-window agent))
     (should (= (length (window-list)) 2)))))

(ert-deftest my/agent-graph-from-the-list ()
  "z on a row goes to the agent's workspace, then follows its session."
  (my/test-with-agent "proj :: claude-ide"
    (my/test-claude-says "abc-1")
    (let ((went nil))
      (cl-letf (((symbol-function 'executable-find) (lambda (&rest _) "/bin/zoe"))
                ((symbol-function 'my/agents--leave-list) #'ignore)
                ((symbol-function 'my/agents--go-to)
                 (lambda (buffer workspace) (setq went (list buffer workspace)))))
        (with-temp-buffer
          (insert (propertize "row" 'my/agents-row (my/test-row "claude-ide" agent)))
          (goto-char (point-min))
          (call-interactively (keymap-lookup my/agents-mode-map "z"))))
      (should (equal went (list agent "proj")))
      (should (equal (my/test-graph-command "*zoe: proj claude-ide*")
                     '("zoe" "--provider" "claude" "abc-1" "--follow"))))))

(ert-deftest my/agent-graph-of-a-helper ()
  "In its workspace, over the code you have there: no window is added."
  (my/test-with-agent "proj :: claude-ide"
    (my/test-with-code-and-agent
     (select-window (get-buffer-window file))
     (let ((went nil)
           (row (my/test-helper-row "codex #x1" "01a2")))
       (cl-letf (((symbol-function 'executable-find) (lambda (&rest _) "/bin/zoe"))
                 ((symbol-function 'my/agents--leave-list) #'ignore)
                 ((symbol-function 'my/agents--go-to-workspace)
                  (lambda (name) (setq went name))))
         (with-temp-buffer
           (insert (propertize "row" 'my/agents-row row))
           (goto-char (point-min))
           (my/agent-graph)))
       (should (equal went "proj"))
       (should (equal (buffer-name (window-buffer)) "*zoe: proj codex #x1*"))
       (should (get-buffer-window agent))
       (should (= (length (window-list)) 2))))))

(ert-deftest my/agent-graph-needs-zoe-and-an-agent ()
  "Without them nothing moves."
  (my/test-with-agent "proj :: claude-ide"
    (my/test-claude-says "abc-1")
    (cl-letf (((symbol-function 'executable-find) #'ignore)
              ((symbol-function 'my/agents--go-to)
               (lambda (&rest _) (ert-fail "went there"))))
      (with-temp-buffer
        (should-error (my/agent-graph) :type 'user-error)
        (insert (propertize "row" 'my/agents-row (my/test-row "claude-ide" agent)))
        (goto-char (point-min))
        (should-error (my/agent-graph) :type 'user-error)))))
