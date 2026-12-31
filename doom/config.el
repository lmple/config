;;; $DOOMDIR/config.el -*- lexical-binding: t; -*-

;; The repo's own themes: theme/build.py writes one per palette in
;; theme/palettes to themes/<name>-theme.el, and theme/theme (or this
;; machine's theme/theme.local) names the active one. Each also sets the ansi-color-* faces that ghostel's terminals
;; inherit, so they match Ghostty.
(defun my/active-theme ()
  "This machine's theme, as a symbol: the one uncommented line of
theme/theme.local, or of the committed theme/theme without one.
Read from the repo that this config directory links into."
  (let* ((dir (expand-file-name "../theme/" (file-truename doom-user-dir)))
         (local (expand-file-name "theme.local" dir))
         (file (if (file-exists-p local) local (expand-file-name "theme" dir))))
    (with-temp-buffer
      (insert-file-contents file)
      (goto-char (point-min))
      (unless (re-search-forward "^\\([a-z][a-z0-9-]*\\)[ \t]*$" nil t)
        (error "%s names no theme" file))
      (intern (match-string 1)))))

;; Doom loads the theme while the daemon makes a frame, and an error there
;; deletes the frame: a missing theme (pulled without `doom sync', or Emacs
;; upgraded since) left a blank frame that closed at once. The themes are
;; built on doom-themes, so without it, or without the file theme/theme
;; names, Emacs falls back to the built-in modus-vivendi.
(setq doom-theme
      (condition-case-unless-debug err
          (let ((theme (my/active-theme)))
            (unless (locate-library "doom-themes")
              (error "doom-themes isn't installed, run `doom sync'"))
            (unless (file-exists-p (expand-file-name (format "themes/%s-theme.el" theme)
                                                     doom-user-dir))
              (error "No themes/%s-theme.el, run theme/build.py" theme))
            theme)
        (error (display-warning 'my/config
                                (format "%s; using modus-vivendi" (error-message-string err))
                                :error)
               'modus-vivendi)))

(setq display-line-numbers-type t)
(setq font-lock-maximum-decoration t)
(setq org-directory "~/org/")

;; WSL2 (docs/setup.org, "WSL2"): links open in Windows' browser, through wslu's
;; wslview, as the shell's do (zshrc's BROWSER)
(when (and (file-readable-p "/proc/sys/kernel/osrelease")
           (string-match-p "[Mm]icrosoft"
                           (with-temp-buffer
                             (insert-file-contents "/proc/sys/kernel/osrelease")
                             (buffer-string)))
           (executable-find "wslview"))
  (setq browse-url-browser-function #'browse-url-generic
        browse-url-generic-program "wslview"))

;; Ctrl+click → go to definition
(global-set-key [C-down-mouse-1] #'ignore)
(global-set-key [C-mouse-1] (lambda (event)
                              (interactive "e")
                              (goto-char (posn-point (event-start event)))
                              (xref-find-definitions
                               (xref-backend-identifier-at-point
                                (xref-find-backend)))))

;; Disable vc for security reasons
;; provide the name of the branch without vc
(setq vc-handled-backends nil)
(defun my/git-branch ()
  (when-let* ((root (locate-dominating-file default-directory ".git"))
              (git (expand-file-name ".git" root)))
    (with-temp-buffer
      ;; A worktree's .git is a file saying where its own HEAD is
      (when (file-regular-p git)
        (insert-file-contents git)
        (when (looking-at "gitdir: \\(.+\\)")
          (setq git (expand-file-name (match-string 1) root)))
        (erase-buffer))
      (let ((head (expand-file-name "HEAD" git)))
        (when (file-readable-p head)
          (insert-file-contents head)
          (when (looking-at "ref: refs/heads/\\(.+\\)")
            (match-string 1)))))))

(add-to-list 'global-mode-string
             '(:eval (when-let ((b (my/git-branch)))
                       (propertize (format "  %s" b) 'face 'success))))

;; Doom only reverts buffers on buffer/window/frame switch, so a file changed
;; by an external tool (Claude Code, git) stays stale while it is on screen.
;; File notifications (inotify) make the global mode cheap: no polling.
;; `after!' because Doom's own autorevert :config sets use-notify to nil when
;; the package loads, which would override a plain setq here.
(after! autorevert
  (setq auto-revert-use-notify t
        auto-revert-avoid-polling t))
(global-auto-revert-mode +1)

;; The left column's width, the agents list's below treemacs too. Narrower
;; cuts the end of Claude's quota line there (lisp/agent-quota.el). Set
;; before treemacs loads: the agents list can open first.
(setq treemacs-width 33)

;; Treemacs moves to the file being edited. `after!' so this runs after Doom's
;; own treemacs setup.
(after! treemacs
  (treemacs-follow-mode +1))

