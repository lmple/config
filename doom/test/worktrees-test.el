;;; worktrees-test.el --- tests for doom/lisp/worktrees.el -*- lexical-binding: t; -*-

;; Run (no Doom, no daemon, no ghostel, no agent):
;;   emacs -Q --batch -l doom/test/worktrees-test.el -f ert-run-tests-batch-and-exit
;; Real git repositories in a temporary directory; the terminals and Doom's
;; workspaces are stand-ins.

(require 'ert)
(require 'cl-lib)

(defconst my/test-dir (file-name-directory (or load-file-name buffer-file-name)))
;; The icons, as in agents-test.el
(dolist (dir (file-expand-wildcards
              (format "~/.config/emacs/.local/straight/build-%s/nerd-icons" emacs-version)))
  (add-to-list 'load-path dir t))
(defmacro after! (feature &rest body) `(with-eval-after-load ',feature ,@body))
(defmacro map! (&rest _) nil)
(defvar doom-user-dir (expand-file-name "../" my/test-dir))
(defvar +workspaces-main "main")
(defvar ghostel-program-status nil)
;; From lisp/terminals.el, which needs all of Doom
(defun my/terminal-role (buffer-name)
  (and (string-match ".* :: \\(.+\\)\\'" buffer-name)
       (match-string 1 buffer-name)))
(defun my/worktree-name (dir)
  (let* ((dir (directory-file-name dir))
         (parent (file-name-nondirectory
                  (directory-file-name (file-name-directory dir)))))
    (when (string-suffix-p ".worktrees" parent)
      (concat (string-remove-suffix ".worktrees" parent) "/"
              (file-name-nondirectory dir)))))
(defun my/available-project-agents () '("claude" "codex"))
(defun my/project-agent-command (agent _dir) (concat agent " --resumed"))
(defun my/project-agent-buffer (_buffers) nil)
(dolist (file '("agents" "agent-helpers" "worktrees"))
  (load (expand-file-name (format "../lisp/%s.el" file) my/test-dir) nil t))

;;; Stand-ins

(defvar my/test-pasted nil "What agents were sent, newest first: (BUFFER . TEXT).")
(defvar my/test-started nil "The terminals started: (NAME . COMMAND).")
(defvar my/test-workspaces nil "The names of the workspaces open.")

(defun my/test-state (buffer state)
  "Have the agent in BUFFER report STATE, a symbol, or nothing."
  (with-current-buffer buffer
    (setq-local ghostel-program-status
                (and state (list (cons "" (list :state state :app "codex")))))))

(defun my/test-terminal (name dir)
  "Make terminal NAME in DIR, a process in it."
  (let ((buffer (get-buffer-create name)))
    (with-current-buffer buffer
      (setq default-directory dir)
      (setq-local ghostel-program-status nil)
      ;; Asks before it goes, by a hook of its own, as ghostel does
      (add-hook 'kill-buffer-query-functions #'my/test-ghostel-query nil t)
      (start-process "test" buffer "sleep" "60"))
    buffer))

(defvar ghostel-query-before-killing 'auto)
(defvar-local my/test-running nil "Non-nil in a terminal where a command runs.")
(defun ghostel-command-running-p () my/test-running)
(defun my/test-ghostel-query ()
  (or (not ghostel-query-before-killing)
      (error "Asked in Emacs, where the lead waits")))

(defun my/test-git (dir &rest args)
  (apply #'my/worktrees--git dir "-c" "user.name=t" "-c" "user.email=t@example.org" args))

(defun my/test-write (dir name text)
  (let ((file (expand-file-name name dir)))
    (make-directory (file-name-directory file) t)
    (write-region text nil file nil 'silent)))

(defun my/test-read (dir name)
  (with-temp-buffer
    (insert-file-contents (expand-file-name name dir))
    (buffer-string)))

(defconst my/test-caller "terminal:app :: codex")

(defmacro my/test-with-project (&rest body)
  "Run BODY with ROOT a repository, LEAD its agent's terminal, TREES the
folder of its worktrees."
  (declare (indent 0))
  `(let* ((top (file-name-as-directory (file-truename (make-temp-file "worktrees" t))))
          (root (concat top "app/"))
          (trees (concat top "app.worktrees/"))
          (my/worktrees-setup-dir (concat top "setup/"))
          (my/worktrees--pending nil) (my/worktrees--told nil) (my/worktrees--timer nil)
          (my/worktrees--shown nil)
          (my/worktrees--status (make-hash-table :test #'equal))
          (my/test-pasted nil) (my/test-started nil) (my/test-workspaces '("app"))
          (lead nil))
     (ignore trees)
     (cl-letf (((symbol-function 'my/worktrees--start)
                (lambda (dir data)
                  (push (cons (plist-get data :buffer) (my/worktrees--command dir data))
                        my/test-started)
                  (cl-pushnew (my/worktree-name dir) my/test-workspaces :test #'equal)
                  (my/test-terminal (plist-get data :buffer) dir)))
               ((symbol-function 'my/agent-helpers-paste)
                (lambda (_target buffer text)
                  (push (cons (buffer-name buffer) text) my/test-pasted)))
               ((symbol-function '+workspace-exists-p)
                (lambda (name) (member name my/test-workspaces)))
               ((symbol-function '+workspace-current-name) (lambda () "app"))
               ((symbol-function '+workspace-kill)
                (lambda (name)
                  ;; Its terminals go with it
                  (dolist (buffer (buffer-list))
                    (when (string-prefix-p (concat name " :: ") (buffer-name buffer))
                      (kill-buffer buffer)))
                  (setq my/test-workspaces (delete name my/test-workspaces))))
               ((symbol-function 'yes-or-no-p)
                (lambda (prompt) (error "Asked in Emacs, where the lead waits: %s" prompt))))
       (unwind-protect
           (progn
             (make-directory root)
             (my/test-git root "init" "--quiet" "-b" "main")
             (my/test-write root "a.txt" "one\ntwo\nthree\nfour\nfive\nsix\nseven\n")
             (my/test-write root ".gitignore" "ignored\n")
             (my/test-git root "add" ".")
             (my/test-git root "commit" "--quiet" "-m" "start")
             (setq lead (my/test-terminal "app :: codex" root))
             (my/test-state lead 'done)
             ,@body)
         (when my/worktrees--timer (cancel-timer my/worktrees--timer))
         (dolist (buffer (buffer-list))
           (when (string-match-p "\\`app.* :: " (buffer-name buffer))
             (with-current-buffer buffer
               (setq-local kill-buffer-query-functions nil))
             (kill-buffer buffer)))
         (delete-directory top t)))))

(defun my/test-open (name)
  "Open worktree NAME and return its agent's terminal, at work."
  (my/worktrees-open name "codex" "Do it" my/test-caller)
  (let ((buffer (get-buffer (format "app/%s :: codex" name))))
    (my/test-state buffer 'working)
    buffer))

(defun my/test-error (form)
  "Return the message of the error FORM, a function, signals."
  (condition-case err (progn (funcall form) (ert-fail "No error"))
    (ert-test-failed (signal (car err) (cdr err)))
    (error (error-message-string err))))

;;; Opening

(ert-deftest my/worktrees-open-starts-from-the-uncommitted-state ()
  (my/test-with-project
    (my/test-write root "a.txt" "changed\n")
    (my/test-write root "new dir/é.txt" "new\n")
    (my/test-write root "ignored" "secret\n")
    (let ((status (my/test-git root "status" "--porcelain"))
          (head (my/test-git root "rev-parse" "HEAD")))
      (my/worktrees-open "part" "codex" "Do it" my/test-caller)
      (let ((dir (concat trees "part/")))
        (should (equal (my/test-read dir "a.txt") "changed\n"))
        (should (equal (my/test-read dir "new dir/é.txt") "new\n"))
        (should-not (file-exists-p (concat dir "ignored")))
        ;; Clean: what shows there is only the agent's work
        (should (equal (my/test-git dir "status" "--porcelain") ""))
        (should (equal (my/test-git dir "branch" "--show-current") "agents/part"))
        ;; The lead's folder, index and branch are as they were
        (should (equal (my/test-git root "status" "--porcelain") status))
        (should (equal (my/test-git root "rev-parse" "HEAD") head))))))

(ert-deftest my/worktrees-open-clean-starts-from-head ()
  (my/test-with-project
    (my/worktrees-open "part" "codex" "Do it" my/test-caller)
    (should (equal (my/test-git (concat trees "part/") "rev-parse" "HEAD")
                   (my/test-git root "rev-parse" "HEAD")))))

(ert-deftest my/worktrees-snapshot-leaves-strays-out ()
  "The empty dotfiles of a sandbox, a repository inside this one, a report."
  (my/test-with-project
    (my/test-write root ".bashrc" "")
    (my/test-write root ".claude/settings.json" "")
    (my/test-write root ".agent-report.md" "report")
    (my/test-write root "empty.py" "")
    (make-directory (concat root "inner"))
    (my/test-git (concat root "inner") "init" "--quiet")
    (my/test-write root "inner/x" "x")
    (should (equal (split-string
                    (my/test-git root "ls-tree" "-r" "--name-only"
                                 (my/worktrees--snapshot root)))
                   '(".gitignore" "a.txt" "empty.py")))))

(ert-deftest my/worktrees-open-gives-the-task-in-a-file ()
  (my/test-with-project
    (my/worktrees-open "part" "codex" "It's \"$(this)\"\nand that" my/test-caller)
    (let ((command (cdar my/test-started)))
      (should-not (string-search "this" command))
      (should (string-match "\\`codex \"\\$(<\\(.+\\))\"\\'" command))
      (should (string-search "It's \"$(this)\"\nand that"
                             (my/test-read root (match-string 1 command)))))))

(ert-deftest my/worktrees-open-runs-the-setup-first ()
  (my/test-with-project
    (my/test-write my/worktrees-setup-dir "app.sh" "true\n")
    (my/worktrees-open "part" "codex" "Do it" my/test-caller)
    (should (string-match-p "\\`MAIN_WORKTREE=.*/app bash .*/setup/app\\.sh && codex "
                            (cdar my/test-started)))))

(ert-deftest my/worktrees-open-refuses ()
  (my/test-with-project
    (dolist (name '("" "Up" "../out" "-x" "a b" "a/b"))
      (should (string-match-p "Not a worktree name"
                              (my/test-error (lambda () (my/worktrees-open name "codex" "x" my/test-caller))))))
    (should (string-match-p "No agent \"vim\""
                            (my/test-error (lambda () (my/worktrees-open "a" "vim" "x" my/test-caller)))))
    (should (string-match-p "Only an agent"
                            (my/test-error (lambda () (my/worktrees-open "a" "codex" "x" "")))))
    (should (string-match-p "Can.t find your terminal"
                            (my/test-error (lambda () (my/worktrees-open "a" "codex" "x" "terminal:gone :: pi")))))
    (dolist (name '("a" "b" "c")) (my/test-open name))
    (should (string-match-p "3 worktrees are open"
                            (my/test-error (lambda () (my/worktrees-open "d" "codex" "x" my/test-caller)))))
    ;; An agent another one leads can't lead
    (should (string-match-p "for another agent"
                            (my/test-error (lambda () (my/worktrees-open "d" "codex" "x" "terminal:app/a :: codex")))))))

(ert-deftest my/worktrees-open-failing-leaves-nothing ()
  (my/test-with-project
    (cl-letf (((symbol-function 'my/worktrees--start) (lambda (&rest _) (error "No terminal"))))
      (should (equal (my/test-error (lambda () (my/test-open "part"))) "No terminal")))
    (should-not (file-exists-p (concat trees "part")))
    (should (equal (my/test-git root "branch" "--list" "agents/*") ""))))

;;; Reporting

(ert-deftest my/worktrees-report-goes-to-the-lead ()
  (my/test-with-project
    (let ((agent (my/test-open "part")) (dir (concat trees "part/")))
      (my/test-write dir "b.txt" "b\n")
      (my/test-write dir ".agent-report.md" "All done\n")
      (should (equal (my/test-git dir "status" "--porcelain") "?? b.txt"))
      (cl-flet ((stop () (my/test-state agent 'done)
                  (with-current-buffer agent (my/worktrees--status-changed "" nil nil))))
        ;; Not while the lead is at work
        (my/test-state lead 'working)
        (stop)
        (my/worktrees-deliver)
        (should-not my/test-pasted)
        (should (equal my/worktrees--pending (list dir)))
        (my/test-state lead 'done)
        (my/worktrees-deliver)
        (should (equal (caar my/test-pasted) "app :: codex"))
        (should (string-match-p
                 "worktree=\"part\" task=\"Do it\" state=\"done\">\nAll done\n</agent>\nChanged in .*/part: b.txt\\'"
                 (cdar my/test-pasted)))
        (should-not (file-exists-p (concat dir ".agent-report.md")))
        (should-not my/worktrees--pending)
        ;; You talk to it yourself, and it stops again: nothing is due
        (stop)
        (my/worktrees-deliver)
        (should (= (length my/test-pasted) 1))
        ;; Sent back to work by its lead: it is
        (my/worktrees-message "part" "Again" my/test-caller)
        (should (string-suffix-p "Again" (cdar my/test-pasted)))
        (stop)
        (my/worktrees-deliver)
        (should (string-search "without a report" (cdar my/test-pasted)))))))

(defun my/test-report (agent)
  "Have AGENT stop, its report delivered; return what the lead got."
  (my/test-state agent 'done)
  (with-current-buffer agent (my/worktrees--status-changed "" nil nil))
  (my/worktrees-deliver)
  (cdar my/test-pasted))

(ert-deftest my/worktrees-report-never-follows-a-link ()
  "An agent could point its report at a file the lead must not read."
  (my/test-with-project
    (let ((agent (my/test-open "part")) (dir (concat trees "part/")))
      (my/test-write top "private" "the key\n")
      (make-symbolic-link (concat top "private") (concat dir ".agent-report.md"))
      (let ((text (my/test-report agent)))
        (should-not (string-search "the key" text))
        (should (string-search "[Its report isn't a plain file, so it wasn't read]" text)))
      (should-not (file-symlink-p (concat dir ".agent-report.md")))
      (should (equal (my/test-read top "private") "the key\n")))))

(ert-deftest my/worktrees-report-too-long-is-cut-and-kept ()
  (my/test-with-project
    (let* ((my/agent-helpers-max-chars 10)
           (agent (my/test-open "part")) (dir (concat trees "part/"))
           (whole (concat (make-string 9 ?é) "xyz" (make-string 100 ?z))))
      (my/test-write dir ".agent-report.md" whole)
      (let ((text (my/test-report agent)))
        (should (string-match "\nééééééééé\\(x\\)\n\\[Cut at 10 characters: the whole report is in \\(.*\\)\\]\n" text))
        (should (equal (my/test-read root (match-string 2 text)) whole)))
      (should-not (file-exists-p (concat dir ".agent-report.md"))))))

(ert-deftest my/worktrees-report-waits-for-a-lead ()
  (my/test-with-project
    (let ((agent (my/test-open "part")))
      (my/test-state agent 'done)
      (my/test-state lead nil)
      (setq my/worktrees--pending (list (concat trees "part/")))
      (my/worktrees-deliver)
      (should-not my/test-pasted)
      (should my/worktrees--pending)
      ;; Another agent, in the same folder, takes over
      (let ((other (my/test-terminal "app :: pi" root)))
        (my/test-state other 'done)
        (cl-letf (((symbol-function 'my/project-agent-buffer) (lambda (_) other)))
          (my/worktrees-deliver)))
      (should (equal (caar my/test-pasted) "app :: pi")))))

(ert-deftest my/worktrees-message-restarts-an-agent-that-quit ()
  (my/test-with-project
    (my/test-state (my/test-open "part") nil)
    (my/worktrees--set (concat trees "part/") :awaiting nil)
    (my/worktrees-message "part" "Go on" my/test-caller)
    (should (string-prefix-p "codex --resumed \"$(<" (cdar my/test-started)))
    ;; Its task too: there may be no conversation left to go on with
    (let ((sent (my/test-read root ".git/worktrees/part/agent-task.md")))
      (should (string-search "Do it" sent))
      (should (string-suffix-p "From the agent leading this task:\n\nGo on" sent)))
    ;; At work, it is left alone
    (my/test-state (get-buffer "app/part :: codex") 'working)
    (should (string-match-p "is working"
                            (my/test-error (lambda () (my/worktrees-message "part" "x" my/test-caller)))))))

;;; Merging

(ert-deftest my/worktrees-merge-and-close ()
  (my/test-with-project
    (my/test-write root "mine.txt" "mine\n")
    (let ((agent (my/test-open "part")) (dir (concat trees "part/"))
          (head (my/test-git root "rev-parse" "HEAD")))
      (should (string-match-p "is working"
                              (my/test-error (lambda () (my/worktrees-merge "part" my/test-caller)))))
      (my/test-write dir "a.txt" "ONE\ntwo\nthree\nfour\nfive\nsix\nseven\n")
      (my/test-write dir "b.bin" "\0\1\2")
      (delete-file (concat dir "mine.txt"))
      ;; An agent's own commit counts too
      (my/test-git dir "commit" "--quiet" "-am" "mine")
      (my/test-state agent 'done)
      ;; Meanwhile in the lead's folder, elsewhere in the same file
      (my/test-write root "a.txt" "one\ntwo\nthree\nfour\nfive\nsix\nSEVEN\n")
      (should (string-match-p "never merged"
                              (my/test-error (lambda () (my/worktrees-close "part" my/test-caller)))))
      (my/worktrees-merge "part" my/test-caller)
      (should (equal (my/test-read root "a.txt") "ONE\ntwo\nthree\nfour\nfive\nsix\nSEVEN\n"))
      (should (equal (my/test-read root "b.bin") "\0\1\2"))
      (should-not (file-exists-p (concat root "mine.txt")))
      ;; Uncommitted, nothing staged
      (should (equal (my/test-git root "rev-parse" "HEAD") head))
      (should (equal (my/test-git root "diff" "--cached" "--name-only") ""))
      ;; The user changes something there: it stays
      (my/test-write dir "b.txt" "more\n")
      (should (string-match-p "since you merged"
                              (my/test-error (lambda () (my/worktrees-close "part" my/test-caller)))))
      (should (file-exists-p dir))
      ;; Merged again, only what is new comes
      (my/worktrees-merge "part" my/test-caller)
      (should (equal (my/test-read root "b.txt") "more\n"))
      (should (string-match-p "Nothing new" (my/worktrees-merge "part" my/test-caller)))
      (my/worktrees-close "part" my/test-caller)
      (should-not (file-exists-p dir))
      (should-not (buffer-live-p agent))
      (should (equal my/test-workspaces '("app")))
      (should (equal (my/test-git root "branch" "--list" "agents/*") ""))
      ;; The last one takes the folder they were in
      (should-not (file-exists-p trees)))))

(ert-deftest my/worktrees-close-leaves-what-the-user-runs ()
  "A server left on in the worktree's shell, their own Claude there."
  (my/test-with-project
    (my/test-state (my/test-open "part") 'done)
    (let* ((dir (concat trees "part/"))
           (shell (my/test-terminal "app/part :: shell" dir))
           (close (lambda () (my/worktrees-close "part" my/test-caller))))
      (with-current-buffer shell (setq my/test-running t))
      (should (string-match-p "running something in app/part :: shell"
                              (my/test-error close)))
      (should (file-exists-p dir))
      (with-current-buffer shell (setq my/test-running nil))
      (let ((claude (my/test-terminal "app/part :: claude-ide" dir)))
        (should (string-match-p "app/part :: claude-ide" (my/test-error close)))
        (with-current-buffer claude (setq-local kill-buffer-query-functions nil))
        (kill-buffer claude))
      (funcall close)
      (should-not (buffer-live-p shell))
      (should-not (file-exists-p dir)))))

(ert-deftest my/worktrees-close-keeps-what-a-merge-leaves-out ()
  "A repository made inside it, an empty dotfile: closing would lose them."
  (my/test-with-project
    (my/test-state (my/test-open "part") 'done)
    (let ((dir (concat trees "part/"))
          (close (lambda () (my/worktrees-close "part" my/test-caller))))
      (make-directory (concat dir "inner"))
      (my/test-git (concat dir "inner") "init" "--quiet")
      (my/test-write dir "inner/x" "x")
      (my/test-write dir ".github/.gitkeep" "")
      (let ((said (my/test-error close)))
        (should (string-search "inner/" said))
        (should (string-search ".github/.gitkeep" said)))
      (should (file-exists-p (concat dir "inner/x")))
      ;; From the list, you are told what goes
      (cl-letf (((symbol-function 'yes-or-no-p)
                 (lambda (prompt)
                   (should (string-search "LOSE" prompt))
                   (should (string-search "inner/" prompt))
                   nil)))
        (my/worktrees--dismiss dir))
      (delete-directory (concat dir "inner") t)
      (delete-directory (concat dir ".github") t)
      (funcall close)
      (should-not (file-exists-p dir)))))

(ert-deftest my/worktrees-merge-leaves-conflicts-marked ()
  (my/test-with-project
    (let ((agent (my/test-open "part")))
      (my/test-write (concat trees "part/") "a.txt" "theirs\ntwo\nthree\nfour\nfive\nsix\nseven\n")
      (my/test-write (concat trees "part/") "c.txt" "c\n")
      (my/test-state agent 'done)
      (my/test-write root "a.txt" "ours\ntwo\nthree\nfour\nfive\nsix\nseven\n")
      (should (string-match-p "conflicts to resolve in: a.txt\n"
                              (my/worktrees-merge "part" my/test-caller)))
      (should (string-match-p "<<<<<<< .*\nours\n=======\ntheirs\n>>>>>>> "
                              (my/test-read root "a.txt")))
      (should (equal (my/test-read root "c.txt") "c\n")))))

(ert-deftest my/worktrees-merge-refuses-over-unsaved-changes ()
  (my/test-with-project
    (let ((agent (my/test-open "part")))
      (my/test-write (concat trees "part/") "a.txt" "theirs\n")
      (my/test-state agent 'done)
      (let ((buffer (find-file-noselect (concat root "a.txt"))))
        (unwind-protect
            (progn
              (with-current-buffer buffer (insert "typing"))
              (should (string-match-p "unsaved changes in Emacs to a.txt"
                                      (my/test-error (lambda () (my/worktrees-merge "part" my/test-caller)))))
              (should (string-prefix-p "one" (my/test-read root "a.txt"))))
          (with-current-buffer buffer (set-buffer-modified-p nil))
          (kill-buffer buffer))))))

;;; The list

(ert-deftest my/worktrees-overlaps ()
  (should (equal (my/worktrees--overlaps '(("a" "x" "y") ("b" "y" "z") ("c" "z" "y")))
                 '(("y" "a" "b" "c") ("z" "b" "c")))))

(ert-deftest my/worktrees-list-says-what-changed ()
  (my/test-with-project
    (my/test-state (my/test-open "one") 'done)
    (my/test-open "two")
    (my/test-write (concat trees "one/") "a.txt" "1\n")
    (my/test-write (concat trees "two/") "a.txt" "2\n")
    (my/test-write (concat trees "two/") "n.txt" "2\n")
    (let ((text (my/worktrees-list my/test-caller)))
      (should (string-match-p "^one: codex, done, 1 file · to merge$" text))
      (should (string-match-p "^two: codex, working, 2 files$" text))
      (should (string-match-p "^a.txt changed in several: one, two$" text)))))

(ert-deftest my/worktrees-rows-go-under-their-project ()
  (my/test-with-project
    (let ((agent (my/test-open "part")))
      (my/test-git root "branch" "yours")
      (my/test-git root "worktree" "add" "--quiet" (concat trees "yours") "yours")
      (my/test-write (concat trees "yours/") "a.txt" "yours\n")
      (dolist (name '("part" "yours"))
        (let ((dir (format "%s%s/" trees name)))
          (puthash dir (my/worktrees--changes dir) my/worktrees--status)))
      (cl-letf (((symbol-function 'my/agents--terminals) (lambda () (list agent lead))))
        (let ((my/agents-row-functions (list #'my/agents--ghostel-rows)))
          (with-temp-buffer
            (my/agents--insert (my/agents--rows (float-time)) (float-time))
            (let ((text (buffer-string)))
              (should (string-match-p "\\` 1 done · 1 working$" text))
              ;; One heading, the lead first, then each worktree by name
              (should (string-match-p
                       "APP.*\n +. codex +\\[DONE\\].*\n +↳ . part +\\[ RUN\\].*no changes.*\n +↳ . yours +\\[ -- \\].*1 file"
                       text))
              (should-not (string-search "⚠" text)))))))))

(ert-deftest my/worktrees-state-of-an-agent-not-started ()
  (my/test-with-project
    (my/test-state (my/test-open "part") nil)
    (let ((dir (concat trees "part/")))
      (should (equal (my/worktrees--state (my/worktrees--data dir)) "starting"))
      (my/worktrees--set dir :opened (- (float-time) 100))
      (should (equal (my/worktrees--state (my/worktrees--data dir)) "waiting: start")))))
