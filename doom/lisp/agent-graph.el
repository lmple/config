;;; lisp/agent-graph.el -*- lexical-binding: t; -*-

;; z in the agents list: what the agent on this line did and does, its
;; subagents and their tools, as a live graph you can also play back.  zoe
;; (zoetrope, installer/base.py) draws it in a terminal, from the session the
;; agent writes to disk: it reads, and sends nothing.
;;
;; Given a folder zoe takes its newest session, which may be another agent's
;; there or a helper's, so it is given the session itself.

(require 'json)
(require 'seq)

(defvar ghostel-identity)
(declare-function ghostel-exec "ghostel")
(declare-function ghostel-foreground-pid "ghostel")
;; Loaded before this file
(declare-function my/terminal-role "terminals")
(declare-function my/codex-last-session "terminals")
(declare-function my/agents--go-to "agents")
(declare-function my/agents--leave-list "agents")
(declare-function my/open-file--window "open-file")
(defvar my/agents-mode-map)

(defvar my/agent-graph-claude-dir
  (expand-file-name "sessions" (or (getenv "CLAUDE_CONFIG_DIR") "~/.claude"))
  "Where each running Claude Code says its session, in <its process id>.json.")

(defun my/agent-graph--claude-session (buffer)
  "Return the id of the session Claude is in, in terminal BUFFER.
Read each time: /clear and /resume change it.  Signal an error when Claude
hasn't said it."
  (let* ((pid (with-current-buffer buffer (ghostel-foreground-pid)))
         (file (expand-file-name (format "%s.json" pid) my/agent-graph-claude-dir)))
    (or (and (file-readable-p file)
             (plist-get (let ((json-object-type 'plist)) (json-read-file file))
                        :sessionId))
        (user-error "Claude hasn't said which session it is in"))))

(defun my/agent-graph--session (row)
  "Return the session of the agent of ROW, as zoe's arguments.
Codex doesn't say its own: it is the last one written in its folder, by
you and not by a helper.  Signal an error when there is none to show."
  (let ((agent (or (plist-get row :agent) ""))
        (buffer (plist-get row :buffer)))
    (cond ((plist-get row :helper)
           (user-error "Only an agent in a terminal has a graph, not a helper"))
          ((not (buffer-live-p buffer))
           (user-error "No agent runs here"))
          ((string-prefix-p "claude" agent)
           (list "--provider" "claude" (my/agent-graph--claude-session buffer)))
          ((equal agent "codex")
           (list "--provider" "codex"
                 (or (my/codex-last-session (plist-get row :dir))
                     (user-error "Codex has no session here yet"))))
          (t (user-error "zoe can't read %s's sessions" agent)))))

(defun my/agent-graph--name (row)
  "Return the name of the graph's buffer for the agent of ROW.
Between stars, so a saved session leaves it out (lisp/terminals.el)."
  (format "*zoe: %s %s*" (plist-get row :workspace)
          (or (my/terminal-role (buffer-name (plist-get row :buffer)))
              (plist-get row :agent))))

(defun my/agent-graph--current-p (buffer command)
  "Non-nil if BUFFER is a terminal that still runs COMMAND, a list."
  (and (get-buffer-process buffer)
       (equal (alist-get 'command (buffer-local-value 'ghostel-identity buffer))
              command)))

(defun my/agent-graph--show (name dir command)
  "Show COMMAND, a list, running in DIR in terminal NAME, and select it.
Over the code, beside the agent, as a file an agent opens
(`my/open-file--window').  A terminal NAME that runs something else, the
agent's session before a /clear, is replaced."
  (let ((buffer (get-buffer-create name)))
    ;; Before the old one goes, to take its window
    (select-window (my/open-file--window buffer nil))
    (unless (my/agent-graph--current-p buffer command)
      (let ((kill-buffer-query-functions nil))
        (kill-buffer buffer)))
    (switch-to-buffer (get-buffer-create name))
    (unless (get-buffer-process (current-buffer))
      (setq default-directory (file-name-as-directory dir))
      ;; Once shown: the terminal takes its window's size
      (ghostel-exec (current-buffer) (car command) (cdr command)))))

(defun my/agent-graph ()
  "Show the session of the agent on this line as a live graph.
In the agent's workspace, beside it: its subagents and the tools each one
runs, as they go; q there closes it, ? says the other keys."
  (interactive)
  (let* ((row (or (get-text-property (point) 'my/agents-row)
                  (user-error "No agent on this line")))
         (session (my/agent-graph--session row)))
    (unless (executable-find "zoe")
      (user-error "zoe isn't installed: cargo install zoetrope --locked"))
    (my/agents--leave-list)
    (my/agents--go-to (plist-get row :buffer) (plist-get row :workspace))
    (my/agent-graph--show (my/agent-graph--name row)
                          (or (plist-get row :dir) default-directory)
                          `("zoe" ,@session "--follow"))))

(keymap-set my/agents-mode-map "z" #'my/agent-graph)