;; C-x o (ace-window here) reaches treemacs as it does the other windows.
;; Two things kept it out: the no-other-window mark treemacs puts on its
;; window, and treemacs-mode in ace-window's ignored buffers, which treemacs
;; adds once both are loaded. This runs after that: hooks for a feature run
;; in the order they were added, and this one is added only after treemacs
;; and ace-window have both loaded.
(after! (treemacs ace-window)
  (setq treemacs-is-never-other-window nil
        aw-ignored-buffers (delq 'treemacs-mode aw-ignored-buffers)))

;; C-x o's letters in small frames over each window (posframe, which Doom
;; already installs), not in an overlay on the window's first character: the
;; agents list and a working agent's terminal redraw their text every few
;; seconds, and the letter went with it.
(after! ace-window
  (require 'ace-window-posframe)
  (ace-window-posframe-mode +1))

(defun my/treemacs-focus-or-toggle ()
  "Go to treemacs if it is open, close it if already there, else open it.
Doom's `+treemacs/toggle' closes a visible treemacs even from a file,
so reaching an open one took a close and a reopen."
  (interactive)
  (require 'treemacs)
  (let ((window (treemacs-get-local-window)))
    (cond ((and window (eq window (selected-window)))
           (delete-window window))
          (window (select-window window))
          (t (+treemacs/toggle)))))

(map! :leader
      :desc "Project sidebar" "o p" #'my/treemacs-focus-or-toggle)

(defmacro my/load! (file)
  "`load!' FILE, turning an error into a warning so the next files still load.
One broken file used to stop the rest of this config, the machine's
extra_config.el included.  Under --debug-init the debugger still opens on
the error, with its backtrace, before the warning.  A macro, so `load!'
still resolves FILE against this file's directory."
  `(condition-case-unless-debug err
       (load! ,file)
     (error (display-warning 'my/config
                             (format "%s failed to load: %s"
                                     ,file (error-message-string err))
                             :error))))

;; The font and the look around the colours (lisp/ui.el)
(my/load! "lisp/ui")
(my/load! "lisp/alerts")
(my/load! "lisp/terminals")
;; The agents share a window, a tab each (after lisp/terminals, whose names
;; tell them)
(my/load! "lisp/agent-tabs")
(my/load! "lisp/agents")
(my/load! "lisp/agent-helpers")
;; After those three, which it builds on
(my/load! "lisp/worktrees")
;; Agents open files in the workspace they belong to (after lisp/worktrees)
(my/load! "lisp/open-file")
;; z in the agents list: an agent's session as a graph (after lisp/open-file)
(my/load! "lisp/agent-graph")
;; After lisp/agents, whose list it heads
(my/load! "lisp/agent-quota")
(my/load! "lisp/agent-review")
;; Forge's pull requests and issues, with gh's login (README, "Pull requests")
(my/load! "lisp/forge-gh")
;; C-c o m: the project's architecture map (README, "Project docs and map")
(my/load! "lisp/project-map")
(my/load! "lisp/remote")
(my/load! "lisp/documents")
;; Before lisp/llm-tools, whose tools ask it what is secret. If it fails,
;; the warning says so: Emacs then no longer refuses plaintext in
;; ~/org/secrets, and gptel's tools and requests to another backend fail.
(my/load! "lisp/secrets")
;; The second brain: org-roam, daily notes, capture and the agenda. After
;; lisp/secrets, which tells it what org-roam must never index
(my/load! "lisp/notes")
(my/load! "lisp/lang-python")
(my/load! "lisp/lang-js")
(my/load! "lisp/lang-lua")
(my/load! "lisp/llm")
(my/load! "lisp/llm-tools")
;; gptel's chats in the agents list (after lisp/agents)
(my/load! "lisp/llm-chats")
;; Memory across chats and searching the notes by meaning (after
;; lisp/llm-tools, whose gptel tool list and secrets checks they use)
(my/load! "lisp/llm-memory")
(my/load! "lisp/notes-search")
;; gptel writing to the second brain (after lisp/llm-tools, for the same
;; reasons, and lisp/notes)
(my/load! "lisp/notes-tools")
;; The running Emacs as tools for gptel, pi and Claude Code (after
;; lisp/llm-tools, whose gptel tool list it extends)
(my/load! "lisp/emacs-tools")
(my/load! "lisp/lang-lean")
(my/load! "lisp/lang-quint")

;;; Local extra config
(let ((extra (expand-file-name "extra_config.el" doom-user-dir)))
  (when (file-exists-p extra)
    (my/load! extra)))
