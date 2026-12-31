;;; lisp/terminals.el -*- lexical-binding: t; -*-

;; Doom's own, its :ui workspaces and :ui treemacs
(defvar doom-real-buffer-modes)
(defvar +workspaces-main)
(defvar +workspaces-switch-project-function)
(defvar +workspaces-on-switch-project-behavior)
(declare-function doom-fallback-buffer "lib/buffers")
(declare-function doom-project-find-file "lib/projects")
(declare-function +workspace-current "autoload/workspaces")
(declare-function +workspace-current-name "autoload/workspaces")
(declare-function +workspace-contains-buffer-p "autoload/workspaces")
(declare-function +workspace-exists-p "autoload/workspaces")
(declare-function +workspace-switch "autoload/workspaces")
(declare-function +treemacs/toggle "autoload")
;; Packages that load later
(defvar org-directory)
(declare-function project-root "project")
(declare-function projectile-switch-project "projectile")
(declare-function ghostel "ghostel")
(declare-function treemacs-current-visibility "treemacs-scope")
(declare-function claude-code-ide "claude-code-ide")
(declare-function claude-code-ide-continue "claude-code-ide")
(declare-function claude-code-ide-menu "claude-code-ide-transient")
(declare-function claude-code-ide-mcp--sessions-for-project "claude-code-ide-mcp")
(declare-function claude-code-ide-emacs-tools-setup "claude-code-ide-emacs-tools")
;; Defined below, once projectile loads
(declare-function projectile-default-project-name@my/worktree "terminals")

;; Emacs inherits the environment of whatever shell started it (the `emacs'
;; alias starts the daemon there), and passes it on to every terminal.
;; - From one of its own terminals: every M-x ghostel would run that
;;   terminal's command again (MY_TERMINAL_RUN, below).
;; - From inside Claude Code (e.g. `! emacs'): every agent in a terminal took
;;   itself for that session's child and turned transcript saving off, and the
;;   session's messaging token reached every subprocess. Its IDE port made
;;   every agent's Emacs tools take it for that session (agents/emacs-mcp.sh).
;; Settings like CLAUDE_CODE_DISABLE_* are not markers and stay.
(dolist (var '("MY_TERMINAL_RUN" "MY_TERMINAL_BUFFER"
               "CLAUDECODE" "CLAUDE_PID" "CLAUDE_EFFORT"
               "CLAUDE_CODE_CHILD_SESSION" "CLAUDE_CODE_SESSION_ID"
               "CLAUDE_CODE_SESSION_ATTENDED" "CLAUDE_CODE_ENTRYPOINT"
               "CLAUDE_CODE_EXECPATH" "CLAUDE_CODE_MESSAGING_SOCKET"
               "CLAUDE_CODE_MESSAGING_TOKEN" "CLAUDE_CODE_SSE_PORT"
               "CLAUDE_CODE_CHILD_NOTES_DIR"
               "CLAUDE_CODE_STARTER_READS_FOLDER_SETTINGS" "AI_AGENT"))
  (setenv var nil))

;; Doom adds only real buffers to a workspace, and a buffer visiting no file
;; is real only by its mode. Real, a terminal belongs to the workspace it
;; opened in, so killing the workspace ends it and the agent in it, unless
;; it was shown in another workspace too.
(add-to-list 'doom-real-buffer-modes 'ghostel-mode)

(declare-function +workspaces-add-current-buffer-h "config")

(defvar my/terminals--restoring nil
  "Non-nil while a saved session's terminal opens again.")

(defun my/terminal-join-workspace-h ()
  "Add this new terminal to the current workspace.
Doom itself adds a buffer only once it is the one you are in when a command
ends.  A project's agent and shell aren't, as its layout ends in the file:
they had no tab, and outlived their workspace.  persp-mode puts a restored
terminal in its own workspace, which may not be this one."
  (unless my/terminals--restoring
    (+workspaces-add-current-buffer-h)))

(after! persp-mode
  (add-hook 'ghostel-mode-hook #'my/terminal-join-workspace-h))

