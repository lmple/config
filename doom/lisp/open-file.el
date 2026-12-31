;;; lisp/open-file.el -*- lexical-binding: t; -*-

;; An agent opens a file for you to read: a spec, a picture, a PDF.  Its MCP
;; tool `open_file' (lisp/emacs-tools.el serves it) rather than `emacsclient
;; FILE', which opens it wherever you are, often over the agent itself.
;;
;; The file goes to one workspace, its project's, and there over the code.
;; When that workspace isn't on screen the file waits in it: showing it would
;; take you away from what you do, and opening it here would add it to this
;; workspace.
;;
;; What you open from treemacs goes over the code too.

(require 'seq)

(defvar +workspaces-main)
(declare-function +workspace-current-name "autoload/workspaces")
(declare-function +workspace-exists-p "autoload/workspaces")
(declare-function +workspace-get "autoload/workspaces")
(declare-function persp-add-buffer "persp-mode")
(declare-function persp-parameter "persp-mode")
(declare-function set-persp-parameter "persp-mode")
;; Loaded before this file
(declare-function my/worktree-name "terminals")
(declare-function my/agent-buffer-p "agent-tabs")
(declare-function my/agents--project "agents")
(declare-function my/agents--root "agents")
(declare-function my/agent-helpers--target-buffer "agent-helpers")
(declare-function my/worktrees--target "worktrees")
;; After it, before any agent calls
(declare-function my/agent-graph-p "agent-graph")
(defvar my/gptel-tool-denied-regexp)
(defvar treemacs-default-visit-action)
(declare-function treemacs-current-button "treemacs-core-utils")
(declare-function treemacs--nearest-path "treemacs-core-utils")
(declare-function treemacs-define-doubleclick-action "treemacs-mouse-interface")
(declare-function treemacs-visit-node-in-most-recently-used-window
                  "treemacs-interface")
(declare-function my/secrets-file-p "secrets")

(defconst my/open-file-max-bytes (* 100 1024 1024)
  "The largest file an agent can open: Emacs stops while it reads one.")

;;; What, and where

(defun my/open-file--agent (caller)
  "Return the terminal of the agent CALLER, or nil.
CALLER is as agents/emacs-mcp.sh names it, empty outside Emacs."
  (unless (member caller '(nil ""))
    (my/agent-helpers--target-buffer (my/worktrees--target caller))))

(defun my/open-file--check (file)
  "Signal an error unless an agent may open FILE, an absolute local path.
Opening an encrypted file decrypts it, for every tool that reads buffers."
  (let ((true (file-truename file)))
    (cond ((or (my/secrets-file-p true)
               (string-match-p my/gptel-tool-denied-regexp true))
           (error "%s is for the user and the local model only" file))
          ((not (file-readable-p true))
           (error "No file %s, or it can't be read" file))
          ((> (file-attribute-size (file-attributes true)) my/open-file-max-bytes)
           (error "%s is too large for Emacs" file)))))

(defun my/open-file--path (path agent)
  "Return PATH, as the agent in buffer AGENT gives it, as an absolute path.
Signal an error when it can't be opened."
  (cond ((string-empty-p path) (error "Which file?"))
        ;; Before expanding: TRAMP connects to expand a remote path
        ((file-remote-p path) (error "Remote files are off limits: %s" path))
        ((not (or agent (file-name-absolute-p path)))
         (error "Give the absolute path of %s" path)))
  (let ((file (expand-file-name
               path (and agent (buffer-local-value 'default-directory agent)))))
    (my/open-file--check file)
    file))

(defun my/open-file--line (line)
  "Return LINE, a string from an agent, as a number, or nil for none."
  (cond ((member line '(nil "")) nil)
        ((string-match-p "\\`[1-9][0-9]*\\'" line) (string-to-number line))
        (t (error "Not a line number: %s" line))))

(defun my/open-file--project (file)
  "Return the name of the project FILE is in, a workspace's name, or nil."
  (when-let* ((root (my/agents--root (file-name-directory file))))
    (or (my/worktree-name root)
        (file-name-nondirectory (directory-file-name root)))))

(defun my/open-file--workspace (file agent)
  "Return the name of the workspace FILE belongs to.
Its project's; when that one isn't open, that of the agent in buffer AGENT."
  (or (seq-find (lambda (name) (and name (+workspace-exists-p name)))
                (list (my/open-file--project file)
                      (and agent (my/agents--project agent))))
      +workspaces-main))

(defun my/open-file--frame (workspace)
  "Return a frame that shows WORKSPACE, or nil."
  (seq-find (lambda (frame)
              (and (eq (frame-visible-p frame) t)
                   (with-selected-frame frame
                     (equal (+workspace-current-name) workspace))))
            ;; The one you are in first
            (cons (selected-frame) (frame-list))))

;;; Showing it

(defun my/open-file--buffer (file)
  "Return a buffer of FILE as it is on disk now, without asking anything.
Changes you haven't saved stay."
  (if-let* ((buffer (find-buffer-visiting file)))
      (with-current-buffer buffer
        (unless (or (buffer-modified-p) (verify-visited-file-modtime buffer))
          (revert-buffer t t))
        buffer)
    (let ((large-file-warning-threshold nil)
          ;; The agent chose the file: only what is safe in it applies
          (enable-local-variables :safe))
      (find-file-noselect file t))))

(defconst my/open-file--shell-modes
  '(ghostel-mode comint-mode eshell-mode term-mode)
  "The modes of agents and shells, which no file goes over.")

(defun my/open-file--shell-p (buffer)
  "Non-nil if BUFFER holds an agent, gptel's chats included, or a shell.
Not an agent's graph, a terminal too: covered, it is still a tab away."
  (and (not (my/agent-graph-p buffer))
       (or (my/agent-buffer-p buffer)
           (with-current-buffer buffer
             (apply #'derived-mode-p my/open-file--shell-modes)))))

(defun my/open-file--editable-p (buffer)
  "Non-nil if you press keys in BUFFER that a file would take as text.
Not a picture: `image-mode' protects its text, but leaves the buffer
itself writable.  An agent's graph, read-only as it is, has its own keys."
  (with-current-buffer buffer
    (or (my/agent-graph-p buffer)
        (not (or buffer-read-only (derived-mode-p 'image-mode))))))

(defun my/open-file--usable-p (window arriving)
  "Non-nil if a file can go in WINDOW.
Not over an agent or a shell, nor in a dedicated or side window.  Nor in
the window you are in while you can type there, as what you type would land
in the file, unless you are just ARRIVING."
  (let ((buffer (window-buffer window)))
    (not (or (window-dedicated-p window)
             (window-parameter window 'window-side)
             (my/open-file--shell-p buffer)
             (and (not arriving)
                  (eq window (selected-window))
                  (my/open-file--editable-p buffer))))))

(defun my/open-file--split ()
  "Return a new window on the left of the largest one that can be split."
  (let ((windows (seq-remove (lambda (window) (window-parameter window 'window-side))
                             (window-list nil 'never))))
    (split-window (car (seq-sort-by (lambda (window)
                                      (* (window-total-width window)
                                         (window-total-height window)))
                                    #'> windows))
                  nil 'left)))

(defun my/open-file--window (buffer arriving)
  "Return the window of the selected frame to show BUFFER in.
BUFFER is nil for a file not open yet.  The one it is in, else over a file,
else over anything but what `my/open-file--usable-p' refuses, given
ARRIVING, else a new one.  The window you are in comes last of those,
unless you are ARRIVING."
  (let* ((windows (seq-filter (lambda (window)
                                (my/open-file--usable-p window arriving))
                              (window-list nil 'never)))
         (others (if arriving windows (remq (selected-window) windows))))
    (or (and buffer (get-buffer-window buffer))
        (seq-find (lambda (window) (buffer-file-name (window-buffer window))) others)
        (car others)
        (car windows)
        (my/open-file--split))))

(defun my/open-file--show (file line workspace &optional arriving)
  "Show FILE, at LINE if not nil, in WORKSPACE, if it is on screen.
The selected window stays selected.  ARRIVING when you have just come there."
  (when-let* ((frame (my/open-file--frame workspace)))
    (with-selected-frame frame
      (let* ((buffer (my/open-file--buffer file))
             (window (my/open-file--window buffer arriving)))
        (persp-add-buffer buffer (+workspace-get workspace) nil nil)
        (unless (eq (window-buffer window) buffer)
          (set-window-buffer window buffer))
        (when line
          (with-selected-window window
            (goto-char (point-min))
            (forward-line (1- line))
            (recenter)))))))

;;; Waiting in a workspace

(defun my/open-file--wait (file line workspace)
  "Keep FILE and LINE for when you go to WORKSPACE."
  (let* ((workspace (+workspace-get workspace))
         (pending (persp-parameter 'my/open-file-pending workspace)))
    (set-persp-parameter 'my/open-file-pending
                         (append (assoc-delete-all file (copy-sequence pending))
                                 (list (cons file line)))
                         workspace)))

(defun my/open-file--show-pending (name)
  "Show the files that wait in workspace NAME, the last one on top.
They wait on if you have left it since."
  (when (equal name (+workspace-current-name))
    (let* ((workspace (+workspace-get name))
           (pending (persp-parameter 'my/open-file-pending workspace)))
      (set-persp-parameter 'my/open-file-pending nil workspace)
      (pcase-dolist (`(,file . ,line) pending)
        (when (file-readable-p file)
          (my/open-file--show file line name t))))))

(defun my/open-file--arrive-h (&rest _)
  "Show what waits in the workspace you come to.
On `persp-activated-functions', which run before its windows are back, and
before a new worktree's are laid out (lisp/worktrees.el): hence the delay."
  (let ((name (+workspace-current-name)))
    (when (persp-parameter 'my/open-file-pending (+workspace-get name t))
      (run-at-time 0.2 nil #'my/open-file--show-pending name))))

(with-eval-after-load 'persp-mode
  (add-hook 'persp-activated-functions #'my/open-file--arrive-h))

;;; From treemacs

(defun my/open-file-from-treemacs (&optional arg)
  "Open the file or tag on treemacs' line over the code, and go there.
In `my/open-file--window''s window: treemacs' own choices are the next one,
its agents list here, or the one you were in last, often an agent's.  ARG
is as for treemacs' commands: \\[universal-argument] stays in treemacs."
  (interactive "P")
  (let* ((tree (selected-window))
         (button (treemacs-current-button))
         (path (and button (treemacs--nearest-path button))))
    ;; The one you were in last, from now on
    (select-window (my/open-file--window (and path (get-file-buffer path)) nil))
    (select-window tree)
    (treemacs-visit-node-in-most-recently-used-window arg)))

(with-eval-after-load 'treemacs
  ;; RET
  (setq treemacs-default-visit-action #'my/open-file-from-treemacs)
  (dolist (state '(file-node-open file-node-closed tag-node))
    (treemacs-define-doubleclick-action state #'my/open-file-from-treemacs)))

;;; The tool

(defun my/open-file (path &optional line caller)
  "Open the file at PATH in the user's Emacs, for them to read.
It shows over their code in the workspace of its project, and nowhere
else; their cursor stays where it is.

MCP Parameters:
  path - the file, absolute or relative to your folder
  line - line number to go to
  caller - filled in for you, leave it out"
  (let* ((agent (my/open-file--agent caller))
         (file (my/open-file--path path agent))
         (line (my/open-file--line line))
         (workspace (my/open-file--workspace file agent)))
    (if (not (my/open-file--frame workspace))
        (progn
          (my/open-file--wait file line workspace)
          (message "%s waits in workspace %s" (file-name-nondirectory file) workspace)
          (format "Not on screen now: it shows when the user goes to workspace %s"
                  workspace))
      ;; After the answer: a mode may ask the user something as it starts
      (run-at-time 0 nil #'my/open-file--show file line workspace)
      (format "Opened in workspace %s" workspace))))

(defconst my/open-file-mcp-tools
  '(("open_file" my/open-file
     "Open a file in the user's Emacs for them to read: text, code, Markdown, Org, pictures, PDF. It goes to the workspace of its project, over the code, without moving their cursor. Use it instead of xdg-open or emacsclient."))
  "The tools for MCP clients: name, function, description.
lisp/emacs-tools.el serves them.  Not gptel's: it has no folder.")
