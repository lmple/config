;;; lisp/worktrees.el -*- lexical-binding: t; -*-

;; Agents working in parallel, each in a git worktree of its own, led by
;; another agent.  The lead (Claude, Codex, pi) opens them through the MCP
;; server "emacs" (lisp/emacs-tools.el): Emacs makes the worktree, in
;; <repo>.worktrees/<name>, and its workspace, "<repo>/<name>", where the
;; agent runs live in a terminal.  When it's done, its report goes to the lead
;; (lisp/agent-helpers.el's delivery), which sends it back to work or merges:
;; the changes land in the lead's folder, uncommitted, for you to review.
;;
;; A worktree's data (its agent, lead, starting point) is agent.json in its
;; own git directory, so it goes when the worktree does.
;;
;; Every worktree of a listed project shows in C-c o a under it, yours and
;; those nobody works in included.

(require 'cl-lib)
(require 'json)
(require 'project)
(require 'seq)
(require 'subr-x)

(defvar ghostel-environment)
(defvar ghostel-query-before-killing)
(declare-function ghostel-command-running-p "ghostel")
(defvar ghostel-program-status)
;; Doom's :ui workspaces
(defvar +workspaces-main)
(declare-function +workspace-get "autoload/workspaces")
(declare-function +workspace-new "autoload/workspaces")
(declare-function +workspace-current "autoload/workspaces")
(declare-function +workspace-current-name "autoload/workspaces")
(declare-function +workspace-exists-p "autoload/workspaces")
(declare-function +workspace-switch "autoload/workspaces")
(declare-function +workspace-kill "autoload/workspaces")
(defvar my/agents-arrange-functions)
(defvar my/agents-group-note-functions)
(defvar my/agents-refresh-hook)
(defvar my/project-agents)
(declare-function my/worktree-name "terminals")
(declare-function my/ghostel-terminal "terminals")
(declare-function my/terminal-role "terminals")
(declare-function my/available-project-agents "terminals")
(declare-function my/project-agent-buffer "terminals")
(declare-function my/project-agent-command "terminals")
(declare-function my/project-reset-layout "terminals")
(declare-function my/agents--claude-buffer-state "agents")
(declare-function my/agents--root "agents")
(declare-function my/agents--render "agents")
(declare-function my/agent-helpers--target-buffer "agent-helpers")
(declare-function my/agent-helpers-target-state "agent-helpers")
(declare-function my/agent-helpers-paste "agent-helpers")
(declare-function my/agent-helpers-tell-draft "agent-helpers")
(declare-function my/agent-helpers-cut "agent-helpers")
(defvar my/agent-helpers-max-chars)
(declare-function my/agent-helpers--attribute "agent-helpers")
(declare-function alert "alert")
(declare-function persp-parameter "persp-mode")
(declare-function set-persp-parameter "persp-mode")
(declare-function persp-add-buffer "persp-mode")
(declare-function persp-remove-buffer "persp-mode")

(defvar my/worktrees-max 3
  "Most worktrees one lead may have open at a time.")

(defconst my/worktrees-report ".agent-report.md"
  "The file, at a worktree's root, its agent writes its report to.
Kept out of git, and gone once delivered.")

(defvar my/worktrees-setup-dir "~/.config/agent-worktrees/"
  "Where a project's setup script is, <repo>.sh: run in each new worktree.
Outside the repositories, so an agent's sandbox can't write what your
shell will run.")

(defvar my/worktrees-start-seconds 45
  "An agent that has reported nothing after this long is said to wait for
you: Codex asks once per repository whether to trust it.")

(defvar my/worktrees-retry-seconds 5
  "Seconds between tries for a report whose lead is busy.")

;;; git

(defun my/worktrees--run (dir env &rest args)
  "Run git ARGS in DIR with ENV added to the environment.
Return (CODE STDOUT STDERR)."
  (let ((default-directory (file-name-as-directory dir))
        (process-environment (append env process-environment))
        (coding-system-for-read 'utf-8-unix)
        (stderr (make-temp-file "worktrees-git")))
    (unwind-protect
        (with-temp-buffer
          (let ((code (apply #'call-process "git" nil (list t stderr) nil
                             "-c" "core.quotePath=false" args)))
            (list code (buffer-string)
                  (with-temp-buffer
                    (insert-file-contents stderr)
                    (string-trim (buffer-string))))))
      (delete-file stderr))))

(defun my/worktrees--git-env (dir env &rest args)
  "Return the output of git ARGS in DIR with ENV; an error if it fails."
  (pcase-let ((`(,code ,out ,err) (apply #'my/worktrees--run dir env args)))
    (unless (eql code 0)
      (error "git %s failed in %s: %s" (car args) (abbreviate-file-name dir)
             (if (string-empty-p err) (string-trim out) err)))
    out))

(defun my/worktrees--git (dir &rest args)
  "Return the output of git ARGS in DIR, trimmed; an error if it fails."
  (string-trim (apply #'my/worktrees--git-env dir nil args)))

(defun my/worktrees--git-dir (dir)
  "Return the git directory of the linked worktree at DIR, or nil.
Read from its .git file, no process: the agents list asks every few
seconds.  A submodule has such a file too, pointing elsewhere."
  (let ((link (expand-file-name ".git" dir)))
    (when (and (not (file-remote-p dir)) (file-regular-p link))
      (with-temp-buffer
        (insert-file-contents link)
        (when (looking-at "gitdir: \\(.+/worktrees/[^/\n]+\\)$")
          (expand-file-name (match-string 1) dir))))))

(defun my/worktrees--main (dir)
  "Return the root of the main worktree of the repository at root DIR."
  (file-name-as-directory
   (if-let* ((git-dir (my/worktrees--git-dir dir)))
       ;; MAIN/.git/worktrees/NAME
       (file-name-directory
        (directory-file-name (expand-file-name "../.." git-dir)))
     (expand-file-name dir))))

(defun my/worktrees--all (main)
  "Return the roots of the worktrees linked to the repository at MAIN."
  (let ((dir (expand-file-name ".git/worktrees" main)))
    (when (file-directory-p dir)
      (seq-keep
       (lambda (git-dir)
         (let ((link (expand-file-name "gitdir" git-dir)))
           (when (file-readable-p link)
             (let ((root (with-temp-buffer
                           (insert-file-contents link)
                           (file-name-directory
                            (expand-file-name (string-trim (buffer-string)) git-dir)))))
               (and (file-directory-p root) root)))))
       (directory-files dir t "\\`[^.]")))))

(defun my/worktrees--stray-p (root file)
  "Non-nil if untracked FILE of ROOT is no one's work.
The agent's report; a repository inside this one, which git lists as a
directory; and the empty dotfiles Claude Code's sandbox leaves where a
protected file is missing, for as long as a command runs."
  (or (equal file my/worktrees-report)
      (string-suffix-p "/" file)
      (and (string-prefix-p "." file)
           (let ((attributes (file-attributes (expand-file-name file root))))
             (or (null attributes)
                 (zerop (file-attribute-size attributes)))))))

(defconst my/worktrees--identity
  '("GIT_AUTHOR_NAME=worktrees.el" "GIT_AUTHOR_EMAIL=worktrees@localhost"
    "GIT_COMMITTER_NAME=worktrees.el" "GIT_COMMITTER_EMAIL=worktrees@localhost")
  "The author of the snapshots, which no branch of yours ever holds.")

(defun my/worktrees--snapshot (root)
  "Return a commit of ROOT's files as they are now, on top of its HEAD.
Changes and new files included, ignored ones not.  HEAD itself when there
is nothing to add to it.  Made in an index of its own: ROOT, its index and
its branch don't change."
  (let* ((head (my/worktrees--git root "rev-parse" "--verify" "HEAD"))
         (index (make-temp-file "worktrees-index"))
         (new (make-temp-file "worktrees-new"))
         (env (cons (concat "GIT_INDEX_FILE=" index) my/worktrees--identity)))
    (unwind-protect
        (progn
          ;; A copy, not an empty one: git then rehashes only what changed
          (copy-file (expand-file-name
                      (my/worktrees--git root "rev-parse" "--git-path" "index") root)
                     index t)
          (my/worktrees--git-env root env "add" "--update")
          (when-let* ((files (seq-remove
                              (lambda (file) (my/worktrees--stray-p root file))
                              (split-string (my/worktrees--git-env
                                             root env "ls-files" "--others"
                                             "--exclude-standard" "-z")
                                            "\0" t))))
            (let ((coding-system-for-write 'utf-8-unix))
              (write-region (string-join files "\0") nil new nil 'silent))
            (my/worktrees--git-env root env "--literal-pathspecs" "add"
                                   (concat "--pathspec-from-file=" new)
                                   "--pathspec-file-nul"))
          (let ((tree (string-trim (my/worktrees--git-env root env "write-tree"))))
            (if (equal tree (my/worktrees--tree root head))
                head
              (string-trim (my/worktrees--git-env
                            root env "commit-tree" tree "-p" head
                            "-m" "Uncommitted state, for an agent's worktree")))))
      (delete-file index)
      (delete-file new))))

(defun my/worktrees--tree (root commit)
  "Return the tree of COMMIT in ROOT's repository."
  (my/worktrees--git root "rev-parse" "--verify" (concat commit "^{tree}")))

;;; A worktree's data

(defun my/worktrees--data (dir)
  "Return the data of the agent's worktree at DIR, a plist, or nil.
:name, :agent, :task, :buffer (its terminal's name), :lead (a target of
`my/agent-helpers-target-state'), :lead_root, :base (the commit it
started from), :merged (its state when last merged), :awaiting (a report
is due) and :opened, a float time."
  (when-let* ((git-dir (my/worktrees--git-dir dir))
              (file (expand-file-name "agent.json" git-dir))
              ((file-exists-p file)))
    (with-temp-buffer
      (insert-file-contents file)
      (json-parse-buffer :object-type 'plist :null-object nil :false-object nil))))

(defun my/worktrees--save (dir data)
  "Write DATA as the data of the worktree at DIR."
  (let ((coding-system-for-write 'utf-8-unix))
    (write-region (json-serialize data :null-object nil :false-object :false) nil
                  (expand-file-name "agent.json" (my/worktrees--git-dir dir))
                  nil 'silent)))

(defun my/worktrees--set (dir &rest changes)
  "Change the data of the worktree at DIR by CHANGES, keys and values."
  (let ((data (my/worktrees--data dir)))
    (while changes
      (setq data (plist-put data (pop changes) (pop changes))))
    (my/worktrees--save dir data)))

;;; What changed in one

(defconst my/worktrees--changes-script "
set -e
base=$1
if [ -z \"$base\" ]; then
  base=$(git merge-base HEAD \"$(git -C \"$2\" rev-parse HEAD)\")
fi
index=$(mktemp)
trap 'rm -f \"$index\" \"$index.lock\"' EXIT
cp \"$(git rev-parse --git-path index)\" \"$index\"
git rev-list --count \"$base..HEAD\"
GIT_INDEX_FILE=$index
export GIT_INDEX_FILE
git add --intent-to-add --ignore-errors . 2>/dev/null || :
git diff --name-only -z \"$base\"
"
  "Prints the commits since BASE, then the files changed, NUL between them.
Arguments: BASE, or empty for where it left the main worktree, the next.
New files count: an index of its own holds them, by name only.")

(defun my/worktrees--changes-command (dir)
  "Return the command that prints what changed in the worktree at DIR."
  (let ((data (my/worktrees--data dir)))
    (list "sh" "-c" my/worktrees--changes-script "changes"
          (or (plist-get data :merged) (plist-get data :base) "")
          (my/worktrees--main dir))))

(defun my/worktrees--parse-changes (dir output)
  "Return OUTPUT of `my/worktrees--changes-command' in DIR as a plist:
:commits, a number, and :files, their names."
  (let ((end (string-search "\n" output)))
    (list :commits (string-to-number (substring output 0 end))
          :files (seq-remove (lambda (file)
                               ;; A file deleted is a change; a stray exists
                               (and (file-exists-p (expand-file-name file dir))
                                    (my/worktrees--stray-p dir file)))
                             (split-string (substring output (1+ end)) "\0" t)))))

(defun my/worktrees--changes (dir)
  "Return what changed in the worktree at DIR, now.
See `my/worktrees--parse-changes'."
  (with-temp-buffer
    (let* ((default-directory (file-name-as-directory dir))
           (coding-system-for-read 'utf-8-unix)
           (command (my/worktrees--changes-command dir))
           (code (apply #'call-process (car command) nil t nil (cdr command))))
      (unless (eql code 0)
        (error "Can't read what changed in %s: %s" (abbreviate-file-name dir)
               (string-trim (buffer-string))))
      (my/worktrees--parse-changes dir (buffer-string)))))

(defun my/worktrees--overlaps (changes)
  "Return the files changed in several worktrees, as ((FILE . NAMES) ...).
CHANGES is an alist of worktree names to their files."
  (let ((table (make-hash-table :test #'equal)) found)
    (pcase-dolist (`(,name . ,files) changes)
      (dolist (file files)
        (puthash file (append (gethash file table) (list name)) table)))
    (maphash (lambda (file names)
               (when (cdr names) (push (cons file names) found)))
             table)
    (sort found (lambda (a b) (string< (car a) (car b))))))

;;; The lead

(defun my/worktrees--target (caller)
  "Return CALLER, as agents/emacs-mcp.sh names it, as a delivery target."
  (cond ((and caller (string-match "\\`claude:\\([0-9]+\\)\\'" caller))
         (list :kind "emacs" :port (string-to-number (match-string 1 caller))))
        ((and caller (string-prefix-p "terminal:" caller))
         (list :kind "buffer" :buffer (substring caller (length "terminal:"))))
        (t (error "Only an agent running in an Emacs terminal can use worktrees"))))

(defun my/worktrees--lead (caller)
  "Return the agent CALLER as (:target TARGET :root ROOT), ready to lead.
An agent another one leads is refused."
  (let* ((target (my/worktrees--target caller))
         (buffer (or (my/agent-helpers--target-buffer target)
                     (error "Can't find your terminal in Emacs (%s)" caller)))
         (root (or (my/agents--root (buffer-local-value 'default-directory buffer))
                   (error "Worktrees need a git repository, and %s isn't in one"
                          (buffer-local-value 'default-directory buffer)))))
    (when (equal (plist-get (my/worktrees--data root) :buffer) (buffer-name buffer))
      (error "You work in a worktree for another agent: only that one can open, merge or close worktrees.  Do your part and report"))
    (list :target target :root root)))

(defun my/worktrees--led (root)
  "Return the agents' worktrees led from ROOT, as (DIR . DATA) conses."
  (seq-keep (lambda (dir)
              (when-let* ((data (my/worktrees--data dir))
                          ((equal (plist-get data :lead_root) root)))
                (cons dir data)))
            (my/worktrees--all (my/worktrees--main root))))

(defun my/worktrees--find (name caller)
  "Return the root of worktree NAME, led by the agent CALLER.
By its folder, not by who opened it: another agent takes over when one
runs out of quota.  It becomes the lead, which reports go to."
  (let* ((lead (my/worktrees--lead caller))
         (led (my/worktrees--led (plist-get lead :root)))
         (dir (car (seq-find (lambda (item) (equal (plist-get (cdr item) :name) name))
                             led))))
    (unless dir
      (error "No worktree %S here.  Open: %s" name
             (if led (mapconcat (lambda (item) (plist-get (cdr item) :name)) led ", ")
               "none")))
    (my/worktrees--set dir :lead (plist-get lead :target))
    dir))

;;; Its terminal

(defun my/worktrees--terminal (data)
  "Return the live terminal of the agent of DATA, or nil."
  (when-let* ((buffer (get-buffer (or (plist-get data :buffer) "")))
              ((process-live-p (get-buffer-process buffer))))
    buffer))

(defun my/worktrees--app-p (buffer)
  "Non-nil while an agent reports its state in terminal BUFFER."
  (plist-get (cdr (assoc "" (buffer-local-value 'ghostel-program-status buffer)))
             :app))

(defun my/worktrees--state (data)
  "Return the state of the agent of DATA: that of the agents list, or
\"starting\", \"waiting: start\" when that takes too long, or \"none\"."
  (let ((buffer (my/worktrees--terminal data)))
    (cond ((not buffer) "none")
          ((my/worktrees--app-p buffer)
           (with-current-buffer buffer (my/agents--claude-buffer-state)))
          ((not (plist-get data :awaiting)) "none")
          ((< (- (float-time) (plist-get data :opened)) my/worktrees-start-seconds)
           "starting")
          (t "waiting: start"))))

(defun my/worktrees--busy-p (state)
  "Non-nil if an agent in STATE may still change files."
  (or (member state '("starting" "working")) (string-prefix-p "waiting" state)))

(defun my/worktrees--prompt (data)
  "Return the first message to the agent of DATA."
  (format "You are in a git worktree of the project %s, working on one part of a larger task that another agent leads. Other agents may be working on other parts, in worktrees of their own.

- Change only what your part needs, and only in this folder.
- Don't commit, push or start other agents.
- Files git ignores (.env, installed dependencies) may be missing here.
- When your part is done and checked, write a short report to %s at the root of this folder: what you changed, how you checked it, what is left or unsure. Then stop. The leading agent reads it, and may answer here with more to do: write a new report each time.

Your part (%s):

%s
"
          (file-name-nondirectory
           (directory-file-name (my/worktrees--main (plist-get data :lead_root))))
          my/worktrees-report (plist-get data :name) (plist-get data :task)))

(defun my/worktrees--from-lead (message)
  "Return MESSAGE as the lead's: it lands where the user types too."
  (concat "From the agent leading this task:\n\n" message))

(defun my/worktrees--command (dir data)
  "Return the shell command that starts the agent of DATA in DIR.
The project's setup script first, if there is one: when it fails, the agent
doesn't start and the terminal shows why.  With a :message in DATA, on
its last conversation instead, with that; with its task again too, since
there may be no conversation to go on with.  The text comes from a file:
the command also lands in the shell's history."
  (let* ((main (my/worktrees--main dir))
         (setup (expand-file-name
                 (concat (file-name-nondirectory (directory-file-name main)) ".sh")
                 my/worktrees-setup-dir))
         (message (expand-file-name "agent-task.md" (my/worktrees--git-dir dir))))
    (let ((coding-system-for-write 'utf-8-unix))
      (write-region (concat (my/worktrees--prompt data)
                            (when-let* ((text (plist-get data :message)))
                              (concat "\n" (my/worktrees--from-lead text))))
                    nil message nil 'silent))
    (concat (when (and (file-exists-p setup) (not (plist-get data :message)))
              (format "MAIN_WORKTREE=%s bash %s && "
                      (shell-quote-argument (directory-file-name main))
                      (shell-quote-argument setup)))
            (format "%s \"$(<%s)\""
                    (pcase (and (plist-get data :message) (plist-get data :agent))
                      ('nil (plist-get data :agent))
                      ("claude" "claude --continue")
                      (agent (my/project-agent-command agent dir)))
                    (shell-quote-argument message)))))

(defun my/worktrees--normal-window ()
  "Return a window a terminal can open in: no minibuffer, no side window."
  (or (seq-find (lambda (window) (not (window-parameter window 'window-side)))
                (window-list nil 'never))
      (error "Emacs has no window open: open one first")))

(defun my/worktrees--open-workspace (name dir)
  "Return workspace NAME for the project at DIR, made if needed.
Where you are stays on screen."
  (or (+workspace-get name t)
      (with-selected-window (my/worktrees--normal-window)
        (let ((workspace (+workspace-new name)))
          ;; What C-c w R and C-c o A go by, as Doom sets it
          (set-persp-parameter '+workspace-project dir workspace)
          (set-persp-parameter 'my/worktree-unseen t workspace)
          workspace))))

(defun my/worktrees--start (dir data)
  "Start the agent of DATA in DIR, in a workspace of its own, behind you."
  (let ((workspace (my/worktrees--open-workspace (my/worktree-name dir) dir))
        (here (+workspace-current))
        ;; agent-helper refuses to start helpers from there
        (ghostel-environment (cons "AGENT_HELPER=1"
                                   (bound-and-true-p ghostel-environment)))
        buffer)
    (with-selected-window (my/worktrees--normal-window)
      (save-window-excursion
        (setq buffer (my/ghostel-terminal dir (plist-get data :buffer)
                                          (my/worktrees--command dir data)))))
    ;; Doom gave it to the workspace on screen
    (persp-add-buffer buffer workspace nil nil)
    (unless (eq workspace here)
      (persp-remove-buffer buffer here))
    buffer))

(defun my/worktrees--lay-out-new-h (&rest _)
  "Lay out the workspace of a worktree when you first go there.
On `persp-activated-functions'.  Not when it opens: that would need its
windows on screen."
  (when (persp-parameter 'my/worktree-unseen)
    (set-persp-parameter 'my/worktree-unseen nil)
    (run-at-time 0 nil #'my/worktrees--lay-out (+workspace-current-name))))

(defun my/worktrees--lay-out (workspace)
  "Lay out WORKSPACE, a worktree's, if it is still the one on screen.
Its agent is selected: you came to see it."
  (when (equal workspace (+workspace-current-name))
    (let* ((root (persp-parameter '+workspace-project))
           (agent (my/worktrees--terminal (my/worktrees--data root))))
      (my/project-reset-layout root agent)
      (when-let* ((window (and agent (get-buffer-window agent))))
        (select-window window)))))

(with-eval-after-load 'persp-mode
  (add-hook 'persp-activated-functions #'my/worktrees--lay-out-new-h))

(defun my/worktrees--own-workspace-h (&optional dir)
  "Name the workspace of the worktree at DIR after its repository too.
Before `+workspaces-switch-to-project-h', which names one after its
folder alone but takes the one already open for DIR."
  (let* ((dir (file-name-as-directory (expand-file-name (or dir default-directory))))
         (name (my/worktree-name dir)))
    (when (and name (not (+workspace-get name t)))
      (set-persp-parameter '+workspace-project (file-truename dir)
                           (+workspace-new name)))))

(advice-add '+workspaces-switch-to-project-h :before #'my/worktrees--own-workspace-h)

;;; Reports

(defvar my/worktrees--pending nil
  "The worktrees whose agent has finished and whose report isn't delivered.")

(defvar my/worktrees--timer nil
  "The timer of the next delivery attempt, or nil.")

(defvar my/worktrees--told nil
  "The worktrees whose lead is gone, already told about.")

(defvar-local my/worktrees--dir 'unknown
  "In a terminal, the worktree whose agent it runs, nil for none.")

(defun my/worktrees--terminal-dir ()
  "Return the worktree this terminal's agent works in for another, or nil."
  (when (eq my/worktrees--dir 'unknown)
    (setq my/worktrees--dir
          (when-let* ((root (my/agents--root default-directory))
                      (data (my/worktrees--data root))
                      ((equal (plist-get data :buffer) (buffer-name))))
            root)))
  my/worktrees--dir)

(defun my/worktrees--status-changed (id _old _new)
  "Have the report delivered once a worktree's agent has finished.
On `ghostel-program-status-functions', in its terminal."
  (when (and (equal id "")
             (member (my/agents--claude-buffer-state) '("done" "error")))
    (when-let* ((dir (my/worktrees--terminal-dir)))
      (cl-pushnew dir my/worktrees--pending :test #'equal)
      (my/worktrees--soon 1))))

(with-eval-after-load 'ghostel-status
  (add-hook 'ghostel-program-status-functions #'my/worktrees--status-changed))

(defun my/worktrees--soon (seconds)
  "Deliver in SECONDS; one attempt pending at a time."
  (unless my/worktrees--timer
    (setq my/worktrees--timer
          (run-at-time seconds nil #'my/worktrees-deliver))))

(defun my/worktrees-deliver ()
  "Deliver each finished worktree's report whose lead can take it.
Tries again in `my/worktrees-retry-seconds' while one waits."
  (interactive)
  (setq my/worktrees--timer nil)
  ;; One per lead per try, as the helpers' reports: the next would land in
  ;; the same input
  (let (served)
    (setq my/worktrees--pending
          (seq-filter
           (lambda (dir)
             (let ((lead (plist-get (my/worktrees--data dir) :lead_root)))
               (if (member lead served)
                   t
                 (pcase (my/worktrees--deliver dir)
                   ('delivered (push lead served) nil)
                   ('nothing nil)
                   (_ t)))))
           my/worktrees--pending)))
  (when my/worktrees--pending
    (my/worktrees--soon my/worktrees-retry-seconds)))

(defun my/worktrees--lead-target (data)
  "Return where the report of DATA goes: its lead, or once that is gone
another agent open in the lead's folder, or nil."
  (let ((lead (plist-get data :lead)))
    (if (not (eq (car (my/agent-helpers-target-state lead)) 'gone))
        lead
      (let ((default-directory (plist-get data :lead_root)))
        (when-let* ((buffer (and (file-directory-p default-directory)
                                 (my/project-agent-buffer (buffer-list)))))
          (list :kind "buffer" :buffer (buffer-name buffer)))))))

(defun my/worktrees--deliver (dir)
  "Deliver the report of the agent in the worktree at DIR to its lead.
Return `delivered', `busy', `gone' (no lead; says so once), or
`nothing' when none is due: you talked to that agent yourself, say."
  (let* ((data (my/worktrees--data dir))
         (file (expand-file-name my/worktrees-report dir))
         (state (and data (my/worktrees--state data))))
    (cond
     ((or (null data)
          (not (or (plist-get data :awaiting) (file-exists-p file)))
          ;; At work again: it reports when it stops
          (my/worktrees--busy-p state))
      'nothing)
     (t
      (let* ((target (my/worktrees--lead-target data))
             (ready (if target (my/agent-helpers-target-state target) '(gone))))
        (pcase (car ready)
          ('ready
           (my/agent-helpers-paste target (cdr ready)
                                   (my/worktrees--message dir data state))
           (my/worktrees--put-report-away dir)
           (my/worktrees--set dir :awaiting nil)
           (setq my/worktrees--told (delete dir my/worktrees--told))
           'delivered)
          ('gone
           (unless (member dir my/worktrees--told)
             (push dir my/worktrees--told)
             (message "Worktree %s is done, but the agent leading it is gone: open one in %s"
                      (plist-get data :name)
                      (abbreviate-file-name (plist-get data :lead_root))))
           'gone)
          (_ (my/agent-helpers-tell-draft (cdr ready))
             'busy)))))))

(defun my/worktrees--kept-report (dir)
  "Return the file that keeps the last report of the worktree at DIR.
In its git directory: outside its files, and gone with it."
  (expand-file-name "agent-report.md" (my/worktrees--git-dir dir)))

(defun my/worktrees--put-report-away (dir)
  "Move the report of the worktree at DIR out of its files, once delivered.
A link goes, what it points at stays."
  (let ((file (expand-file-name my/worktrees-report dir)))
    (cond ((file-symlink-p file) (delete-file file))
          ((file-regular-p file)
           (rename-file file (my/worktrees--kept-report dir) t)))))

(defun my/worktrees--read-report (dir)
  "Return the report in the worktree at DIR, \"\" without one.
Only a plain file is read: Emacs isn't held by the agent's sandbox, so a
link would hand the lead a file the agent itself can't read.  Cut as a
helper's is (`my/agent-helpers-cut')."
  (let* ((file (expand-file-name my/worktrees-report dir))
         (attributes (file-attributes file)))
    (cond ((null attributes) "")
          ((file-attribute-type attributes)
           "[Its report isn't a plain file, so it wasn't read]")
          (t (with-temp-buffer
               ;; Bytes: enough for one character more than is kept
               (insert-file-contents file nil 0 (* 4 (1+ my/agent-helpers-max-chars)))
               (my/agent-helpers-cut (string-trim (buffer-string))
                                     (my/worktrees--kept-report dir)))))))

(defun my/worktrees--message (dir data state)
  "Return what the lead gets when the agent of DATA in DIR stops in STATE."
  (let* ((name (plist-get data :name))
         (report (my/worktrees--read-report dir))
         (files (plist-get (my/worktrees--changes dir) :files)))
    (format "<agent from=\"%s\" worktree=\"%s\" task=\"%s\" state=\"%s\">\n%s\n</agent>\nChanged in %s: %s"
            (plist-get data :agent) name
            (my/agent-helpers--attribute (plist-get data :task)) state
            (cond ((not (string-empty-p report)) report)
                  ((equal state "error")
                   "[It stopped on an error, without a report: its terminal says why]")
                  (t "[It stopped without a report: read its changes]"))
            (directory-file-name dir)
            (if files (string-join files ", ") "nothing"))))

;;; The tools

(defun my/worktrees-open (name agent task &optional caller)
  "Open worktree NAME and start AGENT there on TASK.
The user follows it in a workspace of its own.  Returns at once: the
agent's report comes later, as a message.

MCP Parameters:
  name - short name of the part, lowercase letters, digits and dashes,
      e.g. api-routes
  agent - who does it: codex, pi, pi-local (local model, file tools only)
      or claude
  task - the whole task, for an agent that knows nothing of this
      conversation: goal, files, constraints, how to check it
  caller - filled in for you, leave it out"
  (let* ((lead (my/worktrees--lead caller))
         (root (plist-get lead :root))
         (main (my/worktrees--main root))
         (dir (file-name-as-directory
               (expand-file-name name (concat (directory-file-name main) ".worktrees"))))
         (branch (concat "agents/" name)))
    (let ((case-fold-search nil))
      (unless (string-match-p "\\`[a-z0-9][a-z0-9-]\\{0,39\\}\\'" name)
        (error "Not a worktree name: %S.  Lowercase letters, digits and dashes, 40 at most" name)))
    (unless (member agent (my/available-project-agents))
      (error "No agent %S on this machine: %s" agent
             (string-join (my/available-project-agents) ", ")))
    (when (string-blank-p task)
      (error "Empty task"))
    (when (file-exists-p dir)
      (error "%s exists already: pick another name" (abbreviate-file-name dir)))
    (when (>= (length (my/worktrees--led root)) my/worktrees-max)
      (error "%d worktrees are open already, the most at a time: merge and close one first"
             my/worktrees-max))
    (let ((base (my/worktrees--snapshot root))
          data)
      (my/worktrees--git main "worktree" "add" "--quiet" "-b" branch
                         (directory-file-name dir) base)
      (condition-case err
          (progn
            (setq data (list :name name :agent agent :task task
                             :buffer (format "%s :: %s" (my/worktree-name dir) agent)
                             :lead (plist-get lead :target) :lead_root root
                             :base base :merged nil :awaiting t
                             :opened (float-time)))
            (my/worktrees--save dir data)
            (my/worktrees--exclude-report main)
            (my/worktrees--start dir data))
        ;; Nothing started: leave nothing behind, and say what failed
        (error (my/worktrees--delete main dir branch)
               (signal (car err) (cdr err)))))
    (my/worktrees--redraw)
    (format "Opened %s, %s at work there. Its report comes as a message once it stops: go on with something else, or end your turn; don't poll."
            (directory-file-name dir) agent)))

(defun my/worktrees--exclude-report (main)
  "Have git ignore the agents' reports in the repository at MAIN.
In its own info/exclude, not a file of the project's."
  (let ((file (expand-file-name ".git/info/exclude" main))
        (line (concat "/" my/worktrees-report)))
    (make-directory (file-name-directory file) t)
    (with-temp-buffer
      (when (file-exists-p file) (insert-file-contents file))
      (unless (member line (split-string (buffer-string) "\n"))
        (goto-char (point-max))
        (unless (bolp) (insert "\n"))
        (insert line "\n")
        (write-region nil nil file nil 'silent)))))

(defun my/worktrees--describe (data changes state)
  "Return CHANGES in the worktree of DATA, its agent in STATE, in words."
  (let ((files (length (plist-get changes :files)))
        (commits (or (plist-get changes :commits) 0)))
    (cond ((plist-get changes :error) (plist-get changes :error))
          ((null changes) nil)
          ((and (zerop files) (zerop commits))
           (if (or (null data) (plist-get data :merged)) "merged" "no changes"))
          (t (string-join
              (delq nil (list (format "%d file%s" files (if (= files 1) "" "s"))
                              ;; An agent's own commits are merged as files
                              (and (null data) (> commits 0)
                                   (format "%d commit%s" commits
                                           (if (= commits 1) "" "s")))
                              (and data (not (my/worktrees--busy-p state))
                                   "to merge")))
              " · ")))))

(defun my/worktrees-list (&optional caller)
  "List the worktrees you lead: agent, state, files changed, and the files
changed in several of them.

MCP Parameters:
  caller - filled in for you, leave it out"
  (let* ((lead (my/worktrees--lead caller))
         (led (my/worktrees--led (plist-get lead :root)))
         (changes (mapcar (lambda (item) (my/worktrees--changes (car item))) led)))
    (if (null led)
        "No worktrees open."
      (string-join
       (append
        (seq-mapn (lambda (item change)
                    (let* ((data (cdr item)) (state (my/worktrees--state data)))
                      (format "%s: %s, %s, %s\n  in %s%s" (plist-get data :name)
                              (plist-get data :agent) state
                              (my/worktrees--describe data change state)
                              (directory-file-name (car item))
                              (if-let* ((files (plist-get change :files)))
                                  (concat "\n  " (string-join files ", "))
                                ""))))
                  led changes)
        (mapcar (lambda (overlap)
                  (format "%s changed in several: %s" (car overlap)
                          (string-join (cdr overlap) ", ")))
                (my/worktrees--overlaps
                 (seq-mapn (lambda (item change)
                             (cons (plist-get (cdr item) :name) (plist-get change :files)))
                           led changes))))
       "\n"))))

(defun my/worktrees-message (name message &optional caller)
  "Send MESSAGE to the agent of worktree NAME: a correction, more to do.
It keeps its conversation, and reports again when done.

MCP Parameters:
  name - the worktree's name
  message - what to do, in full
  caller - filled in for you, leave it out"
  (let* ((dir (my/worktrees--find name caller))
         (data (my/worktrees--data dir))
         (state (my/worktrees--state data))
         (buffer (my/worktrees--terminal data)))
    (when (string-blank-p message)
      (error "Empty message"))
    (when (my/worktrees--busy-p state)
      (error "The agent of %s is %s: its report comes when it stops" name state))
    (if (and buffer (my/worktrees--app-p buffer))
        (let* ((target (list :kind "buffer" :buffer (buffer-name buffer)))
               (ready (my/agent-helpers-target-state target)))
          (unless (eq (car ready) 'ready)
            (error "The user is typing to the agent of %s: try again later" name))
          (my/worktrees--set dir :awaiting t :opened (float-time))
          (my/agent-helpers-paste target buffer
                                  (my/worktrees--from-lead message)))
      ;; Emacs restarted, or the agent quit: on its last conversation
      (when-let* ((old (get-buffer (plist-get data :buffer))))
        (my/worktrees--without-questions #'kill-buffer old))
      (my/worktrees--set dir :awaiting t :opened (float-time))
      (my/worktrees--start dir (append (list :message message)
                                       (my/worktrees--data dir))))
    (format "Sent. The report of %s comes as a message once it stops." name)))

(defun my/worktrees--merge-tree (root base ours theirs)
  "Merge commit THEIRS into OURS, BASE being where they part, in ROOT's
repository, touching no file.  Return (TREE CONFLICTS MESSAGES)."
  (pcase-let* ((`(,code ,out ,err)
                (my/worktrees--run root nil "merge-tree" "--write-tree" "--name-only"
                                   "--messages" (concat "--merge-base=" base)
                                   ours theirs)))
    (unless (memq code '(0 1))
      (error "git merge-tree failed: %s" err))
    ;; The tree, the files in conflict, an empty line, messages
    (let* ((lines (split-string out "\n"))
           (files (seq-take-while (lambda (line) (not (string-empty-p line)))
                                  (cdr lines))))
      (list (car lines)
            (and (eql code 1) (delete-dups files))
            (string-trim (string-join (nthcdr (1+ (length files)) lines) "\n"))))))

(defun my/worktrees--unsaved (root files)
  "Return those of FILES in ROOT you have open in Emacs with unsaved changes."
  (seq-filter (lambda (file)
                (when-let* ((buffer (find-buffer-visiting (expand-file-name file root))))
                  (buffer-modified-p buffer)))
              files))

(defun my/worktrees-merge (name &optional caller)
  "Bring the changes of worktree NAME into your folder, uncommitted.
Yours stay; where both changed the same lines, conflict markers are left
for you to resolve.  The worktree stays open, for close_worktree.

MCP Parameters:
  name - the worktree's name
  caller - filled in for you, leave it out"
  (let* ((dir (my/worktrees--find name caller))
         (data (my/worktrees--data dir))
         (root (plist-get data :lead_root))
         (state (my/worktrees--state data)))
    (when (my/worktrees--busy-p state)
      (error "The agent of %s is %s: merge once it stops" name state))
    (let* ((base (or (plist-get data :merged) (plist-get data :base)))
           (theirs (my/worktrees--snapshot dir))
           (ours (my/worktrees--snapshot root)))
      (if (equal (my/worktrees--tree root base) (my/worktrees--tree root theirs))
          (format "Nothing new to merge from %s." name)
        (pcase-let* ((`(,tree ,conflicts ,messages)
                      (my/worktrees--merge-tree root base ours theirs))
                     (files (split-string
                             (my/worktrees--git root "diff-tree" "-r" "--name-only" "-z"
                                                (my/worktrees--tree root ours) tree)
                             "\0" t))
                     (unsaved (my/worktrees--unsaved root files))
                     (patch (make-temp-file "worktrees-patch")))
          (when unsaved
            (delete-file patch)
            (error "The user has unsaved changes in Emacs to %s: ask them to save first"
                   (string-join unsaved ", ")))
          (unwind-protect
              (progn
                (my/worktrees--git root "diff-tree" "-r" "-p" "--binary" "--full-index"
                                   "--no-ext-diff" "--no-textconv" "--no-renames"
                                   (concat "--output=" patch)
                                   (my/worktrees--tree root ours) tree)
                ;; All or nothing: a file changed since the snapshot stops it
                (when files
                  (my/worktrees--git root "apply" "--whitespace=nowarn" patch)))
            (delete-file patch))
          (my/worktrees--set dir :merged theirs)
          (my/worktrees--redraw)
          (if conflicts
              (format "Merged %s into %s, with conflicts to resolve in: %s\n%s\nResolve them, run the tests, then close_worktree."
                      name root (string-join conflicts ", ") messages)
            (format "Merged %s into %s, uncommitted: %s\nReview it, run the tests, then close_worktree."
                    name root (if files (string-join files ", ")
                                "you had every change already"))))))))

(defun my/worktrees--unmerged-p (dir data)
  "Non-nil if the worktree of DATA at DIR holds changes not merged."
  (not (equal (my/worktrees--tree dir (or (plist-get data :merged) (plist-get data :base)))
              (my/worktrees--tree dir (my/worktrees--snapshot dir)))))

(defun my/worktrees--left-out (dir)
  "Return the files of the worktree at DIR that a merge leaves out.
Those `my/worktrees--stray-p' takes for no one's work, the report aside.
With its agent stopped no sandbox left them, so closing asks first."
  (seq-filter (lambda (file)
                (and (not (equal file my/worktrees-report))
                     (file-exists-p (expand-file-name file dir))
                     (my/worktrees--stray-p dir file)))
              (split-string (my/worktrees--git dir "ls-files" "--others"
                                               "--exclude-standard" "-z")
                            "\0" t)))

(defun my/worktrees--buffers (dir)
  "Return the buffers visiting files in DIR."
  (seq-filter (lambda (buffer)
                (when-let* ((file (buffer-file-name buffer)))
                  (file-in-directory-p file dir)))
              (buffer-list)))

(defun my/worktrees--without-questions (function &rest args)
  "Call FUNCTION with ARGS, killing terminals without asking.
The agent that called the tool would wait for an answer in Emacs."
  ;; ghostel asks from a hook local to each terminal, which binding
  ;; `kill-buffer-query-functions' wouldn't reach. Emacs's own question goes
  ;; alone: Doom keeps its scratch buffer alive from the same hook.
  (let ((ghostel-query-before-killing nil)
        (asks (memq #'process-kill-buffer-query-function
                    (default-value 'kill-buffer-query-functions))))
    (when asks
      (remove-hook 'kill-buffer-query-functions #'process-kill-buffer-query-function))
    (unwind-protect (apply function args)
      (when asks
        (add-hook 'kill-buffer-query-functions #'process-kill-buffer-query-function)))))

(defun my/worktrees--in-use (dir data)
  "Return the terminals of the worktree at DIR where the user runs something.
The one of the agent in DATA aside."
  (let ((prefix (concat (my/worktree-name dir) " :: ")))
    (seq-filter
     (lambda (name)
       (and (string-prefix-p prefix name)
            (not (equal name (plist-get data :buffer)))
            (with-current-buffer name
              (or (ghostel-command-running-p)
                  ;; Claude is the terminal's own program, not a command in it
                  (and (string-prefix-p "claude-ide" (or (my/terminal-role name) ""))
                       (process-live-p (get-buffer-process name)))))))
     (mapcar #'buffer-name (buffer-list)))))

(defun my/worktrees-close (name &optional caller)
  "Close worktree NAME once merged: its agent, workspace, folder, branch.
Refused while it holds changes you haven't merged, the user's included, or
files a merge leaves out, or while the user runs something there.

MCP Parameters:
  name - the worktree's name
  caller - filled in for you, leave it out"
  (let* ((dir (my/worktrees--find name caller))
         (data (my/worktrees--data dir))
         (state (my/worktrees--state data)))
    (when (my/worktrees--busy-p state)
      (error "The agent of %s is %s: its report comes when it stops" name state))
    (when (seq-some #'buffer-modified-p (my/worktrees--buffers dir))
      (error "The user has unsaved changes in %s: ask them" name))
    (when-let* ((terminals (my/worktrees--in-use dir data)))
      (error "The user is running something in %s: ask them"
             (string-join terminals ", ")))
    (when (my/worktrees--unmerged-p dir data)
      (error "%s holds changes made since you merged, or never merged: merge_worktree first.  To give them up, ask the user, who can remove it from the agents list" name))
    (when-let* ((files (my/worktrees--left-out dir)))
      (error "%s holds what merge_worktree leaves out, a repository of its own or an empty dotfile: %s.  Copy to your folder what you need, delete it there, then close"
             name (string-join files ", ")))
    (my/worktrees--remove dir data)
    (format "Closed %s." name)))

(defun my/worktrees--remove (dir data)
  "Remove the worktree of DATA at DIR, with its workspace and branch."
  (let ((main (my/worktrees--main dir))
        (workspace (my/worktree-name dir)))
    (when (+workspace-exists-p workspace)
      ;; Out of it first, to the lead's when it has one
      (when (equal workspace (+workspace-current-name))
        (let ((lead (file-name-nondirectory
                     (directory-file-name (plist-get data :lead_root)))))
          (+workspace-switch (if (+workspace-exists-p lead) lead +workspaces-main))
          (message "Worktree %s merged and closed" workspace)))
      (my/worktrees--without-questions #'+workspace-kill workspace))
    ;; Shown in another workspace too, they outlive this one
    (dolist (buffer (delq nil (cons (get-buffer (plist-get data :buffer))
                                    (my/worktrees--buffers dir))))
      (my/worktrees--without-questions #'kill-buffer buffer))
    (my/worktrees--delete main dir (concat "agents/" (plist-get data :name)))
    (setq my/worktrees--pending (delete dir my/worktrees--pending))
    (my/worktrees--redraw)))

(defun my/worktrees--delete (main dir branch)
  "Delete the worktree of MAIN at DIR, whatever it holds, and BRANCH."
  (my/worktrees--git main "worktree" "remove" "--force" (directory-file-name dir))
  (let ((trees (file-name-directory (directory-file-name dir))))
    (when (directory-empty-p trees)
      (delete-directory trees)))
  (my/worktrees--git main "branch" "--quiet" "-D" branch))

(defconst my/worktrees-mcp-tools
  '(("open_worktree" my/worktrees-open
     "Hand one part of a larger task to another agent (codex, pi, claude), in a git worktree of its own that starts from your folder as it is now, uncommitted changes included. The user follows it live in an Emacs workspace. First tell the user how you split the task, who does what and in which files, and wait for their agreement: once for the whole split. Its report comes back to you as a message.")
    ("list_worktrees" my/worktrees-list
     "List the worktrees you lead: agent, state, files changed, files changed in several of them.")
    ("message_worktree" my/worktrees-message
     "Send the agent of a worktree back to work, in the same conversation: a correction after your review, or more to do.")
    ("merge_worktree" my/worktrees-merge
     "Bring a worktree's changes into your folder, uncommitted, once its agent has stopped and you have reviewed them.")
    ("close_worktree" my/worktrees-close
     "Remove a merged worktree, its agent and workspace, once the tests pass in your folder. Refused while it holds unmerged changes."))
  "The tools for MCP clients: name, function, description.
lisp/emacs-tools.el serves them.  Not gptel's: it has no folder.")

;;; In the agents list

(defvar my/worktrees--status (make-hash-table :test #'equal)
  "Worktree root -> what changed in it, from `my/worktrees--parse-changes',
or (:error MESSAGE).")

(defvar my/worktrees--processes (make-hash-table :test #'equal)
  "Worktree root -> the process reading what changed in it.")

(defvar my/worktrees--shown nil
  "The worktrees in the list as last drawn.")

(defun my/worktrees--redraw ()
  "Redraw the agents list, with what changed read again."
  (my/agents--render)
  (my/worktrees--fetch))

(defun my/worktrees--fetch ()
  "Read what changed in the worktrees shown, in the background; then redraw.
On `my/agents-refresh-hook'.  One process at a time per worktree."
  (dolist (dir my/worktrees--shown)
    (when (and (file-directory-p dir)
               (not (process-live-p (gethash dir my/worktrees--processes))))
      (let ((out (generate-new-buffer " *worktree changes*"))
            (default-directory dir))
        (puthash
         dir
         (make-process
          :name "worktree-changes" :buffer out :noquery t :connection-type 'pipe
          :coding 'utf-8-unix
          :command (my/worktrees--changes-command dir)
          :sentinel
          (lambda (process _event)
            (unless (process-live-p process)
              (let* ((text (with-current-buffer out (buffer-string)))
                     (status (if (zerop (process-exit-status process))
                                 (my/worktrees--parse-changes dir text)
                               (list :error (concat "git: "
                                                    (car (split-string text "\n")))))))
                (kill-buffer out)
                (unless (equal status (gethash dir my/worktrees--status))
                  (puthash dir status my/worktrees--status)
                  (my/agents--render))))))
         my/worktrees--processes)))))

(defun my/worktrees--row (dir)
  "Return the agents list's row of the worktree at DIR, no agent in it."
  (let* ((data (my/worktrees--data dir))
         (buffer (and data (my/worktrees--terminal data))))
    (append (list :id (list 'worktree dir)
                  :state (if data (my/worktrees--state data) "none")
                  :workspace (or (my/worktree-name dir)
                                 (file-name-nondirectory (directory-file-name dir)))
                  :agent (or (plist-get data :agent) "")
                  :task (or (plist-get data :task) "")
                  :dir dir)
            (if buffer
                (list :buffer buffer)
              (list :visit (lambda () (my/worktrees-visit dir)))))))

(defun my/worktrees-visit (dir)
  "Go to the workspace of the worktree at DIR, opened as a project's."
  (let ((name (or (my/worktree-name dir)
                  (file-name-nondirectory (directory-file-name dir)))))
    (if (+workspace-exists-p name)
        (+workspace-switch name)
      (my/worktrees--open-workspace name dir)
      ;; Laid out on arrival, by `my/worktrees--lay-out-new-h'
      (+workspace-switch name))))

(defun my/worktrees--dismiss (dir)
  "Remove the worktree at DIR, once you confirm.
An agent's goes with what it holds; git refuses for one of yours that
holds changes, and its branch stays."
  (let* ((data (my/worktrees--data dir))
         (name (file-name-nondirectory (directory-file-name dir)))
         (unmerged (and data (my/worktrees--unmerged-p dir data)))
         (left-out (and data (my/worktrees--left-out dir)))
         (in-use (and data (my/worktrees--in-use dir data))))
    (when (yes-or-no-p
           (concat
            (when in-use
              (format "Something runs in %s. " (string-join in-use ", ")))
            (when left-out
              (format "Merging left out %s. " (string-join left-out ", ")))
            (cond (left-out (format "Remove worktree %s and LOSE that%s? " name
                                    (if unmerged ", and its unmerged changes" "")))
                  (unmerged (format "Remove worktree %s and LOSE its unmerged changes? " name))
                  (data (format "Remove worktree %s, all merged? " name))
                  (t (format "Remove worktree %s (its branch stays)? " name)))))
      (if data
          (my/worktrees--remove dir data)
        (my/worktrees--git (my/worktrees--main dir) "worktree" "remove"
                           (directory-file-name dir))
        (my/worktrees--redraw)))))

(defun my/worktrees--arrange (rows)
  "Return ROWS with every worktree under its project.
A row whose agent works in one gets :group, the project's name, :root,
its main worktree, :worktree, its name, and :info, what changed there.  A
worktree of a listed project with no agent in it gets a row."
  (let ((mains nil) (seen nil))
    (setq rows
          (mapcar
           (lambda (row)
             (let* ((root (and (plist-get row :dir)
                               (my/agents--root (plist-get row :dir))))
                    (main (and root (my/worktrees--main root))))
               (when main (cl-pushnew main mains :test #'equal))
               (cond ((or (null root) (equal root main)) row)
                     ;; A helper working there: under the project, as itself
                     ((plist-get row :helper)
                      (append (my/worktrees--place root main) row))
                     (t (push root seen)
                        (my/worktrees--decorate row root main)))))
           rows))
    (dolist (main mains)
      (dolist (dir (my/worktrees--all main))
        (unless (member dir seen)
          (push dir seen)
          (setq rows (append rows (list (my/worktrees--decorate
                                         (my/worktrees--row dir) dir main)))))))
    (setq my/worktrees--shown seen)
    rows))

(defun my/worktrees--place (_root main)
  "Return the keys that put a row under the project at MAIN."
  (list :group (file-name-nondirectory (directory-file-name main)) :root main))

(defun my/worktrees--decorate (row root main)
  "Return ROW as that of the worktree at ROOT of the project at MAIN."
  (append (my/worktrees--place root main)
          (list :worktree (file-name-nondirectory (directory-file-name root))
                :info (my/worktrees--describe (my/worktrees--data root)
                                              (gethash root my/worktrees--status)
                                              (plist-get row :state))
                :dismiss (lambda () (my/worktrees--dismiss root)))
          row))

(defun my/worktrees--notes (members)
  "Return a line for each file changed in several worktrees of MEMBERS,
the rows of a project."
  (mapcar (lambda (overlap)
            (format "⚠ %s: %s" (string-join (cdr overlap) ", ") (car overlap)))
          (my/worktrees--overlaps
           (seq-keep (lambda (row)
                       (when (plist-get row :worktree)
                         (cons (plist-get row :worktree)
                               (plist-get (gethash (my/agents--root (plist-get row :dir))
                                                   my/worktrees--status)
                                          :files))))
                     members))))

(add-to-list 'my/agents-arrange-functions #'my/worktrees--arrange)
(add-to-list 'my/agents-group-note-functions #'my/worktrees--notes)
(add-hook 'my/agents-refresh-hook #'my/worktrees--fetch)