;; Always a fresh terminal at the project root, never a switch to an open one:
;; the workspace's agent and shell already cover the reusable terminals.
;; Defined below, with the other named terminals.
(map! :leader
      :desc "New project terminal" "o T" #'my/project-ghostel-new)

;; ghostel-new too opens a named terminal, after the current workspace
;; (`my/workspace-ghostel-new'): an agent typed into it shows in the agents
;; list under the workspace.
(advice-add 'ghostel-new :override #'my/workspace-ghostel-new)

;; ghostel's own URL detection stops at newlines, including the ones it inserts
;; for soft wraps (marked `ghostel-wrap'), so a long URL opens truncated.
;; Dropping those newlines first rejoins it.
(defun my/buffer-urls ()
  "Return the URLs in the current buffer, newest first, soft wraps undone."
  (let ((text (buffer-string))
        (urls '()))
    (with-temp-buffer
      (insert text)
      (goto-char (point-min))
      (while (search-forward "\n" nil t)
        (when (get-text-property (match-beginning 0) 'ghostel-wrap)
          (replace-match "")))
      (goto-char (point-min))
      (while (re-search-forward
              "https?://[^ \t\n\r\"'<>`]*[^ \t\n\r\"'<>`.,;:!?)]" nil t)
        (push (match-string-no-properties 0) urls)))
    (delete-dups urls)))

(defun my/browse-url-in-buffer ()
  "Pick a URL from the current buffer, newest first, and open it."
  (interactive)
  (let ((urls (or (my/buffer-urls) (user-error "No URLs in this buffer"))))
    (browse-url
     (completing-read
      "Open URL: "
      ;; Keep newest-first: completion UIs re-sort plain lists by default
      (lambda (string pred action)
        (if (eq action 'metadata)
            '(metadata (display-sort-function . identity))
          (complete-with-action action urls string pred)))
      nil t))))

(map! :leader
      :desc "URL in buffer" "o u" #'my/browse-url-in-buffer)

;; ghostel isn't loaded yet, so without these the `let's below would bind
;; them lexically: ghostel would never see them, and its defcustoms error
;; when autoloaded inside such a binding.
(defvar ghostel-buffer-name)
(defvar ghostel-environment)

(defun my/worktree-name (dir)
  "Return \"<repo>/<name>\" for DIR, <repo>.worktrees/<name>, else nil.
The folder alone (\"web-ui\") wouldn't say of which project."
  (let* ((dir (directory-file-name (expand-file-name dir)))
         (parent (file-name-nondirectory
                  (directory-file-name (file-name-directory dir)))))
    (when (string-match "\\`\\(.+\\)\\.worktrees\\'" parent)
      (concat (match-string 1 parent) "/" (file-name-nondirectory dir)))))

;; Terminals, workspaces and the agents list go by a project's name: a
;; worktree's says its repository everywhere
(with-eval-after-load 'project
  (cl-defmethod project-name :around (project)
    (or (my/worktree-name (project-root project))
        (cl-call-next-method))))
(with-eval-after-load 'projectile
  (define-advice projectile-default-project-name (:before-until (root) my/worktree)
    (my/worktree-name root)))

(defun my/project-terminal-name (name)
  "Return \"<project> :: NAME\", project terminal NAME's buffer, for the
project at `default-directory'."
  (format "%s :: %s" (project-name (project-current t)) name))

(defun my/workspace-terminal-name (name)
  "Return the buffer name of terminal NAME of the current workspace.
In a project's workspace that is the project's
`my/project-terminal-name', so the terminal is the project's.  In any
other, such as main or org, \"<workspace> :: NAME\"."
  (let ((workspace (+workspace-current-name))
        (project (project-current)))
    (if (and project (equal (project-name project) workspace))
        (my/project-terminal-name name)
      (format "%s :: %s" workspace name))))

(defun my/terminal-role (buffer-name)
  "Return NAME from a \"<project> :: NAME\" BUFFER-NAME, or nil."
  ;; Greedy .* so a project name holding \" :: \" still yields the last part
  (and (string-match ".* :: \\(.+\\)\\'" buffer-name)
       (match-string 1 buffer-name)))

(defun my/ibuffer-format-with-term (format)
  "Return ibuffer FORMAT with term and title columns after its name column.
FORMAT is returned as is when it already has a term column, so reloading
this file doesn't add a second."
  (if (seq-some (lambda (item) (eq (car-safe item) 'term)) format)
      format
    (seq-mapcat (lambda (item)
                  (if (eq (car-safe item) 'name)
                      (list item
                            " " '(term 16 16 :left :elide)
                            " " '(title 30 30 :left :elide))
                    (list item)))
                format)))

;; Doom caps ibuffer's name column at 18 columns, so a long project name hides
;; whether a terminal is the agent, the shell or a term-N, and the mode column
;; says ghostel for all of them. The project is already shown by ibuffer's
;; per-project groups, so the role gets a column of its own. Several agents in
;; one project are all "claude" or "term-N" there, so a title column tells
;; them apart by the session's name, which follows /rename (refresh with g).
;; This runs after Doom's own `after! ibuffer', which sets the formats edited
;; here.
(after! ibuffer
  (define-ibuffer-column term (:name "Term")
    (or (and (derived-mode-p 'ghostel-mode)
             (my/terminal-role (buffer-name)))
        ""))
  (define-ibuffer-column title (:name "Title")
    (or (and (derived-mode-p 'ghostel-mode)
             (bound-and-true-p ghostel-title))
        ""))
  (setq ibuffer-formats
        (mapcar #'my/ibuffer-format-with-term ibuffer-formats)))

(defun my/ghostel-terminal (dir buffer &optional command)
  "Switch to ghostel terminal BUFFER, creating it in DIR if needed.
COMMAND, if non-nil, is typed into a new terminal's zsh (zshrc's
MY_TERMINAL_RUN), so quitting it leaves a shell; an existing BUFFER is
only shown.  The terminal ends with Emacs, the agents in it too: they
resume their conversations when started again.  Returns the buffer."
  ;; Not `ghostel-project': it keys a terminal by project root alone, so a
  ;; second call returns the first terminal whatever `ghostel-buffer-name'
  ;; says.  Plain `ghostel' keys it by buffer name, one slot per BUFFER.
  (let* ((default-directory dir)
         (ghostel-buffer-name buffer)
         ;; MY_TERMINAL_BUFFER tells agent-helper where its agent is
         (ghostel-environment
          (append (list (concat "MY_TERMINAL_BUFFER=" buffer))
                  (and command (list (concat "MY_TERMINAL_RUN=" command)))
                  (bound-and-true-p ghostel-environment))))
    (ghostel)))

(defun my/project-ghostel (name &optional command)
  "Switch to the project's ghostel terminal NAME, creating it if needed.
The terminal starts in the root of the project at `default-directory', in
buffer \"<project> :: NAME\", with COMMAND as in `my/ghostel-terminal'.
Returns the buffer."
  (let ((default-directory (project-root (project-current t))))
    (my/ghostel-terminal default-directory (my/project-terminal-name name) command)))

(defun my/free-terminal-name (name-function)
  "Return the buffer name of the lowest term-N no buffer holds.
NAME-FUNCTION maps a name to its buffer name."
  (named-let next ((n 1))
    (let ((buffer (funcall name-function (format "term-%d" n))))
      (if (get-buffer buffer)
          (next (1+ n))
        buffer))))

(defun my/project-ghostel-new ()
  "Open a new project terminal, \"<project> :: term-N\".
It starts at the project root; N is the lowest free number
(`my/free-terminal-name')."
  (interactive)
  (let ((default-directory (project-root (project-current t))))
    (my/ghostel-terminal default-directory
                         (my/free-terminal-name #'my/project-terminal-name))))

(defun my/workspace-ghostel-new ()
  "Open a new terminal here, \"<workspace> :: term-N\".
It starts in `default-directory', named after the current workspace
(`my/workspace-terminal-name'); N is the lowest free number
(`my/free-terminal-name').  Replaces `ghostel-new'.  Returns the buffer."
  (interactive)
  (my/ghostel-terminal default-directory
                       (my/free-terminal-name #'my/workspace-terminal-name)))

(defvar my/project-agent "claude"
  "Command of the agent `my/project-terminals' offers first, e.g. \"pi\".
\"claude\" runs as a claude-code-ide session (`my/project-claude-ide').
Any other agent runs in a terminal, and the command also names its buffer,
\"<project> :: <command>\", so it isn't reused for another agent.  Set it
per machine in extra_config.el.")

(defvar my/project-agents '("claude" "pi-local" "pi" "codex")
  "Agent commands `my/project-terminals' lets you pick from.
Each runs as `my/project-agent' describes.  \"pi-local\" is zshrc's alias
for pi on the local llama-server: it works because the terminal's zsh
types the command in.  \"pi\" is pi on its cloud provider, offered only
where it has one (`my/pi-cloud-p'); \"codex\" only where Codex has a
login (`my/codex-login-p').")

(defvar my/pi-settings-file "~/.pi/agent/settings.json"
  "pi's own settings, per machine: its default provider is set there.")

(defun my/pi-cloud-p ()
  "Non-nil when plain pi has a default provider other than the local one.
pi without one starts on any provider the environment holds a key for, so
the menu doesn't offer it: at home pi-local is there, at work
`/login github-copilot' and `/model' set it."
  (let ((file (expand-file-name my/pi-settings-file)))
    (when (file-readable-p file)
      (let ((provider (gethash "defaultProvider"
                               (with-temp-buffer
                                 (insert-file-contents file)
                                 (json-parse-buffer)))))
        (and (stringp provider) (not (equal provider "llama.cpp")))))))

(defvar my/codex-auth-file "~/.codex/auth.json"
  "Where `codex login' keeps Codex's login, per machine.")

(defun my/codex-login-p ()
  "Non-nil when Codex has a login on this machine.
Each machine logs in with its own subscription, home or work, never the
other's: without a login, Codex would only ask for one."
  (file-exists-p (expand-file-name my/codex-auth-file)))

(defun my/available-project-agents ()
  "`my/project-agents', without the cloud agents this machine has no login
for: \"pi\" without a cloud provider, \"codex\" without a login."
  (seq-remove (lambda (agent)
                (pcase agent
                  ("pi" (not (my/pi-cloud-p)))
                  ("codex" (not (my/codex-login-p)))))
              my/project-agents))

(defun my/read-project-agent (&optional current)
  "Ask which agent to start, `my/project-agent' offered first.
\"gptel\", the workspace's chat, comes last: it isn't one of
`my/project-agents', which can also be helpers.  CURRENT, an agent's name,
is left out.  Asks nothing when only one agent is left to start."
  (let ((agents (remove current
                        (cons my/project-agent
                              (remove my/project-agent
                                      (append (my/available-project-agents)
                                              '("gptel")))))))
    (if (cdr agents)
        (completing-read
         "Agent: "
         ;; Keep the default on top: completion UIs re-sort plain lists
         (lambda (string pred action)
           (if (eq action 'metadata)
               '(metadata (display-sort-function . identity))
             (complete-with-action action agents string pred)))
         nil t nil nil (car agents))
      (car agents))))

(defvar my/codex-sessions-dir
  (expand-file-name "sessions" (or (getenv "CODEX_HOME") "~/.codex"))
  "Where Codex keeps its sessions, one .jsonl file each, under the day's
directory.")

(defun my/codex--session-header (file)
  "Return the header of Codex session FILE, its first line, parsed; nil
when it can't be read, which is said.  The header is about 20 kB, the
conversation after it can be large: only the start is read."
  (with-temp-buffer
    (insert-file-contents file nil 0 262144)
    (goto-char (point-min))
    (condition-case err
        (json-parse-string (buffer-substring (point) (line-end-position))
                           :object-type 'plist)
      (error (display-warning 'codex (format "Unreadable Codex session %s: %s"
                                             file (error-message-string err)))
             nil))))

(defun my/codex-last-session (dir)
  "Return the file of Codex's last interactive session started in DIR, or nil.
Interactive: Codex's own TUI (originator codex-tui), started by you
(thread_source user), as `codex resume --last' picks; a helper's `codex
exec' or a subagent doesn't count.  Last written: a resumed session goes
on in its old file, named after the day it started."
  (let ((dir (directory-file-name (expand-file-name dir))))
    (and (file-directory-p my/codex-sessions-dir)
         (seq-find
          (lambda (file)
            (let ((payload (plist-get (my/codex--session-header file) :payload)))
              (and (equal (plist-get payload :originator) "codex-tui")
                   (equal (plist-get payload :thread_source) "user")
                   (stringp (plist-get payload :cwd))
                   (equal (directory-file-name (expand-file-name (plist-get payload :cwd)))
                          dir))))
          (seq-sort-by (lambda (file)
                         (float-time (file-attribute-modification-time
                                      (file-attributes file))))
                       #'>
                       (directory-files-recursively my/codex-sessions-dir
                                                    "\\.jsonl\\'"))))))

(defun my/project-agent-command (agent root)
  "Return the command that starts AGENT in project ROOT, on its last session.
pi continues the latest session of ROOT, or starts one when there is none.
Codex resumes its own when ROOT has one (`my/codex-last-session'): with
none, `codex resume --last' would exit at once.  Any other agent starts
as it is."
  (pcase agent
    ((or "pi" "pi-local") (concat agent " --continue"))
    ("codex" (if (my/codex-last-session root) "codex resume --last" "codex"))
    (_ agent)))

(defun my/claude-ide-buffer-name (directory &optional instance)
  "Return \"<project> :: claude-ide\" for DIRECTORY, \":INSTANCE\" appended.
A `claude-code-ide-buffer-name-function', in the same \"<project> :: NAME\"
form as the other project terminals, so the ibuffer Term column shows it."
  ;; Not ":: claude": claude-code-ide kills any buffer already holding the
  ;; name it starts in, and a terminal may hold that one.
  (format "%s :: claude-ide%s"
          (or (my/worktree-name directory)
              (file-name-nondirectory (directory-file-name directory)))
          (if instance (concat ":" instance) "")))

(use-package! claude-code-ide
  :defer t
  :config
  ;; Never a side window: `my/project-terminals' places the agent itself
  (setq claude-code-ide-terminal-backend 'ghostel
        claude-code-ide-use-side-window nil
        claude-code-ide-buffer-name-function #'my/claude-ide-buffer-name)
  ;; Gives Claude xref, imenu, tree-sitter and project info over MCP
  (claude-code-ide-emacs-tools-setup))

(map! :leader
      :desc "Claude Code IDE menu" "o c" #'claude-code-ide-menu)

(defun my/claude-has-conversation-p (dir)
  "Return non-nil when Claude Code has a saved conversation started in DIR.
Claude Code keeps them as .jsonl files under its config directory, in
projects/NAME, where NAME is DIR with every character other than a letter
or a digit turned into -."
  (let ((transcripts
         (expand-file-name
          (replace-regexp-in-string "[^A-Za-z0-9]" "-"
                                    (directory-file-name (expand-file-name dir)))
          (expand-file-name "projects"
                            (or (getenv "CLAUDE_CONFIG_DIR") "~/.claude")))))
    (and (file-directory-p transcripts)
         (directory-files transcripts nil "\\.jsonl\\'" t 1))))

(defun my/project-claude-ide ()
  "Show the project's claude-code-ide session in the selected window.
Starts one when the project has none, continuing the project's latest
conversation when there is one (`claude-code-ide-continue').  Of several,
it shows the first, unnamed one, or else the one used last;
`claude-code-ide' starts more."
  (require 'claude-code-ide)
  (let* ((root (expand-file-name (project-root (project-current t))))
         (live (seq-filter (lambda (session)
                             (buffer-live-p
                              (claude-code-ide-mcp-session-buffer session)))
                           (claude-code-ide-mcp--sessions-for-project root)))
         (session (or (seq-find (lambda (session)
                                  (null (claude-code-ide-mcp-session-instance-name
                                         session)))
                                live)
                      (car (seq-sort-by
                            (lambda (session)
                              (or (claude-code-ide-mcp-session-last-used session)
                                  0))
                            #'> live)))))
    (if session
        (switch-to-buffer (claude-code-ide-mcp-session-buffer session))
      ;; claude-code-ide shows a new session with plain `display-buffer'
      ;; when side windows are off; this keeps it in the selected window.
      (let ((display-buffer-overriding-action '(display-buffer-same-window)))
        ;; `claude -c' exits at once when there is nothing to continue, which
        ;; would leave a dead buffer, so only ask for it when there is.
        (if (my/claude-has-conversation-p root)
            (claude-code-ide-continue)
          (claude-code-ide))))))

(defvar my/project-file-share 0.55
  "Fraction of the width the file's window gets beside the agent and the shell.")

(defvar my/project-agent-share 0.65
  "Fraction of the agent/shell split that the agent's window gets.
The shell keeps the rest, which is still enough for a few commands.")

;; In lisp/agents.el, loaded after this file, before any project opens
(declare-function my/agents-show-in-side "agents")

(defun my/project-show-treemacs ()
  "Open treemacs on the current project, the agents list below it.
The selected window stays selected.  Treemacs keeps a tree per workspace,
so a project's new workspace starts without one, and treemacs only follows
files while it is open.  Opened from the file's window, it lands on that
file (`treemacs-follow-after-init')."
  (require 'treemacs)
  (unless (eq (treemacs-current-visibility) 'visible)
    ;; `+treemacs/toggle' selects treemacs; the file keeps the cursor
    (save-selected-window
      (+treemacs/toggle)))
  ;; Below it, the agents of every workspace, to jump to the one that waits
  (my/agents-show-in-side))

;; Doom gives each workspace a treemacs workspace of its own ("Perspective
;; NAME", from treemacs-persp) but never removes it, so they pile up, saved
;; across restarts.  Removed once the workspace is gone: removing the tree
;; of the workspace being killed, still current, would redraw its treemacs.
(declare-function treemacs-persp--format-workspace-name "treemacs-persp")
(declare-function treemacs-find-workspace-by-name "treemacs-workspaces")
(declare-function treemacs-do-remove-workspace "treemacs-workspaces")
(declare-function persp-name "persp-mode")

(defun my/treemacs-remove-workspace (name)
  "Remove treemacs workspace NAME, if there is one; warn when treemacs refuses."
  (when (treemacs-find-workspace-by-name name)
    (pcase (treemacs-do-remove-workspace name)
      (`(success . ,_) nil)
      (result (display-warning
               'treemacs (format "Treemacs workspace %s not removed: %S" name result))))))

(defun my/treemacs-forget-workspace (persp)
  "Remove PERSP's treemacs workspace once PERSP is killed.
On `persp-before-kill-functions'."
  (run-at-time 0 nil #'my/treemacs-remove-workspace
               (treemacs-persp--format-workspace-name (persp-name persp))))

(with-eval-after-load 'treemacs-persp
  (add-hook 'persp-before-kill-functions #'my/treemacs-forget-workspace))

(defun my/project-terminals (&optional dir)
  "Pick a file in the project at DIR, then open the agent and a shell beside it.
DIR defaults to `default-directory'.  The agent is picked next, from
`my/project-agents' and gptel (RET takes `my/project-agent').  Treemacs
goes on the far left, on the picked file (`my/project-show-treemacs'), the
file next to it, the agent top-right and the shell bottom-right; the agents
list of every workspace goes below treemacs.  Cancelling the
picker with \\[keyboard-quit] skips the file and puts the agent and the
shell side by side.  Either way the agent gets `my/project-agent-share' of
the space it shares with the shell.
Every terminal ends with Emacs.  Claude runs in claude-code-ide: switching
back shows the running session, and after a restart it starts again on the
project's latest conversation (`my/project-claude-ide').  The other agents
are typed into a terminal, on their last session too
(`my/project-agent-command')."
  (interactive)
  (let* ((default-directory (or dir default-directory))
         (file (progn
                 (my/layout-main-window)
                 ;; Catch C-g here so cancelling only skips the file
                 ;; instead of aborting the terminals as well.
                 (condition-case nil
                     (progn (doom-project-find-file default-directory)
                            (window-buffer))
                   (quit nil))))
         ;; Asked before any split, so C-g here leaves just the file
         (agent (my/read-project-agent)))
    (my/project-layout file agent)))

;; Shared by the workspaces' creation and `my/workspace-reset-layout', so the
;; two can't drift apart.
(defun my/layout-main-window ()
  "Select a window outside the side windows and close the others there.
Side windows, treemacs and the agents list, keep their place; the buffers
of the windows closed stay open."
  (select-window (seq-find (lambda (window)
                             (not (window-parameter window 'window-side)))
                           (window-list nil 'never)))
  (delete-other-windows))

(defun my/layout-beside (left right)
  "Lay out buffer LEFT alone, with a window to its right that RIGHT fills.
RIGHT, a function, runs with that window selected; LEFT's is selected
after."
  (my/layout-main-window)
  (switch-to-buffer left nil t)
  (let ((left-window (selected-window)))
    (select-window (split-window-right))
    (funcall right)
    (select-window left-window)))

;; In lisp/llm-chats.el, loaded after this file
(declare-function my/gptel-chat "llm-chats")
(declare-function my/gptel-chat-name "llm-chats")
(defvar gptel-display-buffer-action)

(defun my/project-show-chat ()
  "Show the workspace's gptel chat in the selected window."
  ;; First: loading it sets the variable bound below
  (require 'gptel)
  (let ((gptel-display-buffer-action '(display-buffer-same-window)))
    (my/gptel-chat (my/gptel-chat-name))))

(defun my/project-show-agent (agent)
  "Show AGENT in the selected window: a buffer, or the name of an agent.
\"claude\" is its claude-code-ide session (`my/project-claude-ide');
\"gptel\", the workspace's chat; any other name, a terminal running it on
its last session (`my/project-agent-command')."
  (cond ((bufferp agent) (switch-to-buffer agent nil t))
        ((equal agent "claude") (my/project-claude-ide))
        ((equal agent "gptel") (my/project-show-chat))
        (t (my/project-ghostel
            agent (my/project-agent-command
                   agent (project-root (project-current t)))))))

(defun my/project-layout (file agent)
  "Lay out the project at `default-directory': FILE, AGENT, the shell, treemacs.
FILE, a buffer, goes on the left, AGENT (`my/project-show-agent') top-right
and the shell bottom-right; with no FILE, the agent and the shell go side
by side.  FILE gets `my/project-file-share' of the width, the agent
`my/project-agent-share' of its space with the shell.  Treemacs and the
agents list go on the far left."
  (my/layout-main-window)
  ;; Kept: `default-directory' is the current buffer's, and showing the
  ;; file or the agent changes that buffer.
  (let ((dir default-directory)
        (file-window (when file
                       (switch-to-buffer file nil t)
                       (selected-window))))
    (when file-window
      ;; Treemacs opens after this and takes from both sides in proportion
      (select-window
       (split-window-right
        (round (* my/project-file-share (window-total-width))))))
    (let ((default-directory dir))
      (my/project-show-agent agent))
    ;; The agent's window is still selected, and a positive SIZE goes to the
    ;; selected (top or left) window, so this sizes the agent, not the shell.
    (select-window
     (if file-window
         (split-window-below
          (round (* my/project-agent-share (window-total-height))))
       (split-window-right
        (round (* my/project-agent-share (window-total-width))))))
    (let ((default-directory dir))
      (my/project-ghostel "shell"))
    (when file-window
      (select-window file-window))
    ;; Last, from the file's window when there is one, so treemacs lands on
    ;; it; without a file it opens on the project root
    (my/project-show-treemacs)))

(defun my/project-layout-file (selected buffers root)
  "Return the buffer a reset puts in the project's file window.
SELECTED, the selected window's buffer, when it visits a file; else the
first of BUFFERS that does; else Dired of ROOT."
  (or (seq-find #'buffer-file-name (cons selected buffers))
      (dired-noselect root)))

(defun my/project-agent-buffer (buffers)
  "Return the first of BUFFERS that is an agent of the current project.
The project is the one at `default-directory'.  That is its
claude-code-ide session, any instance, or the terminal of one of
`my/project-agents'."
  (let ((claude (my/claude-ide-buffer-name
                 (project-root (project-current t))))
        (terminals (mapcar #'my/project-terminal-name my/project-agents)))
    (seq-find (lambda (buffer)
                (let ((name (buffer-name buffer)))
                  (or (member name terminals)
                      (equal name claude)
                      (string-prefix-p (concat claude ":") name))))
              buffers)))

(defun my/project-reset-layout (root &optional agent)
  "Lay out the project at ROOT again, as `my/project-terminals' does.
The file is `my/project-layout-file''s; the agent AGENT, or the one still
open, used last, or the workspace's chat, or else one asked for and started;
the shell, a new one if it is gone."
  (let* ((default-directory root)
         (file (my/project-layout-file
                (window-buffer)
                ;; Most recent first, as `buffer-list' is
                (seq-filter #'+workspace-contains-buffer-p (buffer-list))
                root))
         (agent (or agent
                    (my/project-agent-buffer (buffer-list))
                    (get-buffer (my/gptel-chat-name))
                    (my/read-project-agent))))
    (my/project-layout file agent)))

(defun my/project-agent-name (buffer)
  "Return the name in `my/project-agents' of the agent in BUFFER."
  (let ((role (my/terminal-role (buffer-name buffer))))
    (if (string-prefix-p "claude-ide" role) "claude" role)))

;; In lisp/agent-tabs.el, loaded after this file
(declare-function my/agent-tabs-window "agent-tabs")

(defun my/project-switch-agent ()
  "Continue the open project with another agent, picked from the others.
For when one runs out of quota: the new agent takes its window, on its own
last session in the project (`my/project-show-agent'), and the old one
stays open, a tab away.  A chat of gptel's leaves it its window too.  With
no agent's window in the frame, the project is laid out again around the
new one."
  (interactive)
  (let* ((root (or (my/workspace-project-root)
                   (when-let* ((project (project-current)))
                     (project-root project))
                   (user-error "No project in this workspace")))
         ;; The selected window comes first: of two agents, the one you are in
         (shown (let ((default-directory root))
                  (my/project-agent-buffer
                   (mapcar #'window-buffer (window-list nil 'never)))))
         (window (if shown (get-buffer-window shown) (my/agent-tabs-window)))
         (current (cond (shown (my/project-agent-name shown))
                        ((and window (equal (buffer-name (window-buffer window))
                                            (my/gptel-chat-name)))
                         "gptel")))
         (agent (my/read-project-agent current)))
    (if (not window)
        (my/project-reset-layout root agent)
      (select-window window)
      ;; Bound here: it is the current buffer's, which the line above changed
      (let ((default-directory root))
        (my/project-show-agent agent)))))

(map! :leader
      :desc "Switch project agent" "o A" #'my/project-switch-agent)

(setq +workspaces-switch-project-function #'my/project-terminals)

(defun my/project-file-and-treemacs (&optional dir)
  "Pick a file in the project at DIR, with treemacs on the left.
`my/project-terminals' without the agent and the shell.  The workspace's
windows stay as they are, so the terminals of a project already open
keep their place; \\[keyboard-quit] in the picker still opens treemacs."
  (let ((default-directory (or dir default-directory)))
    (condition-case nil
        (doom-project-find-file default-directory)
      (quit nil))
    (my/project-show-treemacs)))

(defun my/switch-project-without-terminals ()
  "Switch to a project as \\[projectile-switch-project] does, without terminals.
Doom calls `+workspaces-switch-project-function' from within the switch,
so binding it here is enough."
  (interactive)
  (let ((+workspaces-switch-project-function #'my/project-file-and-treemacs))
    (call-interactively #'projectile-switch-project)))

;; Over projectile's `projectile-test-project'
(map! :after projectile
      :map projectile-command-map
      "P" #'my/switch-project-without-terminals)

;; Doom reuses and renames the current workspace on project switch when it
;; holds no file buffers, which is always true of a fresh `main' because
;; *scratch* never counts. Always open a new workspace so `main' and its
;; *scratch* stay put.
(setq +workspaces-on-switch-project-behavior t)

(defun my/org-layout ()
  "Lay out workspace \"org\": Dired of `org-directory' beside a shell there.
The shell's buffer is \"org :: shell\"."
  (let ((dir (expand-file-name org-directory)))
    (my/layout-beside (dired-noselect dir)
                      (lambda ()
                        (my/ghostel-terminal dir "org :: shell")))))

(defun my/open-org-workspace ()
  "Open workspace \"org\", laid out by `my/org-layout'.
Does nothing if the workspace exists or the directory is missing.  Comes
back to the workspace it started from."
  (let ((origin (+workspace-current-name)))
    (when (and (file-directory-p (expand-file-name org-directory))
               (not (+workspace-exists-p "org")))
      (+workspace-switch "org" t)
      (my/org-layout)
      (+workspace-switch origin))))

;; In lisp/agents.el, loaded after this file but before any frame shows
(declare-function my/agents-show-above "agents")

(defun my/home-layout ()
  "Lay out workspace main: *scratch*, then the ~ terminal on the right.
The agents list goes above the terminal, in the same column.  The
terminal's buffer is \"~ :: shell\"."
  (my/layout-beside (doom-fallback-buffer)
                    (lambda ()
                      (my/ghostel-terminal (expand-file-name "~/") "~ :: shell")
                      ;; The agents list (lisp/agents.el) on top of the column
                      (my/agents-show-above (selected-window)))))

(defun my/show-home-terminal (frame)
  "Lay out FRAME's main workspace with `my/home-layout'.
Only when FRAME shows nothing but the fallback buffer there, so a frame
opened on a file, a later frame (Doom gives those a workspace of their
own), or a layout already arranged is left alone.  Under the same
condition, it also opens `my/open-org-workspace' behind main, so only the
first frame does."
  (when (frame-live-p frame)
    (with-selected-frame frame
      (when (and (bound-and-true-p persp-mode)
                 (equal (+workspace-current-name) +workspaces-main)
                 (one-window-p t)
                 (eq (window-buffer) (doom-fallback-buffer)))
        (my/home-layout)
        (my/open-org-workspace)))))

(defun my/show-home-terminal-soon-h ()
  "Run `my/show-home-terminal' on the selected frame once Emacs is idle."
  ;; Deferred so Doom has put the frame in its workspace and emacsclient has
  ;; shown the files it was given, both of which the check depends on.
  (run-at-time 0 nil #'my/show-home-terminal (selected-frame)))

;; A daemon has no frame at startup; each emacsclient frame comes later.
(add-hook (if (daemonp) 'server-after-make-frame-hook 'window-setup-hook)
          #'my/show-home-terminal-soon-h)

;;; Terminals in the saved session

;; Doom saves the workspaces when Emacs exits, and C-c w l (`doom/load-session')
;; brings them back.  persp-mode would save a terminal as a buffer name and
;; its mode, then bring back an empty buffer with no process, which C-c p p
;; would then take for the open terminal.  A terminal's name says what runs
;; in it (`my/terminal-role'), so it is saved as its name and directory, and
;; opened again from them, running.

(declare-function my/ssh-terminal "remote")

(defun my/terminals-session-save (buffer)
  "Return BUFFER as a record of the saved session, when it is a terminal.
`(my/terminal NAME DIRECTORY)': what `my/terminals-session-load' opens
again.  Not one between stars, a graph (lisp/agent-graph.el): persp-mode
then leaves it out.  On `persp-save-buffer-functions'."
  (when (and (eq (buffer-local-value 'major-mode buffer) 'ghostel-mode)
             (not (string-prefix-p "*" (buffer-name buffer))))
    (list 'my/terminal (buffer-name buffer)
          (buffer-local-value 'default-directory buffer))))

(defun my/terminals-session-load (record)
  "Open the terminal of RECORD from the saved session again; return it.
By its name's role: claude-ide is the project's claude-code-ide session
(`my/project-claude-ide'), an agent of `my/project-agents' starts on its
last session (`my/project-agent-command'), ssh logs in to its host again
(`my/ssh-terminal'), anything else is a shell.  A terminal still open
stays as it is.  Nil for a record that isn't a terminal's, and for a
second Claude of the project, which `claude-code-ide' starts by hand.
On `persp-load-buffer-functions'."
  (pcase record
    (`(my/terminal ,name ,dir)
     (let ((role (my/terminal-role name))
           (default-directory dir)
           (my/terminals--restoring t))
       (cond ((get-buffer name))
             ((equal role "claude-ide")
              (save-window-excursion
                (my/project-claude-ide)
                (get-buffer name)))
             ((and role (string-prefix-p "claude-ide:" role)) nil)
             ((equal role "ssh")
              (save-window-excursion
                (my/ssh-terminal (string-remove-suffix " :: ssh" name))))
             (t
              (save-window-excursion
                (my/ghostel-terminal
                 dir name (and (member role my/project-agents)
                               (my/project-agent-command role dir))))))))))

(after! persp-mode
  (add-hook 'persp-save-buffer-functions #'my/terminals-session-save)
  (add-hook 'persp-load-buffer-functions #'my/terminals-session-load))

;;; Resetting a workspace's layout

;; In lisp/remote.el, loaded after this file
(declare-function my/ssh-layout "remote")
(declare-function my/ssh-workspace-p "remote")

(defun my/workspace-project-root ()
  "Return the root of the current workspace's project, or nil when it has none.
Doom records it when \\[projectile-switch-project] opens the workspace."
  (persp-parameter '+workspace-project (+workspace-current)))

(defun my/workspace-reset-layout ()
  "Lay out the current workspace's windows again, as when it opened.
A project's gets its file, agent, shell and treemacs back
(`my/project-reset-layout'); main, org and an ssh host's theirs
(`my/home-layout', `my/org-layout', `my/ssh-layout').  The other windows
close, but their buffers stay open, and a terminal that is gone starts
again.  \\[winner-undo] brings the previous layout back."
  (interactive)
  (let ((workspace (+workspace-current-name))
        (root (my/workspace-project-root)))
    (cond (root (my/project-reset-layout root))
          ((equal workspace +workspaces-main) (my/home-layout))
          ((equal workspace "org") (my/org-layout))
          ((my/ssh-workspace-p workspace (buffer-list)) (my/ssh-layout workspace))
          (t (user-error "No layout to reset in workspace %s" workspace)))))

(map! :leader
      :desc "Reset workspace layout" "w R" #'my/workspace-reset-layout)
