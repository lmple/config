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
(declare-function my/agents--go-to-workspace "agents")
(declare-function my/agents--leave-list "agents")
(declare-function my/open-file--window "open-file")
(defvar my/agents-mode-map)
;; Doom's :ui tabs
(defvar centaur-tabs-custom-buffer-groups)
(declare-function centaur-tabs-project-name "centaur-tabs-functions")

(defvar my/agent-graph-claude-dir
  (expand-file-name "sessions" (or (getenv "CLAUDE_CONFIG_DIR") "~/.claude"))
  "Where each running Claude Code says its session, in <its process id>.json.")

(defun my/agent-graph--claude-session (buffer)
  "Return the id of the session Claude is in, in terminal BUFFER, or nil.
Read each time: /clear and /resume change it."
  (let* ((pid (with-current-buffer buffer (ghostel-foreground-pid)))
         (file (expand-file-name (format "%s.json" pid) my/agent-graph-claude-dir)))
    (and (file-readable-p file)
         (plist-get (let ((json-object-type 'plist)) (json-read-file file))
                    :sessionId))))

(defun my/agent-graph--provider (agent)
  "Return zoe's name for AGENT, as a row says it (claude-ide, codex #ab12).
Signal an error for one zoe can't read."
  (or (seq-find (lambda (provider) (string-prefix-p provider agent))
                '("claude" "codex"))
      (user-error "zoe can't read %s's sessions" agent)))

(defun my/agent-graph--session (row)
  "Return the session of the agent of ROW, as zoe's arguments.
A helper's row says it.  A Codex in a terminal doesn't: it is the last one
written in its folder, by you and not by a helper.  Signal an error when
there is none to show."
  (let ((agent (plist-get row :agent))
        (buffer (plist-get row :buffer))
        (helper (plist-get row :helper)))
    (unless (or helper (buffer-live-p buffer))
      (user-error "No agent runs here"))
    (let ((provider (my/agent-graph--provider agent)))
      (list "--provider" provider
            (or (cond (helper (funcall (plist-get row :session)))
                      ((equal provider "claude")
                       (my/agent-graph--claude-session buffer))
                      (t (my/codex-last-session (plist-get row :dir))))
                (user-error "%s hasn't said which session it is in" agent))))))

(defun my/agent-graph-p (buffer)
  "Non-nil if BUFFER holds an agent's graph, by its name."
  (string-prefix-p "*zoe: " (buffer-name buffer)))

(defun my/agent-graph--tab-group ()
  "Return the tab group of the graph in this buffer, nil for any other buffer.
That of the files of its project, which centaur-tabs knows by a file's
name: hence the one lent here.  A name between stars would have put it
with *Messages*."
  (when (my/agent-graph-p (current-buffer))
    (let ((buffer-file-name (expand-file-name "graph" default-directory)))
      (centaur-tabs-project-name))))

(setq centaur-tabs-custom-buffer-groups #'my/agent-graph--tab-group)

(defun my/agent-graph--name (row)
  "Return the name of the graph's buffer for the agent of ROW.
Between stars, so a saved session leaves it out (lisp/terminals.el)."
  (let ((buffer (plist-get row :buffer)))
    (format "*zoe: %s %s*" (plist-get row :workspace)
            (or (and buffer (my/terminal-role (buffer-name buffer)))
                (plist-get row :agent)))))

(defun my/agent-graph--current-p (buffer command)
  "Non-nil if BUFFER is a terminal that still runs COMMAND, a list."
  (and (get-buffer-process buffer)
       (equal (alist-get 'command (buffer-local-value 'ghostel-identity buffer))
              command)))

(defun my/agent-graph--leave-h ()
  "Put back what this graph covers, in every window that shows it.
Before it closes, as centaur-tabs would then go to the next tab: this hook
is the buffer's own, which runs before that one."
  (dolist (window (get-buffer-window-list nil nil t))
    (switch-to-prev-buffer window)))

(defun my/agent-graph--show (name dir command)
  "Show COMMAND, a list, running in DIR in terminal NAME, and select it.
Over the code, beside the agent, as a file an agent opens
(`my/open-file--window').  A terminal NAME that runs something else, the
agent's session before a /clear, is replaced."
  (let ((buffer (get-buffer-create name)))
    ;; Before the old one goes, to take its window
    (select-window (my/open-file--window buffer t))
    (unless (my/agent-graph--current-p buffer command)
      (let ((kill-buffer-query-functions nil))
        (kill-buffer buffer)))
    (with-current-buffer (get-buffer-create name)
      ;; First: its tab goes by it
      (setq default-directory (file-name-as-directory dir)))
    (switch-to-buffer name)
    (unless (get-buffer-process (current-buffer))
      ;; Once shown: the terminal takes its window's size
      (ghostel-exec (current-buffer) (car command) (cdr command))
      ;; After: the terminal's mode clears the buffer's own hooks
      (add-hook 'kill-buffer-hook #'my/agent-graph--leave-h nil t))))

(defun my/agent-graph ()
  "Show the session of the agent on this line as a live graph.
In the agent's workspace, beside it, or over the code for a helper, which
has no terminal and may have finished: its subagents and the tools each one
runs, as they go; q there closes it, ? says the other keys."
  (interactive)
  (let* ((row (or (get-text-property (point) 'my/agents-row)
                  (user-error "No agent on this line")))
         (session (my/agent-graph--session row)))
    (unless (executable-find "zoe")
      (user-error "zoe isn't installed: cargo install zoetrope --version 0.2.0 --locked"))
    (my/agents--leave-list)
    (if (plist-get row :helper)
        (my/agents--go-to-workspace (plist-get row :workspace))
      (my/agents--go-to (plist-get row :buffer) (plist-get row :workspace)))
    (my/agent-graph--show (my/agent-graph--name row)
                          (or (plist-get row :dir) default-directory)
                          `("zoe" ,@session "--follow"))))

(keymap-set my/agents-mode-map "z" #'my/agent-graph)
