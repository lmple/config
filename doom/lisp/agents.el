;;; lisp/agents.el -*- lexical-binding: t; -*-

;; C-c o a: every coding agent, what it's doing and whether it waits for you,
;; with RET to jump to it.  Every agent runs in a ghostel buffer of its own,
;; Emacs's Claude (claude-code-ide) or pi and Codex in a terminal, and reports
;; to it: ghostel keeps the state it reports (OSC 7501) in
;; `ghostel-program-status': working, blocked (a permission or a question),
;; done, idle, with what it's doing.
;; Helpers (lisp/agent-helpers.el) and gptel's chats (lisp/llm-chats.el) add
;; theirs through `my/agents-row-functions'.  The list counts them all on its
;; first line, then groups them by project, with a tag for each state and the
;; time spent in it.  Each project's heading says what its agents left for you
;; to review: its uncommitted files and unpushed commits, from git, with
;; RET there opening magit.

(require 'json)
(require 'text-property-search)
(declare-function nerd-icons-mdicon "nerd-icons")
(declare-function nerd-icons-codicon "nerd-icons")
(declare-function nerd-icons-devicon "nerd-icons")
(declare-function nerd-icons-sucicon "nerd-icons")
;; lisp/terminals.el, loaded first
(declare-function my/terminal-role "terminals")
(declare-function my/agent-tabs-show "agent-tabs")

(declare-function magit-status-setup-buffer "magit-status")

;; Defined by ghostel, which loads later: declared so the reads below are of
;; the buffer-local values, not lexical bindings
(defvar ghostel-program-status)
(defvar ghostel-title)
(declare-function ghostel-buffer-list "ghostel")
;; Doom's :ui workspaces
(declare-function +workspace-list-names "autoload/workspaces")
(declare-function +workspace-switch "autoload/workspaces")
(declare-function +workspace-current-name "autoload/workspaces")
(defvar +workspaces-main)

(defvar my/agents-refresh-seconds 3
  "Seconds between refreshes of the agents buffer while it is shown.")

(defconst my/agents-buffer-name "*agents*")

(defvar my/agents-header-functions nil
  "Functions called with the time of a redraw, each returning text to show
under the list's summary, one line or more, or nil.  The list redraws every
few seconds: they should show what they have, not read it then.")

(defvar my/agents--timer nil
  "The timer refreshing the agents buffer while it exists.")

(defvar my/agents--render-pending nil
  "Non-nil while a render requested by a status change is scheduled.")

(defun my/agents--terminals ()
  "Return the ghostel buffers, none while ghostel isn't loaded."
  (and (fboundp 'ghostel-buffer-list) (ghostel-buffer-list)))

(defun my/agents--project (buffer)
  "Return the project of a \"<project> :: NAME\" BUFFER, or nil."
  ;; Greedy, like `my/terminal-role': a project name may hold \" :: \"
  (let ((name (buffer-name buffer)))
    (and (string-match "\\`\\(.*\\) :: .+\\'" name)
         (match-string 1 name))))

;; How each kind of state looks: a tag in the list, a count in its summary
(defgroup my/agents nil
  "The agents list, C-c o a."
  :group 'tools)

(defface my/agents-waiting '((t :inherit error :weight bold))
  "An agent waiting for you, in the agents list."
  :group 'my/agents)
(defface my/agents-done '((t :inherit success))
  "An agent done (or failed) that you haven't looked at, in the agents list."
  :group 'my/agents)
(defface my/agents-working '((t :inherit warning))
  "A working agent, in the agents list."
  :group 'my/agents)
(defface my/agents-idle '((t :inherit shadow))
  "An idle agent, or one that reports nothing, in the agents list."
  :group 'my/agents)
(defface my/agents-failed '((t :inherit error :weight bold))
  "An agent that failed, in the agents list."
  :group 'my/agents)
(defface my/agents-project '((t :inherit font-lock-function-name-face :weight bold))
  "A project's heading in the agents list."
  :group 'my/agents)
(defface my/agents-git '((t :inherit font-lock-comment-face))
  "A project's git status, on its heading in the agents list."
  :group 'my/agents)
(defface my/agents-rule '((t :inherit shadow :strike-through t))
  "The thin line after a project's heading, in the agents list."
  :group 'my/agents)
(defface my/agents-claude '((t :foreground "#d97757"))
  "Claude's logo, in Claude's own coral whatever the theme."
  :group 'my/agents)

(defvar my/agents-row-functions
  (list #'my/agents--ghostel-rows)
  "Functions returning the agents list's rows, each a list of plists.
A row has :id (the same agent's across refreshes), :state, :workspace
\(its project), :agent and :task.  Optionally :buffer (where RET goes),
:dir (the directory it works in, whose repository's status its project's
heading shows), :helper (non-nil for a helper, lisp/agent-helpers.el),
:worktree (its worktree's name, shown instead of the agent's), :group and
:root (the project it is listed under and that one's repository, when not
its own), :info (shown before the task), :since (when it entered its
state, when the source knows), :session (a function returning a helper's
session, or nil) and :visit (a function RET calls instead).")

(defvar my/agents-arrange-functions nil
  "Functions given all the rows, each returning them changed or completed.
lisp/worktrees.el puts the worktrees under their project.")

(defvar my/agents-group-note-functions nil
  "Functions given a project's rows, each returning lines to show below them.")

(defvar my/agents-refresh-hook nil
  "Run when the list refreshes, to read in the background what it shows.")

(defvar my/agents--since (make-hash-table :test #'equal)
  "Row ID -> (STATE . TIME): when each agent entered the state it is in.")

(defun my/agents--rank (state)
  "Return STATE's place in the list: what needs you first."
  (cond ((string-prefix-p "waiting" state) 0)
        ((member state '("done" "error" "undelivered")) 1)
        ((member state '("working" "starting")) 2)
        ;; A worktree nobody works in
        ((equal state "none") 4)
        (t 3)))

(defun my/agents--bucket (state)
  "Return the kind of STATE: waiting, done, working or idle."
  (nth (my/agents--rank state) '("waiting" "done" "working" "idle" "idle")))

(defun my/agents--face (state)
  "Return the face STATE is shown in."
  (if (equal state "error")
      'my/agents-failed
    (intern (concat "my/agents-" (my/agents--bucket state)))))

(defun my/agents--tag (state)
  "Return STATE as a readout of fixed width: [WAIT], [DONE], [ RUN] or
[IDLE] for its kind, [FAIL] for an error, [ -- ] for no agent."
  (cond ((equal state "error") "[FAIL]")
        ((equal state "none") "[ -- ]")
        (t (pcase (my/agents--bucket state)
             ("waiting" "[WAIT]") ("done" "[DONE]") ("working" "[ RUN]")
             (_ "[IDLE]")))))

(defun my/agents--detail (state)
  "Return what STATE says beyond its tag, or nil: why an agent waits
\(\"waiting: permission\"), an agent not started yet, a helper's
undelivered report."
  (cond ((string-prefix-p "waiting: " state) (substring state 9))
        ((member state '("undelivered" "starting")) state)))

(defun my/agents--track (table id state now)
  "Return when agent ID entered STATE, as a float time.
TABLE maps IDs to (STATE . TIME); a STATE other than the one recorded
starts now, at NOW."
  (let ((known (gethash id table)))
    (if (equal (car known) state)
        (cdr known)
      (puthash id (cons state now) table)
      now)))

(defun my/agents--age (seconds)
  "Return SECONDS as a short age: 45s, 12m, 3h or 2d."
  (let ((s (max 0 (floor seconds))))
    (cond ((< s 60) (format "%ds" s))
          ((< s 3600) (format "%dm" (/ s 60)))
          ((< s 86400) (format "%dh" (/ s 3600)))
          (t (format "%dd" (/ s 86400))))))

(defun my/agents--summary (rows)
  "Return the summary line of ROWS: how many agents in each state, helpers."
  (let* ((rows (seq-remove (lambda (row) (equal (plist-get row :state) "none")) rows))
         (agents (seq-remove (lambda (row) (plist-get row :helper)) rows))
         (helpers (- (length rows) (length agents)))
         (parts
          (append
           (delq nil
                 (mapcar
                  (lambda (bucket)
                    (let ((n (seq-count (lambda (row)
                                          (equal (my/agents--bucket
                                                  (plist-get row :state))
                                                 bucket))
                                        agents)))
                      (and (> n 0)
                           (propertize (format "%d %s" n bucket)
                                       'face (intern (concat "my/agents-"
                                                             bucket))))))
                  '("waiting" "done" "working" "idle")))
           (and (> helpers 0)
                (list (format "%d helper%s" helpers
                              (if (= helpers 1) "" "s")))))))
    (if parts (string-join parts " · ") "No agents running")))

(defun my/agents--row< (a b)
  "Non-nil if row A comes before row B in its project: its agents, then its
worktrees, then helpers; in each, what needs you first."
  (let* ((kind (lambda (row) (cond ((plist-get row :helper) 2)
                                   ((plist-get row :worktree) 1)
                                   (t 0))))
         (ka (list (funcall kind a) (my/agents--rank (plist-get a :state))))
         (kb (list (funcall kind b) (my/agents--rank (plist-get b :state)))))
    (or (< (car ka) (car kb))
        (and (= (car ka) (car kb)) (< (cadr ka) (cadr kb))))))

(defun my/agents--group (rows)
  "Return ROWS grouped by project, as ((PROJECT . ROWS) ...).
The project with the most urgent agent comes first, ties by name; in each,
agents before their helpers, what needs you first.  Sorting is stable, so
rows otherwise keep the order they came in."
  (let ((groups (mapcar (lambda (group)
                          (cons (car group)
                                (sort (copy-sequence (cdr group))
                                      #'my/agents--row<)))
                        (seq-group-by (lambda (row)
                                        (or (plist-get row :group)
                                            (plist-get row :workspace) ""))
                                      rows))))
    (sort groups
          (lambda (a b)
            (let ((ra (seq-min (mapcar (lambda (row)
                                         (my/agents--rank (plist-get row :state)))
                                       (cdr a))))
                  (rb (seq-min (mapcar (lambda (row)
                                         (my/agents--rank (plist-get row :state)))
                                       (cdr b)))))
              (if (= ra rb) (string< (car a) (car b)) (< ra rb)))))))

(defun my/agents--claude-state (record)
  "Return the state shown for ghostel status RECORD, a plist or nil."
  (pcase (plist-get record :state)
    ('blocked (if-let* ((kind (plist-get record :kind)))
                  (format "waiting: %s" kind)
                "waiting"))
    ('working "working")
    ('done "done")
    ('error "error")
    (_ "idle")))

(defun my/agents--claude-buffer-state ()
  "Return the state of the claude-code-ide session in this buffer."
  (my/agents--claude-state
   (cdr (assoc "" (bound-and-true-p ghostel-program-status)))))

(defun my/agents--ghostel-rows ()
  "Return a row for every agent reporting to its own ghostel buffer.
Every claude-code-ide session, even before its first report, and any
terminal whose program reports a state, named by the app it reports
\(pi, codex).  A shell reports nothing, so it isn't listed."
  (delq nil
        (mapcar
         (lambda (buffer)
           (with-current-buffer buffer
             (let* ((role (my/terminal-role (buffer-name buffer)))
                    (record (cdr (assoc "" (bound-and-true-p
                                            ghostel-program-status))))
                    (agent (if (and role (string-prefix-p "claude-ide" role))
                               role
                             (plist-get record :app)))
                    (msg (plist-get record :msg)))
               (when agent
                 (list :id buffer
                       :state (my/agents--claude-state record)
                       :workspace (my/agents--project buffer)
                       :agent agent
                       ;; What it does, else the session's name
                       :task (if (and msg (not (string-empty-p msg)))
                                 msg
                               (or (bound-and-true-p ghostel-title) ""))
                       :buffer buffer
                       :dir default-directory)))))
         (my/agents--terminals))))

(defun my/agents--rows (now)
  "Return every agent's row, each with :since, the time in state at NOW.
Times are tracked here, since no source keeps them: a Claude session's
from its status changes (`my/agents--status-changed'), a helper's from
when this list first saw its state.  Gone agents are forgotten."
  (let* ((rows (seq-reduce (lambda (rows arrange) (funcall arrange rows))
                           my/agents-arrange-functions
                           (apply #'append (mapcar #'funcall my/agents-row-functions))))
         (ids (mapcar (lambda (row) (plist-get row :id)) rows)))
    (maphash (lambda (id _)
               (unless (member id ids)
                 (remhash id my/agents--since)))
             my/agents--since)
    (mapcar (lambda (row)
              (if (plist-get row :since)
                  row
                (append (list :since (my/agents--track
                                      my/agents--since (plist-get row :id)
                                      (plist-get row :state) now))
                        row)))
            rows)))

;;; Each project's git status

(defvar my/agents--git (make-hash-table :test #'equal)
  "Repository root -> its status, from `my/agents--parse-git-status'.")

(defvar my/agents--git-processes (make-hash-table :test #'equal)
  "Repository root -> the git process reading its status.")

(defvar my/agents--shown-roots nil
  "The repositories of the projects in the list as last drawn.")

(defun my/agents--roots ()
  "Return the repositories of the projects in the list as last drawn."
  my/agents--shown-roots)

(defun my/agents--root (dir)
  "Return the root of the git repository DIR is in, or nil.
A worktree's own root, since its .git is a file: its status is its own."
  (unless (file-remote-p dir)
    (when-let* ((top (locate-dominating-file dir ".git")))
      (file-name-as-directory (expand-file-name top)))))

(defun my/agents--group-root (rows)
  "Return the repository of the first of ROWS whose directory is in one.
A worktree's row says its project's."
  (seq-some (lambda (row)
              (or (plist-get row :root)
                  (when-let* ((dir (plist-get row :dir)))
                    (my/agents--root dir))))
            rows))

(defun my/agents--parse-git-status (output)
  "Return OUTPUT of `git status --porcelain=v2 --branch' as a plist.
:changed, the files changed or untracked; :branch, \"(detached)\" for a
detached HEAD; :upstream, nil for none; :ahead, the commits not pushed to
it, nil without an upstream or when it is gone."
  (let ((changed 0) branch upstream ahead)
    (dolist (line (split-string output "\n" t))
      (cond ((string-prefix-p "# branch.head " line)
             (setq branch (substring line 14)))
            ((string-prefix-p "# branch.upstream " line)
             (setq upstream (substring line 18)))
            ((string-match "\\`# branch\\.ab \\+\\([0-9]+\\) " line)
             (setq ahead (string-to-number (match-string 1 line))))
            ((string-prefix-p "#" line))
            (t (setq changed (1+ changed)))))
    (list :changed changed :branch branch :upstream upstream :ahead ahead)))

(defun my/agents--git-summary (status)
  "Return git STATUS as its project's heading says it, or nil when there
is nothing to review: no changes, every commit pushed."
  (when status
    (if-let* ((error (plist-get status :error)))
        (format "git: %s" error)
      (let* ((changed (plist-get status :changed))
             (ahead (plist-get status :ahead))
             (parts (delq nil
                          (list (and (> changed 0) (format "%d changed" changed))
                                (cond ((equal (plist-get status :branch) "(detached)")
                                       "detached")
                                      ((not (plist-get status :upstream))
                                       "no upstream")
                                      ((not ahead) "upstream gone")
                                      ((> ahead 0) (format "%d unpushed" ahead)))))))
        (and parts (string-join parts " · "))))))

(defun my/agents--git-fetch (roots)
  "Read the status of each repository in ROOTS in the background, then redraw.
One git at a time per repository.  --no-optional-locks, so reading every
few seconds never takes the index lock from an agent's own git."
  (dolist (root roots)
    (unless (process-live-p (gethash root my/agents--git-processes))
      ;; From home, not the current buffer's folder: that may be deleted, as a
      ;; closed worktree's is, and no process starts in one that is
      (let ((default-directory (expand-file-name "~/"))
            (out (generate-new-buffer " *agents git*"))
            (err (generate-new-buffer " *agents git stderr*")))
        (puthash
         root
         (make-process
          :name "agents-git"
          :buffer out
          :stderr err
          :command (list "git" "--no-optional-locks" "-C" root
                         "status" "--porcelain=v2" "--branch")
          :connection-type 'pipe
          :noquery t
          :sentinel
          (lambda (process _event)
            (unless (process-live-p process)
              (unwind-protect
                  (let ((status
                         (if (zerop (process-exit-status process))
                             (with-current-buffer out
                               (my/agents--parse-git-status (buffer-string)))
                           ;; Said on the heading: a status missing for no
                           ;; reason would pass for a clean one
                           (list :error
                                 (with-current-buffer err
                                   (car (split-string (buffer-string) "\n" t
                                                      "[ \t]+")))))))
                    (unless (equal status (gethash root my/agents--git))
                      (puthash root status my/agents--git)
                      (my/agents--render)))
                (kill-buffer out)
                (kill-buffer err)))))
         my/agents--git-processes)))))

(defun my/agents--logo (agent &rest args)
  "Return the logo of AGENT, named as \"claude-ide\" or \"pi-local #ab12\".
Claude's real one, in its coral (Nerd Fonts' nf-cod-claude); Codex's,
OpenAI's; pi has none in any icon font, so its π; gptel has none
either, so Emacs's, where it lives.  Nil for anything else.  ARGS are
nerd-icons' :height, :v-adjust and :face, taking precedence."
  (require 'nerd-icons)
  (cond ((string-prefix-p "claude" agent)
         (apply #'nerd-icons-codicon "nf-cod-claude"
                (append args '(:face my/agents-claude))))
        ((string-prefix-p "codex" agent)
         (apply #'nerd-icons-codicon "nf-cod-openai" args))
        ((string-prefix-p "pi" agent)
         (apply #'nerd-icons-mdicon "nf-md-pi" args))
        ((string-prefix-p "gptel" agent)
         (apply #'nerd-icons-sucicon "nf-custom-emacs" args))))

(defun my/agents--icon (row)
  "Return the icon of ROW's agent, a space for an unknown one."
  (or (my/agents--logo (or (plist-get row :agent) "")) " "))

(defun my/agents--terminal-agent ()
  "Return the name of the agent in this terminal buffer, nil for a shell.
A Claude session by its buffer's name, any other by the app reporting to
it."
  (let ((role (my/terminal-role (buffer-name)))
        (app (plist-get (cdr (assoc "" (bound-and-true-p ghostel-program-status)))
                        :app)))
    (if (and role (string-prefix-p "claude-ide" role))
        role
      app)))

(defun my/agents--terminal-icon (icon-for-mode mode &rest args)
  "Give a terminal the logo of its agent, a shell a terminal's icon.
Around `nerd-icons-icon-for-mode' (ICON-FOR-MODE, MODE, ARGS), which the
mode line and the tabs ask in the buffer itself: ghostel-mode has no icon
of its own, and one per mode couldn't tell an agent from a shell."
  (if (and (eq mode major-mode) (provided-mode-derived-p mode 'ghostel-mode))
      (or (apply #'my/agents--logo (or (my/agents--terminal-agent) "") args)
          (apply #'nerd-icons-devicon "nf-dev-terminal" args))
    (apply icon-for-mode mode args)))

(with-eval-after-load 'nerd-icons
  (advice-add 'nerd-icons-icon-for-mode :around #'my/agents--terminal-icon))

(declare-function doom-modeline-update-buffer-file-icon "doom-modeline-segments")

(defun my/agents--refresh-icon ()
  "Redraw this buffer's mode line icon, which doom-modeline keeps until
the mode changes, after its agent changed."
  (when (fboundp 'doom-modeline-update-buffer-file-icon)
    (doom-modeline-update-buffer-file-icon)))

(defconst my/agents-name-width 20
  "Most columns an agent's name takes in the list; a longer one is cut.")

(defun my/agents--name (row)
  "Return the name ROW is listed by: its worktree's, else its agent's."
  (or (plist-get row :worktree) (plist-get row :agent) ""))

(defun my/agents--name-width (rows)
  "Return the columns the names of ROWS take: the longest, at most
`my/agents-name-width'.  Not always the most: below treemacs the list
has about 35 columns, and a fixed 20 pushed the state out of sight."
  (min my/agents-name-width
       (apply #'max 0 (mapcar (lambda (row) (string-width (my/agents--name row)))
                              rows))))

(defun my/agents--line (row now &optional name-width)
  "Return ROW as a line of the list, without the newline, at time NOW.
The agent's name is padded or cut to NAME-WIDTH columns, by default
`my/agents-name-width'."
  (let* ((state (plist-get row :state))
         (since (plist-get row :since))
         (face (my/agents--face state))
         (detail (my/agents--detail state))
         (task (replace-regexp-in-string "[\n\t]+" " "
                                         (or (plist-get row :task) ""))))
    (concat "  "
            (if (or (plist-get row :helper) (plist-get row :worktree)) "↳ " "  ")
            (my/agents--icon row) " "
            (truncate-string-to-width (my/agents--name row)
                                      (or name-width my/agents-name-width) nil ?\s)
            " "
            (propertize (my/agents--tag state)
                        'face (list :inherit face :weight 'bold))
            " "
            (string-pad (if since (my/agents--age (- now since)) "") 4 nil t)
            "  "
            (if detail (concat (propertize detail 'face face) " · ") "")
            (if-let* ((info (plist-get row :info)))
                (concat (propertize info 'face 'my/agents-git) " · ")
              "")
            task)))

(defun my/agents--insert (rows now)
  "Insert the summary of ROWS, then ROWS grouped by project, at time NOW.
Each row's line carries the row as its `my/agents-row' property; each
project's heading carries its repository's root as `my/agents-root',
when it has one, and the project as `my/agents-project'."
  (insert " " (my/agents--summary rows) "\n")
  (dolist (header my/agents-header-functions)
    (when-let* ((text (funcall header now)))
      (dolist (line (split-string text "\n"))
        (insert " " line "\n"))))
  (setq my/agents--shown-roots nil)
  (let ((name-width (my/agents--name-width rows)))
    (pcase-dolist (`(,project . ,members) (my/agents--group rows))
      (let* ((root (my/agents--group-root members))
             (git (and root (my/agents--git-summary
                             (gethash root my/agents--git)))))
        (when root
          (push root my/agents--shown-roots))
        (insert "\n"
                (propertize
                 (concat " "
                         (propertize (upcase (if (string-empty-p project)
                                                 "elsewhere"
                                               project))
                                     'face 'my/agents-project)
                         (if git (concat " " (propertize git 'face 'my/agents-git)) "")
                         " "
                         ;; A rule to the window's edge, however wide
                         (propertize " " 'display '(space :align-to (- right 1))
                                     'face 'my/agents-rule)
                         "\n")
                 'my/agents-root root
                 'my/agents-project project)))
      (dolist (row members)
        (insert (propertize (concat (my/agents--line row now name-width) "\n")
                            'my/agents-row row)))
      (dolist (note (seq-mapcat (lambda (fn) (funcall fn members))
                                my/agents-group-note-functions))
        (insert "    " (propertize note 'face 'my/agents-working) "\n")))))

(defun my/agents--id-at (pos)
  "Return the ID of the row at POS, or nil."
  (plist-get (get-text-property pos 'my/agents-row) :id))

(defun my/agents--row-position (id)
  "Return where the row of ID starts in this buffer, or nil."
  (and id
       (save-excursion
         (goto-char (point-min))
         (when-let* ((match (text-property-search-forward
                             'my/agents-row id
                             (lambda (id row)
                               (and row (equal id (plist-get row :id)))))))
           (prop-match-beginning match)))))

(defun my/agents--first-row ()
  "Return where the first row starts in this buffer, or nil."
  (let ((pos (next-single-property-change (point-min) 'my/agents-row)))
    (and pos (get-text-property pos 'my/agents-row) pos)))

(defun my/agents--replace (source)
  "Make this buffer read as buffer SOURCE, touching only what differs.
Erasing it instead would send every cursor and sideways scroll back to the
start of its line.  The properties are copied after, since text that reads
the same keeps its old ones."
  (let ((inhibit-read-only t))
    (replace-region-contents (point-min) (point-max) source)
    (dolist (interval (with-current-buffer source
                        (object-intervals (current-buffer))))
      (pcase-let ((`(,start ,end ,properties) interval))
        (set-text-properties (+ (point-min) start) (+ (point-min) end)
                             properties)))))

(defun my/agents--spot (pos)
  "Return POS as (ID . COLUMN): the row it is in, if any, and how far along."
  (save-excursion
    (goto-char pos)
    (cons (my/agents--id-at pos) (- pos (line-beginning-position)))))

(defun my/agents--spot-position (spot pos)
  "Return where SPOT is after a redraw that left its cursor at POS.
That is POS, unless its row moved: then the same column there.  The first
row when its row is gone."
  (pcase-let ((`(,id . ,column) spot))
    (if (or (null id) (equal id (my/agents--id-at pos)))
        pos
      (if-let* ((row (my/agents--row-position id)))
          (save-excursion
            (goto-char row)
            (min (+ row column) (line-end-position)))
        (or (my/agents--first-row) (point-min))))))

(defun my/agents--render ()
  "Redraw the agents buffer, if it exists, from what is known now.
Point, in the buffer and in each window showing it, stays on the same
agent, as far along its line; on the first one when the buffer was empty."
  (setq my/agents--render-pending nil)
  (when-let* ((buffer (get-buffer my/agents-buffer-name)))
    (with-current-buffer buffer
      (let ((empty (= (point-min) (point-max)))
            (here (my/agents--spot (point)))
            (spots (mapcar (lambda (window)
                             (cons window (my/agents--spot (window-point window))))
                           (get-buffer-window-list buffer nil t)))
            (now (float-time)))
        (with-temp-buffer
          (my/agents--insert (my/agents--rows now) now)
          (let ((source (current-buffer)))
            (with-current-buffer buffer (my/agents--replace source))))
        (goto-char (if empty
                       (or (my/agents--first-row) (point-min))
                     (my/agents--spot-position here (point))))
        (pcase-dolist (`(,window . ,spot) spots)
          (let ((pos (window-point window)))
            (set-window-point
             window (if empty (point) (my/agents--spot-position spot pos)))))))))

(defun my/agents-refresh ()
  "Refresh the agents buffer: Emacs's agents now, each project's git status
when it answers."
  (interactive)
  (my/agents--render)
  (my/agents--git-fetch (my/agents--roots))
  (run-hooks 'my/agents-refresh-hook))

(defun my/agents--tick ()
  "Refresh the agents buffer while it is shown; stop once it is gone."
  (cond ((not (get-buffer my/agents-buffer-name))
         (cancel-timer my/agents--timer)
         (setq my/agents--timer nil))
        ((get-buffer-window my/agents-buffer-name t)
         (my/agents-refresh))))

(defun my/agents--status-changed (id _old _new)
  "Note when a Claude session's state changes, and redraw the list soon.
On `ghostel-program-status-functions', which runs on terminal output with
the terminal current, so this stays cheap: the time is noted even while
the list is hidden, so its time in state is right when it shows, and only
one redraw is scheduled however many changes come in."
  (when (equal id "")
    (my/agents--track my/agents--since (current-buffer)
                      (my/agents--claude-buffer-state) (float-time))
    (my/agents--refresh-icon))
  (when (and (not my/agents--render-pending)
             (get-buffer-window my/agents-buffer-name t))
    (setq my/agents--render-pending t)
    (run-with-idle-timer 0.2 nil #'my/agents--render)))

;; After ghostel-status: adding to its hook before the defcustom runs would
;; replace the hook's default functions, the mode line and notifications.
(with-eval-after-load 'ghostel-status
  (add-hook 'ghostel-program-status-functions #'my/agents--status-changed))

(defun my/agents--go-to (buffer &optional project)
  "Show agent BUFFER in PROJECT's workspace and select it.
PROJECT is by default the one a terminal's name says.  Doom names a
project's workspace after it, as the terminals' buffers are; a buffer
with no such workspace is shown where you are.  It goes to the window it is
in, else to the one the agents share (`my/agent-tabs-show')."
  (let ((workspace (or project (my/agents--project buffer))))
    (when (and workspace (member workspace (+workspace-list-names)))
      (+workspace-switch workspace))
    (if-let* ((window (get-buffer-window buffer)))
        (select-window window)
      (unless (my/agent-tabs-show buffer)
        ;; Not in the side column (the list, treemacs): those are dedicated,
        ;; which the most recently used window found here never is
        (when (window-parameter nil 'window-side)
          (select-window (or (get-mru-window (selected-frame)) (selected-window))))
        (switch-to-buffer buffer)))))

(defun my/agents--leave-list ()
  "Close the list's window if it was shown only for a jump.
main keeps the list on screen, and so does the side column of every other
workspace.  Shown anywhere else, it was for the jump only, so it goes, and
the layout left behind doesn't keep it."
  (unless (or (equal (+workspace-current-name) +workspaces-main)
              (window-parameter nil 'window-side))
    (quit-window)))

(defun my/agents--go-to-workspace (project)
  "Switch to PROJECT's workspace if it is open, outside the side column."
  (when (member project (+workspace-list-names))
    (+workspace-switch project))
  (when (window-parameter nil 'window-side)
    (select-window (or (get-mru-window (selected-frame)) (selected-window)))))

(defun my/agents--magit (project root)
  "Open magit's status of ROOT in PROJECT's workspace, outside the side column."
  (my/agents--go-to-workspace project)
  (magit-status-setup-buffer root))

(defun my/agents--visit-row (row)
  "Jump to ROW's agent, in its project's workspace.
A row with its own way there (a helper's) takes it."
  (let ((buffer (plist-get row :buffer)))
    (cond ((plist-get row :visit) (funcall (plist-get row :visit)))
          ((buffer-live-p buffer)
           (my/agents--leave-list)
           (my/agents--go-to buffer (plist-get row :workspace)))
          (t (user-error "This agent's buffer is gone")))))

(defun my/agents-visit ()
  "Jump to the agent on this line, in its project's workspace.
On a project's heading, open magit's status of its repository, to review
what its agents did."
  (interactive)
  (let ((row (get-text-property (point) 'my/agents-row))
        (root (get-text-property (point) 'my/agents-root))
        (project (get-text-property (point) 'my/agents-project)))
    (cond (row (my/agents--visit-row row))
          (root (my/agents--leave-list)
                (my/agents--magit project root))
          (project (user-error "This project isn't in a git repository"))
          (t (user-error "No agent on this line")))))

(defun my/agents-dismiss ()
  "Drop the row on this line, if it can be: a helper's undelivered report,
a worktree."
  (interactive)
  (let ((row (or (get-text-property (point) 'my/agents-row)
                 (user-error "No agent on this line"))))
    (funcall (or (plist-get row :dismiss)
                 (user-error "Only a helper's report or a worktree can be dropped")))))

(defun my/agents--step (direction)
  "Move to the next row in DIRECTION, 1 or -1, if there is one."
  (let ((pos (save-excursion
               (forward-line direction)
               (while (and (not (get-text-property (point) 'my/agents-row))
                           (not (if (> direction 0) (eobp) (bobp))))
                 (forward-line direction))
               (and (get-text-property (point) 'my/agents-row) (point)))))
    (if pos
        (goto-char pos)
      (message "No more agents"))))

(defun my/agents-next-row ()
  "Move to the next agent in the list."
  (interactive)
  (my/agents--step 1))

(defun my/agents-previous-row ()
  "Move to the previous agent in the list."
  (interactive)
  (my/agents--step -1))

(defvar-keymap my/agents-mode-map
  :parent special-mode-map
  "RET" #'my/agents-visit
  "n" #'my/agents-next-row
  "p" #'my/agents-previous-row
  "k" #'my/agents-dismiss)

(define-derived-mode my/agents-mode special-mode "Agents"
  "The coding agents by project: what they do, for how long, which wait.
The first line counts them; then each project, the one with the most
urgent agent first, lists its agents and their helpers, a tag for the
state and the time in it.
\\<my/agents-mode-map>\\[my/agents-visit] jumps to one, \\[my/agents-next-row] and \\[my/agents-previous-row] move between them,
\\[my/agents-dismiss] drops a helper's report that has no agent to go to,
\\[revert-buffer] refreshes now."
  (setq truncate-lines t)
  (hl-line-mode +1)
  (setq-local revert-buffer-function (lambda (&rest _) (my/agents-refresh))))

(defun my/agents-buffer ()
  "Return the agents buffer, created and refreshing, its list up to date.
Refreshed every `my/agents-refresh-seconds' while it is shown."
  (let ((buffer (get-buffer-create my/agents-buffer-name)))
    (with-current-buffer buffer
      (unless (derived-mode-p 'my/agents-mode)
        (my/agents-mode)))
    (unless (timerp my/agents--timer)
      (setq my/agents--timer (run-at-time my/agents-refresh-seconds
                                          my/agents-refresh-seconds
                                          #'my/agents--tick)))
    (my/agents-refresh)
    buffer))

(defun my/agents-show-above (window)
  "Show the agents list in a new window above WINDOW, and return it."
  (let ((agents (split-window window nil 'above)))
    (set-window-buffer agents (my/agents-buffer))
    agents))

(defvar my/agents-side-height 0.33
  "Share of the frame's height the agents list takes below treemacs.")

;; The side window survives C-x 1, as treemacs does.  A workspace switch
;; saves the layout and puts it back with only the window parameters listed
;; here, so the mark has to be one of them.
(add-to-list 'window-persistent-parameters '(no-delete-other-windows . t))

(defun my/agents-show-in-side ()
  "Show the agents list at the bottom of the left column, and return its window.
Below treemacs, which takes the left side's slot -1, whichever opens
first; alone in the column when treemacs is closed.  A window already
showing the list in this frame is reused."
  (let ((buffer (my/agents-buffer)))
    (or (get-buffer-window buffer)
        (display-buffer-in-side-window
         buffer
         `((side . left)
           (slot . 1)
           (window-height . ,my/agents-side-height)
           (window-width . ,(if (boundp 'treemacs-width) treemacs-width 35))
           (dedicated . t)
           (window-parameters . ((no-delete-other-windows . t))))))))

(defun my/agents ()
  "Go to the agents list of this workspace.
Every coding agent, its state and what it's doing: Claude sessions, pi
and Codex, each in a ghostel buffer of its own, and the helpers.
In main the list sits above the ~ shell (`my/show-home-terminal'), and
comes back there when closed, or in the selected window when the shell
isn't shown either.  Elsewhere it sits below treemacs
\(`my/agents-show-in-side'), and comes back there."
  (interactive)
  (select-window
   (if (equal (+workspace-current-name) +workspaces-main)
       (let ((buffer (my/agents-buffer)))
         (or (get-buffer-window buffer)
             (when-let* ((shell (get-buffer-window "~ :: shell")))
               (my/agents-show-above shell))
             (progn (switch-to-buffer buffer) (selected-window))))
     (my/agents-show-in-side))))

(map! :leader
      :desc "Agents" "o a" #'my/agents)

;; The mode line counts, everywhere in Emacs, the terminals whose agent waits
;; for you, is done or works (ghostel's indicator; hovering names them), so
;; the list needn't be open to notice. A click on it, or C-c o n, jumps to
;; the most urgent; again walks the rest. It counts what reports to ghostel:
;; every agent but the helpers, which show only in the list above.
(after! ghostel
  (ghostel-status-indicator-mode +1))

(declare-function ghostel-status-buffers "ghostel-status")

(defun my/agents-next ()
  "Jump to the next agent needing attention, in its project's workspace.
The walk of `ghostel-status-next': most urgent first, repeating goes
through the rest and wraps.  But it switches workspace, as RET in the
agents list does, where ghostel's shows the terminal in the selected
window of whatever workspace you are in."
  (interactive)
  (require 'ghostel-status)
  (let* ((buffers (or (ghostel-status-buffers)
                      (user-error "No agent needs attention")))
         (next (or (cadr (memq (current-buffer) buffers)) (car buffers))))
    (if (eq next (current-buffer))
        (message "Only this agent needs attention")
      (my/agents--go-to next))))

;; The indicator's click runs ghostel-status-next: make it this walk too,
;; so the click and C-c o n go to the same place
(advice-add 'ghostel-status-next :override #'my/agents-next)

(map! :leader
      :desc "Next agent waiting" "o n" #'my/agents-next)
