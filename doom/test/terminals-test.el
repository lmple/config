;;; terminals-test.el --- tests for doom/lisp/terminals.el -*- lexical-binding: t; -*-

;; Run (no Doom, no daemon, no ghostel):
;;   emacs -Q --batch -l doom/test/terminals-test.el -f ert-run-tests-batch-and-exit
;; Covers how a new terminal is named after its workspace; Doom's workspaces
;; are stubbed.

(require 'ert)
(require 'cl-lib)
(require 'project)

(defconst my/test-dir (file-name-directory (or load-file-name buffer-file-name)))

;; Doom's macros, reduced to what terminals.el uses at load time
(defmacro after! (feature &rest body) `(with-eval-after-load ',feature ,@body))
(defmacro map! (&rest _) nil)
(defmacro use-package! (&rest _) nil)
;; Doom's, which the tests about workspaces stub again
(defun +workspaces-add-current-buffer-h () nil)
;; From gptel, and lisp/llm-chats.el
(defvar gptel-display-buffer-action)
(defun my/gptel-chat-name () "proj :: gptel")
;; Doom's own value, before terminals.el adds to it
(defvar doom-real-buffer-modes '(dired-mode comint-mode term-mode shell-mode eshell-mode))
(load (expand-file-name "../lisp/terminals.el" my/test-dir) nil t)
(load (expand-file-name "../lisp/remote.el" my/test-dir) nil t)
(load (expand-file-name "../lisp/agent-tabs.el" my/test-dir) nil t)
;; From Doom and org, bound in the tests
(defvar +workspaces-main)
(defvar org-directory)
;; From Doom's command line, for cli.el
(defvar doom-env-deny)

(defmacro my/test-in-workspace (workspace directory &rest body)
  "Run BODY in Doom workspace WORKSPACE, from DIRECTORY."
  (declare (indent 2))
  `(let ((default-directory ,directory))
     (cl-letf (((symbol-function '+workspace-current-name)
                (lambda () ,workspace)))
       ,@body)))

(defmacro my/test-with-project (var &rest body)
  "Run BODY with VAR bound to a new project's root, a git repository.
project.el remembers it in a list of its own, not in the user's."
  (declare (indent 1))
  `(let* ((,var (file-name-as-directory (make-temp-file "myproj" t)))
          (project-list-file (make-temp-name (expand-file-name "projects" ,var)))
          (project--list 'unset))
     (unwind-protect
         (progn (make-directory (expand-file-name ".git" ,var))
                ,@body)
       (delete-directory ,var t))))

(ert-deftest my/terminals-are-real-buffers ()
  "Doom adds only real buffers to a workspace, and kills them with it."
  (should (memq 'ghostel-mode doom-real-buffer-modes)))

(ert-deftest my/workspace-terminal-name-outside-a-project ()
  "A workspace with no project of its own names the terminal after itself."
  (let ((dir (file-name-as-directory (make-temp-file "plain" t))))
    (unwind-protect
        (my/test-in-workspace "main" dir
          (should (equal (my/workspace-terminal-name "term-1") "main :: term-1")))
      (delete-directory dir t))))

(ert-deftest my/workspace-terminal-name-in-its-project ()
  "In a project's workspace, the name is the project's, as C-c o T's."
  (my/test-with-project root
    (let ((project (file-name-nondirectory (directory-file-name root))))
      (my/test-in-workspace project (expand-file-name "sub/" root)
        (should (equal (my/workspace-terminal-name "term-1")
                       (my/project-terminal-name "term-1")))
        (should (equal (my/workspace-terminal-name "term-1")
                       (format "%s :: term-1" project)))))))

(ert-deftest my/workspace-terminal-name-follows-the-workspace ()
  "A project's file opened from another workspace gives that workspace's."
  (my/test-with-project root
    (my/test-in-workspace "main" root
      (should (equal (my/workspace-terminal-name "term-1") "main :: term-1")))))

(ert-deftest my/worktree-names-say-their-repository ()
  "Everywhere a project's name goes: \"web-ui\" may be any project's."
  (should (equal (my/worktree-name "/src/app.worktrees/web-ui/") "app/web-ui"))
  (should (equal (my/worktree-name "/src/app.worktrees/web-ui") "app/web-ui"))
  (should-not (my/worktree-name "/src/app/"))
  (should-not (my/worktree-name "/src/app.worktrees/web-ui/lib/"))
  (should (equal (project-name '(transient . "/src/app.worktrees/web-ui/")) "app/web-ui"))
  (should (equal (project-name '(transient . "/src/app/")) "app"))
  (should (equal (my/claude-ide-buffer-name "/src/app.worktrees/web-ui/")
                 "app/web-ui :: claude-ide"))
  (should (equal (my/claude-ide-buffer-name "/src/app/" "two") "app :: claude-ide:two")))

(ert-deftest my/free-terminal-name-skips-taken ()
  "An open buffer's name is not taken again."
  (let ((name (lambda (name) (concat "ws :: " name)))
        (buffer (get-buffer-create "ws :: term-1")))
    (unwind-protect
        (progn
          (should (equal (my/free-terminal-name name) "ws :: term-2"))
          (kill-buffer buffer)
          (should (equal (my/free-terminal-name name) "ws :: term-1")))
      (when (buffer-live-p buffer) (kill-buffer buffer)))))

(ert-deftest my/ghostel-new-opens-a-workspace-terminal ()
  "ghostel-new starts here, a terminal named after the current workspace."
  (let ((dir (file-name-as-directory (make-temp-file "plain" t)))
        (taken (get-buffer-create "org :: term-1"))
        opened)
    (unwind-protect
        (my/test-in-workspace "org" dir
          (cl-letf (((symbol-function 'my/ghostel-terminal)
                     (lambda (&rest args) (setq opened args) 'terminal))
                    ;; ghostel isn't loaded: only the advice runs
                    ((symbol-function 'ghostel-new) #'ignore))
            (advice-add 'ghostel-new :override #'my/workspace-ghostel-new)
            (should (eq (ghostel-new) 'terminal))
            (should (equal opened (list dir "org :: term-2")))))
      (kill-buffer taken)
      (delete-directory dir t))))

(ert-deftest my/ghostel-terminal-passes-its-buffer-and-command ()
  "zshrc types COMMAND in; agent-helper finds its agent by the buffer."
  (let (environment name)
    (cl-letf (((symbol-function 'ghostel)
               (lambda ()
                 (setq environment ghostel-environment
                       name ghostel-buffer-name)
                 'terminal)))
      (should (eq (my/ghostel-terminal "/tmp/" "p :: pi" "pi") 'terminal))
      (should (equal name "p :: pi"))
      (should (member "MY_TERMINAL_BUFFER=p :: pi" environment))
      (should (member "MY_TERMINAL_RUN=pi" environment))
      (my/ghostel-terminal "/tmp/" "p :: shell")
      (should-not (seq-some (lambda (var) (string-prefix-p "MY_TERMINAL_RUN=" var))
                            environment)))))

;;; The agents offered

(ert-deftest my/available-project-agents-need-a-login ()
  "pi is offered with a cloud provider, codex with a login, the others always."
  (let ((my/project-agents '("claude" "pi-local" "pi" "codex")))
    (cl-letf (((symbol-function 'my/pi-cloud-p) (lambda () nil))
              ((symbol-function 'my/codex-login-p) (lambda () nil)))
      (should (equal (my/available-project-agents) '("claude" "pi-local"))))
    (cl-letf (((symbol-function 'my/pi-cloud-p) (lambda () t))
              ((symbol-function 'my/codex-login-p) (lambda () t)))
      (should (equal (my/available-project-agents) my/project-agents)))))

(ert-deftest my/codex-login-is-its-auth-file ()
  (let* ((dir (make-temp-file "codex" t))
         (my/codex-auth-file (expand-file-name "auth.json" dir)))
    (unwind-protect
        (progn
          (should-not (my/codex-login-p))
          (write-region "{}" nil my/codex-auth-file nil 'silent)
          (should (my/codex-login-p)))
      (delete-directory dir t))))

;;; terminals-test.el ends here

;;; Resetting a workspace's layout (C-c w R)

(defun my/test-windows ()
  "The buffers' names of the selected frame's windows, in tree order."
  (mapcar (lambda (window) (buffer-name (window-buffer window)))
          (window-list nil 'never (frame-first-window))))

(defmacro my/test-with-layout (&rest body)
  "Run BODY in one window on *scratch*, terminals and treemacs stubbed.
`opened' collects (BUFFER COMMAND) of each terminal shown,
`treemacs' turns non-nil once treemacs and the agents list are shown.
Buffers BODY creates are killed after it."
  (declare (indent 0))
  `(let ((opened nil)
         (treemacs nil)
         (before (buffer-list))
         (+workspaces-main "main")
         (my/project-agents '("claude" "pi-local" "pi")))
     (cl-letf (((symbol-function 'my/ghostel-terminal)
                (lambda (_dir buffer &optional command)
                  (push (list buffer command) opened)
                  (switch-to-buffer (get-buffer-create buffer) nil t)))
               ((symbol-function 'my/project-show-treemacs)
                (lambda () (setq treemacs t)))
               ((symbol-function '+workspace-contains-buffer-p)
                (lambda (buffer) (not (memq buffer before))))
               ((symbol-function 'doom-fallback-buffer)
                (lambda () (get-buffer-create "*scratch*")))
               ((symbol-function 'my/agents-show-above)
                (lambda (window)
                  (let ((agents (split-window window nil 'above)))
                    (set-window-buffer agents (get-buffer-create "*agents*"))
                    agents))))
       (unwind-protect
           (progn
             (switch-to-buffer "*scratch*")
             (delete-other-windows)
             ,@body)
         (delete-other-windows)
         (switch-to-buffer "*scratch*")
         (dolist (buffer (buffer-list))
           (unless (memq buffer before)
             (with-current-buffer buffer (set-buffer-modified-p nil))
             (kill-buffer buffer)))))))

(defun my/test-mess-up (&rest buffers)
  "Show each of BUFFERS in a window of its own, the last one selected."
  (switch-to-buffer (car buffers))
  (dolist (buffer (cdr buffers))
    (select-window (split-window-below))
    (switch-to-buffer buffer)))

(defun my/test-project-layout-p (file agent shell)
  "Non-nil when the windows are FILE, AGENT above SHELL to its right, FILE selected."
  (let ((file-window (selected-window)))
    (and (equal (my/test-windows) (list file agent shell))
         (equal (buffer-name (window-buffer file-window)) file)
         (equal (buffer-name (window-buffer (window-in-direction 'right file-window)))
                agent)
         (equal (buffer-name
                 (window-buffer (window-in-direction
                                 'below (window-in-direction 'right file-window))))
                shell))))

(ert-deftest my/project-layout-file-picks ()
  "The selected window's file first, then the most recent file, then Dired."
  (my/test-with-project root
    (my/test-with-layout
      (let ((a (find-file-noselect (expand-file-name "a.txt" root)))
            (b (find-file-noselect (expand-file-name "b.txt" root)))
            (other (get-buffer-create "other")))
        (should (eq (my/project-layout-file b (list other a b) root) b))
        (should (eq (my/project-layout-file other (list other a b) root) a))
        (let ((dired (my/project-layout-file other (list other) root)))
          (should (eq (buffer-local-value 'major-mode dired) 'dired-mode))
          (should (file-equal-p (buffer-local-value 'default-directory dired) root)))))))

(ert-deftest my/project-agent-buffer-finds-the-agent ()
  "Claude's session or an agent's terminal of this project, none other."
  (my/test-with-project root
    (my/test-with-layout
      (let* ((default-directory root)
             (project (file-name-nondirectory (directory-file-name root)))
             (shell (get-buffer-create (format "%s :: shell" project)))
             (elsewhere (get-buffer-create "elsewhere :: pi-local"))
             (pi (get-buffer-create (format "%s :: pi-local" project)))
             (claude (get-buffer-create (format "%s :: claude-ide:review" project))))
        (should-not (my/project-agent-buffer (list shell elsewhere)))
        (should (eq (my/project-agent-buffer (list shell pi claude)) pi))
        (should (eq (my/project-agent-buffer (list claude pi)) claude))))))

(ert-deftest my/workspace-reset-layout-project ()
  "A project's file, agent and shell come back; extra windows close, buffers stay."
  (my/test-with-project root
    (my/test-with-layout
      (let* ((project (file-name-nondirectory (directory-file-name root)))
             (file (find-file-noselect (expand-file-name "a.txt" root)))
             (agent (get-buffer-create (format "%s :: pi-local" project)))
             (extra (get-buffer-create "extra")))
        (cl-letf (((symbol-function 'my/workspace-project-root) (lambda () root))
                  ((symbol-function 'my/read-project-agent)
                   (lambda () (error "Asked for an agent while one runs"))))
          (my/test-in-workspace project "/"
            (my/test-mess-up file agent extra)
            (my/workspace-reset-layout)
            (should (my/test-project-layout-p
                     "a.txt" (buffer-name agent) (format "%s :: shell" project)))
            (should treemacs)
            (should (buffer-live-p extra))
            (should (equal (car opened)
                           (list (format "%s :: shell" project) nil)))))))))

(ert-deftest my/project-layout-gives-the-file-its-share ()
  "The file is wider than the agent, and stays so once treemacs opens."
  (my/test-with-project root
    (my/test-with-layout
      (cl-letf (((symbol-function 'my/project-show-treemacs)
                 (lambda ()
                   (display-buffer-in-side-window
                    (get-buffer-create "tree")
                    '((side . left) (window-width . 20))))))
        (let ((default-directory root))
          (my/project-layout (find-file-noselect (expand-file-name "a.txt" root))
                             (get-buffer-create "agent")))
        (let* ((file (window-total-width (get-buffer-window "a.txt")))
               (agent (window-total-width (get-buffer-window "agent")))
               (share (/ (float file) (+ file agent))))
          (should (= (window-total-width (get-buffer-window "tree")) 20))
          (should (< (abs (- share my/project-file-share)) 0.03)))))))

(ert-deftest my/workspace-reset-layout-project-asks-for-a-gone-agent ()
  "With no agent left, the reset asks for one and starts it; no file gives Dired."
  (my/test-with-project root
    (my/test-with-layout
      (let ((project (file-name-nondirectory (directory-file-name root)))
            (asked nil))
        (cl-letf (((symbol-function 'my/workspace-project-root) (lambda () root))
                  ((symbol-function 'my/read-project-agent)
                   (lambda () (setq asked t) "pi-local")))
          (my/test-in-workspace project "/"
            (my/workspace-reset-layout)
            (should asked)
            (should (eq (buffer-local-value 'major-mode (window-buffer)) 'dired-mode))
            (should (equal (cdr (my/test-windows))
                           (list (format "%s :: pi-local" project)
                                 (format "%s :: shell" project))))
            ;; On its last session, as C-c p p starts it
            (should (equal (nth 1 (assoc (format "%s :: pi-local" project) opened))
                           "pi-local --continue"))))))))

(ert-deftest my/project-terminals-lays-out-as-the-reset ()
  "C-c p p and C-c w R lay out a project's windows the same way."
  (my/test-with-project root
    (my/test-with-layout
      (let ((project (file-name-nondirectory (directory-file-name root)))
            (file (expand-file-name "a.txt" root)))
        (cl-letf (((symbol-function 'doom-project-find-file)
                   (lambda (_dir) (find-file file)))
                  ((symbol-function 'my/read-project-agent) (lambda () "pi-local"))
                  ((symbol-function 'my/workspace-project-root) (lambda () root)))
          (my/test-in-workspace project root
            (my/project-terminals)
            (let ((created (my/test-windows)))
              (should (my/test-project-layout-p
                       "a.txt" (format "%s :: pi-local" project)
                       (format "%s :: shell" project)))
              (my/test-mess-up (get-buffer "a.txt") (get-buffer "*scratch*"))
              (select-window (frame-first-window))
              (my/workspace-reset-layout)
              (should (equal (my/test-windows) created)))))))))

(ert-deftest my/workspace-reset-layout-main ()
  "main gets *scratch* back, beside the agents list above the ~ shell."
  (my/test-with-layout
    (cl-letf (((symbol-function 'my/workspace-project-root) #'ignore))
      (my/test-in-workspace "main" "/"
        (my/test-mess-up (get-buffer-create "extra") (get-buffer-create "more"))
        (my/workspace-reset-layout)
        (should (equal (my/test-windows) '("*scratch*" "*agents*" "~ :: shell")))
        (should (equal (buffer-name (window-buffer)) "*scratch*"))
        (should (equal (car opened) '("~ :: shell" nil)))))))

(ert-deftest my/workspace-reset-layout-org ()
  "org gets Dired of the org directory back, beside its shell."
  (let ((org-directory (make-temp-file "org" t)))
    (unwind-protect
        (my/test-with-layout
          (cl-letf (((symbol-function 'my/workspace-project-root) #'ignore))
            (my/test-in-workspace "org" "/"
              (my/test-mess-up (get-buffer-create "extra") (get-buffer-create "more"))
              (my/workspace-reset-layout)
              (should (equal (cdr (my/test-windows)) '("org :: shell")))
              (should (file-equal-p
                       (buffer-local-value 'default-directory (window-buffer))
                       org-directory))
              (should (equal (car opened) '("org :: shell" nil))))))
      (delete-directory org-directory t))))

(ert-deftest my/workspace-reset-layout-ssh ()
  "An ssh host's workspace gets Dired over TRAMP back, beside the ssh login."
  (my/test-with-layout
    (let ((dired-dirs nil))
      (cl-letf (((symbol-function 'my/workspace-project-root) #'ignore)
                ((symbol-function 'dired-noselect)
                 (lambda (dir) (push dir dired-dirs) (get-buffer-create "box-dired"))))
        (my/test-in-workspace "box" "/"
          (my/test-mess-up (get-buffer-create "box :: ssh") (get-buffer-create "extra"))
          (my/workspace-reset-layout)
          (should (equal (my/test-windows) '("box-dired" "box :: ssh")))
          (should (equal dired-dirs '("/ssh:box:~/")))
          (should (equal (nth 1 (car opened)) "ssh box")))))))

(ert-deftest my/workspace-reset-layout-unknown ()
  "A workspace with no layout of its own is left alone, and says so."
  (my/test-with-layout
    (cl-letf (((symbol-function 'my/workspace-project-root) #'ignore))
      (my/test-in-workspace "scratchpad" "/"
        (my/test-mess-up (get-buffer-create "extra") (get-buffer-create "more"))
        (should-error (my/workspace-reset-layout) :type 'user-error)
        (should (equal (my/test-windows) '("extra" "more")))))))

;;; A killed workspace's treemacs workspace goes too

(ert-deftest my/treemacs-forget-workspace-once-killed ()
  "The removal waits until the workspace is gone, then names its tree."
  (let (scheduled)
    (cl-letf (((symbol-function 'persp-name) (lambda (_) "proj"))
              ((symbol-function 'treemacs-persp--format-workspace-name)
               (lambda (name) (concat "Perspective " name)))
              ((symbol-function 'run-at-time)
               (lambda (time repeat fn &rest args) (push (list time repeat fn args) scheduled))))
      (my/treemacs-forget-workspace 'a-persp)
      (should (equal scheduled
                     '((0 nil my/treemacs-remove-workspace ("Perspective proj"))))))))

(ert-deftest my/treemacs-remove-workspace-cases ()
  "Removed when it exists, left alone when it doesn't, a warning on refusal."
  (let (removed warned (answer '(success ws nil)))
    (cl-letf (((symbol-function 'treemacs-find-workspace-by-name)
               (lambda (name) (and (equal name "Perspective proj") 'ws)))
              ((symbol-function 'treemacs-do-remove-workspace)
               (lambda (name &rest _) (push name removed) answer))
              ((symbol-function 'display-warning)
               (lambda (_type message &rest _) (push message warned))))
      (my/treemacs-remove-workspace "Perspective proj")
      (my/treemacs-remove-workspace "Perspective gone")
      (should (equal removed '("Perspective proj")))
      (should-not warned)
      (setq answer 'only-one-workspace)
      (my/treemacs-remove-workspace "Perspective proj")
      (should (string-match-p "only-one-workspace" (car warned))))))

(ert-deftest my/treemacs-forget-workspace-on-kill ()
  "Hooked into workspace kills once treemacs follows workspaces."
  (defvar persp-before-kill-functions nil)
  (provide 'treemacs-persp)
  (should (memq #'my/treemacs-forget-workspace persp-before-kill-functions)))

;;; An agent picks up where it was

(require 'json)

(defun my/test-codex-session (dir name cwd &rest fields)
  "Write Codex session NAME in DIR/2026/12/20, started in CWD; FIELDS
override its originator and thread_source."
  (let ((day (expand-file-name "2026/12/20" dir)))
    (make-directory day t)
    (with-temp-file (expand-file-name name day)
      (insert (json-encode
               `((type . "session_meta")
                 (payload . ((cwd . ,cwd)
                             (originator . ,(or (plist-get fields :originator) "codex-tui"))
                             (thread_source . ,(or (plist-get fields :thread-source) "user"))
                             (source . "vscode")))))
              "\n{\"type\":\"event_msg\"}\n"))))

(ert-deftest my/project-agent-command-resumes ()
  "pi continues always, starting anew when it has nothing to continue;
Codex resumes only an interactive session of this project, since without
one `codex resume --last' exits at once."
  (let* ((my/codex-sessions-dir (make-temp-file "codex-sessions" t))
         (root "/tmp/proj/"))
    (unwind-protect
        (progn
          (should (equal (my/project-agent-command "pi" root) "pi --continue"))
          (should (equal (my/project-agent-command "pi-local" root) "pi-local --continue"))
          (should (equal (my/project-agent-command "aider" root) "aider"))
          (should (equal (my/project-agent-command "codex" root) "codex"))
          ;; A helper's codex exec, a subagent, another project: none counts
          (my/test-codex-session my/codex-sessions-dir "rollout-1.jsonl" "/tmp/proj"
                                 :originator "codex_exec")
          (my/test-codex-session my/codex-sessions-dir "rollout-2.jsonl" "/tmp/proj"
                                 :thread-source "subagent")
          (my/test-codex-session my/codex-sessions-dir "rollout-3.jsonl" "/tmp/other")
          (should (equal (my/project-agent-command "codex" root) "codex"))
          (my/test-codex-session my/codex-sessions-dir "rollout-4.jsonl" "/tmp/proj")
          (should (equal (my/project-agent-command "codex" root) "codex resume --last")))
      (delete-directory my/codex-sessions-dir t))))

(ert-deftest my/codex-last-session-skips-an-unreadable-one ()
  "A session file it can't read is said, and the others still count."
  (let* ((my/codex-sessions-dir (make-temp-file "codex-sessions" t))
         (warned nil))
    (unwind-protect
        (cl-letf (((symbol-function 'display-warning)
                   (lambda (_type message &rest _) (push message warned))))
          (my/test-codex-session my/codex-sessions-dir "rollout-1.jsonl" "/tmp/proj")
          ;; Older, so the unreadable one is read first
          (set-file-times (expand-file-name "2026/12/20/rollout-1.jsonl" my/codex-sessions-dir)
                          (time-subtract nil 3600))
          (with-temp-file (expand-file-name "2026/12/20/rollout-2.jsonl" my/codex-sessions-dir)
            (insert "not json\n"))
          (should (my/codex-last-session "/tmp/proj/"))
          (should (string-match-p "rollout-2.jsonl" (car warned))))
      (delete-directory my/codex-sessions-dir t))))

(ert-deftest my/codex-last-session-is-the-last-written ()
  "A session resumed today goes on in its old file."
  (let* ((my/codex-sessions-dir (make-temp-file "codex-sessions" t))
         (day (expand-file-name "2026/12/20" my/codex-sessions-dir)))
    (unwind-protect
        (progn
          (my/test-codex-session my/codex-sessions-dir "rollout-1.jsonl" "/tmp/proj")
          (my/test-codex-session my/codex-sessions-dir "rollout-2.jsonl" "/tmp/proj")
          (set-file-times (expand-file-name "rollout-2.jsonl" day)
                          (time-subtract nil 3600))
          (should (equal (my/codex-last-session "/tmp/proj/")
                         (expand-file-name "rollout-1.jsonl" day))))
      (delete-directory my/codex-sessions-dir t))))

;;; Another agent in an open project (C-c o A)

(ert-deftest my/read-project-agent-leaves-out-the-current-one ()
  "This machine's agents, the default first and gptel last."
  (let ((my/project-agents '("claude" "pi-local" "codex"))
        (my/project-agent "claude")
        offered)
    (cl-letf (((symbol-function 'completing-read)
               (lambda (_prompt table &rest _)
                 (setq offered (all-completions "" table))
                 (car offered)))
              ((symbol-function 'my/codex-login-p) (lambda () t)))
      (should (equal (my/read-project-agent) "claude"))
      (should (equal offered '("claude" "pi-local" "codex" "gptel")))
      (should (equal (my/read-project-agent "claude") "pi-local"))
      (should (equal offered '("pi-local" "codex" "gptel")))
      (my/read-project-agent "gptel")
      (should (equal offered '("claude" "pi-local" "codex")))
      ;; As a machine's default: once
      (setq my/project-agent "gptel")
      (my/read-project-agent)
      (should (equal offered '("gptel" "claude" "pi-local" "codex")))
      ;; One left: nothing to ask
      (setq my/project-agents '("claude")
            my/project-agent "claude"
            offered nil)
      (should (equal (my/read-project-agent "claude") "gptel"))
      (should-not offered))))

(ert-deftest my/project-switch-agent-takes-the-agent-s-window ()
  "The new agent takes the old one's place; the old one stays open."
  (my/test-with-project root
    (my/test-with-layout
      (let* ((project (file-name-nondirectory (directory-file-name root)))
             (claude (get-buffer-create (format "%s :: claude-ide" project)))
             (pi (format "%s :: pi-local" project))
             (shell (format "%s :: shell" project))
             left-out)
        (cl-letf (((symbol-function 'my/workspace-project-root) (lambda () root))
                  ((symbol-function 'my/read-project-agent)
                   (lambda (&optional current) (setq left-out current) "pi-local")))
          (let ((default-directory root))
            (my/project-layout (find-file-noselect (expand-file-name "a.txt" root)) claude))
          (should (my/test-project-layout-p "a.txt" (buffer-name claude) shell))
          ;; From the file's window, in a buffer of another directory
          (setq default-directory "/")
          (my/project-switch-agent)
          (should (equal left-out "claude"))
          (should (equal (buffer-name) pi))
          (should (equal (car opened) (list pi "pi-local --continue")))
          (should (equal (my/test-windows) (list "a.txt" pi shell)))
          (should (buffer-live-p claude)))))))

(ert-deftest my/project-switch-agent-over-a-chat ()
  "A gptel chat in the agents' window: the new agent joins it there."
  (my/test-with-project root
    (my/test-with-layout
      (let* ((project (file-name-nondirectory (directory-file-name root)))
             (chat (get-buffer-create "*llama-cpp*"))
             (pi (format "%s :: pi-local" project))
             (left-out 'unasked))
        (with-current-buffer chat (setq-local gptel-mode t))
        (cl-letf (((symbol-function 'my/workspace-project-root) (lambda () root))
                  ((symbol-function 'my/read-project-agent)
                   (lambda (&optional current) (setq left-out current) "pi-local")))
          (let ((default-directory root))
            (my/project-layout (find-file-noselect (expand-file-name "a.txt" root)) chat))
          (my/project-switch-agent)
          (should-not left-out)
          (should (equal (my/test-windows)
                         (list "a.txt" pi (format "%s :: shell" project))))
          ;; Its window only: laid out again, the shell would open again
          (should (equal (car opened) (list pi "pi-local --continue"))))))))

(ert-deftest my/project-switch-agent-to-gptel ()
  "gptel is offered too: its chat takes the agent's window, or the layout's."
  (provide 'gptel)
  (my/test-with-project root
    (my/test-with-layout
      (let* ((project (file-name-nondirectory (directory-file-name root)))
             (claude (get-buffer-create (format "%s :: claude-ide" project)))
             (chat (format "%s :: gptel" project))
             (shell (format "%s :: shell" project))
             (gptel-display-buffer-action '(ignore))
             asked)
        (cl-letf (((symbol-function 'my/workspace-project-root) (lambda () root))
                  ((symbol-function 'my/gptel-chat-name) (lambda () chat))
                  ;; As gptel shows it, by its action
                  ((symbol-function 'my/gptel-chat)
                   (lambda (name)
                     (let ((buffer (get-buffer-create name)))
                       (with-current-buffer buffer (setq-local gptel-mode t))
                       (display-buffer buffer gptel-display-buffer-action))))
                  ((symbol-function 'my/read-project-agent)
                   (lambda (&optional current) (push current asked) "gptel")))
          (let ((default-directory root)
                (file (find-file-noselect (expand-file-name "a.txt" root))))
            (my/project-layout file claude)
            (my/project-switch-agent)
            (should (equal (my/test-windows) (list "a.txt" chat shell)))
            (should (equal (buffer-name (window-buffer)) chat))
            (should (buffer-live-p claude))
            ;; On the chat already: the others
            (my/project-switch-agent)
            (should (equal asked '("gptel" "claude")))
            ;; No agent on screen: laid out around it
            (delete-other-windows)
            (switch-to-buffer file)
            (my/project-switch-agent)
            (should (my/test-project-layout-p "a.txt" chat shell))
            ;; C-c w R, the chat the only agent open: back without asking
            (kill-buffer claude)
            (setq asked nil)
            (my/project-reset-layout root)
            (should-not asked)
            (should (my/test-project-layout-p "a.txt" chat shell))))))))

(ert-deftest my/project-switch-agent-without-an-agent-shown ()
  "No agent's window to take: the project is laid out again around the new one."
  (my/test-with-project root
    (my/test-with-layout
      (let ((project (file-name-nondirectory (directory-file-name root))))
        ;; Open, but shown nowhere: not the one to start
        (get-buffer-create (format "%s :: pi" project))
        (cl-letf (((symbol-function 'my/workspace-project-root) (lambda () root))
                  ((symbol-function 'my/read-project-agent)
                   (lambda (&optional current) (should-not current) "pi-local")))
          (switch-to-buffer (find-file-noselect (expand-file-name "a.txt" root)))
          (my/project-switch-agent)
          (should (my/test-project-layout-p "a.txt" (format "%s :: pi-local" project)
                                            (format "%s :: shell" project))))))))

(ert-deftest my/project-switch-agent-outside-a-project ()
  (cl-letf (((symbol-function 'my/workspace-project-root) #'ignore)
            ((symbol-function 'project-current) #'ignore))
    (should-error (my/project-switch-agent) :type 'user-error)))

(ert-deftest my/project-show-agent-runs-its-command ()
  (let (opened)
    (cl-letf (((symbol-function 'my/project-ghostel)
               (lambda (name &optional command) (push (list name command) opened)))
              ((symbol-function 'project-current) (lambda (&rest _) '(transient . "/tmp/proj/")))
              ((symbol-function 'project-root) (lambda (_) "/tmp/proj/")))
      (my/project-show-agent "pi-local")
      (should (equal (car opened) '("pi-local" "pi-local --continue"))))))

;;; Saved with the session, back with C-c w l

;; ghostel itself isn't loaded here: its mode, reduced to a name
(unless (fboundp 'ghostel-mode)
  (define-derived-mode ghostel-mode fundamental-mode "ghostel"))

(ert-deftest my/terminals-session-save ()
  (let ((terminal (get-buffer-create "proj :: pi-local"))
        (file (get-buffer-create "notes.txt")))
    (unwind-protect
        (progn
          (with-current-buffer terminal
            (ghostel-mode)
            (setq default-directory "/tmp/proj/"))
          (should (equal (my/terminals-session-save terminal)
                         '(my/terminal "proj :: pi-local" "/tmp/proj/")))
          (should-not (my/terminals-session-save file))
          ;; An agent's graph (lisp/agent-graph.el)
          (with-current-buffer terminal
            (rename-buffer "*zoe: proj pi*"))
          (should-not (my/terminals-session-save terminal)))
      (kill-buffer terminal)
      (kill-buffer file))))

(ert-deftest my/terminals-session-load ()
  "Each terminal comes back by its name's role, an agent on its last
session; one still open stays as it is; other records are left to
persp-mode."
  (let ((my/project-agents '("claude" "pi-local" "pi" "codex"))
        opened claude-in ssh-to)
    (cl-letf (((symbol-function 'my/ghostel-terminal)
               (lambda (dir buffer &optional command)
                 (push (list dir buffer command) opened)
                 (get-buffer-create buffer)))
              ((symbol-function 'my/ssh-terminal)
               (lambda (host)
                 (setq ssh-to host)
                 (get-buffer-create (format "%s :: ssh" host))))
              ((symbol-function 'my/project-claude-ide)
               (lambda ()
                 (setq claude-in default-directory)
                 (switch-to-buffer (get-buffer-create "proj :: claude-ide"))))
              ((symbol-function 'my/project-agent-command)
               (lambda (agent root) (format "%s resumed in %s" agent root))))
      (unwind-protect
          (progn
            (should (bufferp (my/terminals-session-load
                              '(my/terminal "proj :: pi" "/tmp/proj/"))))
            (should (equal (car opened)
                           '("/tmp/proj/" "proj :: pi" "pi resumed in /tmp/proj/")))
            (should (eq (my/terminals-session-load '(my/terminal "box :: ssh" "~/"))
                        (get-buffer "box :: ssh")))
            (should (equal ssh-to "box"))
            (my/terminals-session-load '(my/terminal "proj :: shell" "/tmp/proj/"))
            (should (equal (car opened) '("/tmp/proj/" "proj :: shell" nil)))
            (my/terminals-session-load '(my/terminal "proj :: term-2" "/tmp/proj/"))
            (should (equal (car opened) '("/tmp/proj/" "proj :: term-2" nil)))
            ;; Open already: kept, not opened again
            (let ((count (length opened)))
              (should (eq (my/terminals-session-load
                           '(my/terminal "proj :: shell" "/tmp/proj/"))
                          (get-buffer "proj :: shell")))
              (should (= (length opened) count)))
            (should (eq (my/terminals-session-load
                         '(my/terminal "proj :: claude-ide" "/tmp/proj/"))
                        (get-buffer "proj :: claude-ide")))
            (should (equal claude-in "/tmp/proj/"))
            ;; A second, named Claude is started by hand
            (should-not (my/terminals-session-load
                         '(my/terminal "proj :: claude-ide:review" "/tmp/proj/")))
            (should-not (my/terminals-session-load '(def-buffer "notes.txt" nil text-mode))))
        (dolist (name '("proj :: pi" "box :: ssh" "proj :: shell" "proj :: term-2"
                        "proj :: claude-ide"))
          (when (get-buffer name) (kill-buffer name)))))))

(defvar ghostel-mode-hook)

(ert-deftest my/terminal-joins-the-workspace-it-opens-in ()
  "At once: Doom adds only the buffer you are in when a command ends, and a
project's layout ends in its file.  Not one a saved session brings back,
which persp-mode puts in its own workspace."
  (provide 'persp-mode)
  (let (joined)
    (cl-letf (((symbol-function '+workspaces-add-current-buffer-h)
               (lambda () (push (buffer-name) joined)))
              ((symbol-function 'my/ghostel-terminal)
               (lambda (_dir buffer &optional _command)
                 (with-current-buffer (get-buffer-create buffer)
                   (run-hooks 'ghostel-mode-hook)
                   (current-buffer)))))
      (unwind-protect
          (progn
            (my/ghostel-terminal "/tmp/" "proj :: shell")
            (should (equal joined '("proj :: shell")))
            (my/terminals-session-load '(my/terminal "other :: shell" "/tmp/"))
            (should (get-buffer "other :: shell"))
            (should (equal joined '("proj :: shell"))))
        (dolist (name '("proj :: shell" "other :: shell"))
          (when (get-buffer name) (kill-buffer name)))))))

(ert-deftest my/terminals-session-on-persp ()
  "Hooked into persp-mode's saving and loading, before its own defaults."
  (defvar persp-save-buffer-functions (list #'ignore))
  (defvar persp-load-buffer-functions (list #'ignore))
  (provide 'persp-mode)
  (should (eq (car persp-save-buffer-functions) #'my/terminals-session-save))
  (should (eq (car persp-load-buffer-functions) #'my/terminals-session-load)))

(ert-deftest my/terminals-forget-the-session-emacs-started-from ()
  "A Claude session's variables, kept in Doom's snapshot, reach no terminal:
its IDE port would make every agent pass for that session."
  (let ((process-environment
         (append '("CLAUDE_CODE_SSE_PORT=60506" "AI_AGENT=claude"
                   "CLAUDE_CODE_DISABLE_FEEDBACK_SURVEY=1")
                 process-environment)))
    (load (expand-file-name "../lisp/terminals.el" my/test-dir) nil t)
    (should-not (getenv "CLAUDE_CODE_SSE_PORT"))
    (should-not (getenv "AI_AGENT"))
    ;; A setting, not a session's
    (should (getenv "CLAUDE_CODE_DISABLE_FEEDBACK_SURVEY"))))

(ert-deftest my/doom-snapshot-leaves-the-session-out ()
  "`doom sync --env' run in an agent's shell keeps its variables out."
  (let ((doom-env-deny nil))
    (load (expand-file-name "../cli.el" my/test-dir) nil t)
    ;; As if Doom had just loaded its doom-env.el
    (do-after-load-evaluation "/doom/doom-env.el")
    (let ((denied (lambda (var)
                    (cl-some (lambda (re) (string-match-p re var)) doom-env-deny))))
      (dolist (var '("CLAUDE_CODE_SSE_PORT" "AI_AGENT" "CLAUDE_CODE_CHILD_NOTES_DIR"
                     "MY_TERMINAL_BUFFER" "CLAUDECODE"))
        (should (funcall denied var)))
      (should-not (funcall denied "CLAUDE_CODE_DISABLE_FEEDBACK_SURVEY")))))
