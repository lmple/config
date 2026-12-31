;;; agents-test.el --- tests for doom/lisp/agents.el -*- lexical-binding: t; -*-

;; Run (no Doom, no daemon, no ghostel):
;;   emacs -Q --batch -l doom/test/agents-test.el -f ert-run-tests-batch-and-exit
;; The rows come from stub sources, through `my/agents-row-functions'; the
;; icons from the nerd-icons Doom installed.

(require 'ert)
(require 'cl-lib)

(defconst my/test-dir (file-name-directory (or load-file-name buffer-file-name)))
(dolist (dir (file-expand-wildcards
              (format "~/.config/emacs/.local/straight/build-%s/nerd-icons" emacs-version)))
  (add-to-list 'load-path dir t))

;; Doom's macros and variables, reduced to what agents.el uses
(defmacro after! (feature &rest body) `(with-eval-after-load ',feature ,@body))
(defmacro map! (&rest _) nil)
(defvar doom-user-dir (expand-file-name "../" my/test-dir))
;; Doom's :ui workspaces; bound in the tests, dynamically
(defvar +workspaces-main)
;; From lisp/terminals.el, which needs all of Doom
(defun my/terminal-role (buffer-name)
  (and (string-match ".* :: \\(.+\\)\\'" buffer-name)
       (match-string 1 buffer-name)))
(defvar my/project-agents '("claude" "codex"))
(load (expand-file-name "../lisp/agent-tabs.el" my/test-dir) nil t)
(load (expand-file-name "../lisp/agents.el" my/test-dir) nil t)

(defun my/test-row (id state project &rest more)
  ;; MORE first: plist-get takes the first of a key
  (append more
          (list :id id :state state :workspace project :agent "claude-ide"
                :task (format "task %s" id))))

(defmacro my/test-with-rows (rows &rest body)
  "Run BODY in a fresh agents buffer whose sources give ROWS, a form
evaluated on every render."
  (declare (indent 1))
  `(let ((my/agents-row-functions (list (lambda () ,rows)))
         (my/agents--since (make-hash-table :test #'equal)))
     (when (get-buffer my/agents-buffer-name)
       (kill-buffer my/agents-buffer-name))
     (with-current-buffer (get-buffer-create my/agents-buffer-name)
       (my/agents-mode)
       (unwind-protect
           (progn (my/agents--render) ,@body)
         (kill-buffer)))))

;;; Pure parts

(ert-deftest my/agents-age ()
  (should (equal (my/agents--age 45) "45s"))
  (should (equal (my/agents--age 125) "2m"))
  (should (equal (my/agents--age 7200) "2h"))
  (should (equal (my/agents--age 200000) "2d"))
  (should (equal (my/agents--age -3) "0s")))

(ert-deftest my/agents-track ()
  (let ((table (make-hash-table :test #'equal)))
    (should (= (my/agents--track table 'a "working" 100.0) 100.0))
    (should (= (my/agents--track table 'a "working" 160.0) 100.0))
    (should (= (my/agents--track table 'a "idle" 200.0) 200.0))
    (should (= (my/agents--track table 'b "working" 300.0) 300.0))))

(ert-deftest my/agents-summary ()
  (should (equal (substring-no-properties
                  (my/agents--summary
                   (list (my/test-row 1 "waiting: permission" "a")
                         (my/test-row 2 "working" "a")
                         (my/test-row 3 "idle" "b")
                         (my/test-row 4 "idle" "b")
                         (my/test-row 5 "done" "b")
                         (my/test-row 6 "working" "a" :helper t))))
                 "1 waiting · 1 done · 1 working · 2 idle · 1 helper"))
  (should (equal (my/agents--summary nil) "No agents running"))
  (should (equal (substring-no-properties
                  (my/agents--summary
                   (list (my/test-row 1 "working" "a" :helper t)
                         (my/test-row 2 "done" "a" :helper t))))
                 "2 helpers")))

(ert-deftest my/agents-group ()
  (let ((groups (my/agents--group
                 (list (my/test-row 1 "working" "alpha")
                       (my/test-row 2 "idle" "beta")
                       (my/test-row 3 "working" "gamma" :helper t)
                       (my/test-row 4 "waiting" "gamma")
                       (my/test-row 5 "done" "gamma")
                       (my/test-row 6 "idle" "alpha")
                       (my/test-row 7 "waiting" "gamma" :helper t)
                       (my/test-row 8 "working" "delta")))))
    ;; The most urgent project first, ties by name
    (should (equal (mapcar #'car groups) '("gamma" "alpha" "delta" "beta")))
    ;; Agents before their helpers, each what needs you first
    (should (equal (mapcar (lambda (row) (plist-get row :id))
                           (cdr (assoc "gamma" groups)))
                   '(4 5 7 3)))
    (should (equal (mapcar (lambda (row) (plist-get row :id))
                           (cdr (assoc "alpha" groups)))
                   '(1 6)))))

(ert-deftest my/agents-rank-undelivered ()
  "A report with no agent to go to needs you, as a finished agent does."
  (should (= (my/agents--rank "undelivered") (my/agents--rank "done")))
  (should (eq (my/agents--face "undelivered") 'my/agents-done)))

;;; The buffer

(ert-deftest my/agents-render ()
  (my/test-with-rows (list (my/test-row 'x "working" "config")
                           (my/test-row 'y "waiting: question" "notes")
                           (my/test-row 'z "working" "config"
                                        :agent "pi-local #ab12" :helper t))
    (let ((text (buffer-string)))
      (should (string-match-p "\\` 1 waiting · 1 working · 1 helper\n" text))
      ;; notes, with the waiting agent, before config
      ;; Headings in capitals, with a rule after
      (should (< (string-search "\n NOTES " text)
                 (string-search "\n CONFIG " text)))
      ;; Why it waits goes before its task
      (should (string-match-p "\\[WAIT\\] +0s  question · task y" text))
      (should (string-match-p "↳ .*pi-local #ab12 +\\[ RUN\\] +0s  task z" text)))
    ;; Point starts on the first agent
    (should (eq (my/agents--id-at (point)) 'y))))

(ert-deftest my/agents-render-narrow-names ()
  "Names are padded to the longest listed, not to a fixed width, so the
tag fits in the narrow column below treemacs, aligned on every line."
  (my/test-with-rows (list (my/test-row 'x "done" "one")
                           (my/test-row 'y "idle" "two"))
    (should (string-match-p "claude-ide \\[DONE\\]" (buffer-string))))
  (my/test-with-rows (list (my/test-row 'x "done" "one")
                           (my/test-row 'y "idle" "one" :agent "pi-local #ab12"))
    (let ((columns
           (mapcar (lambda (id)
                     (goto-char (my/agents--row-position id))
                     (- (search-forward "[") (line-beginning-position)))
                   '(x y))))
      (should (= (car columns) (cadr columns))))))

(ert-deftest my/agents-render-keeps-point ()
  (let ((rows (list (my/test-row 'x "working" "config")
                    (my/test-row 'y "idle" "config"))))
    (my/test-with-rows rows
      (goto-char (my/agents--row-position 'y))
      ;; A new agent now waits, in a project that comes first
      (setq rows (cons (my/test-row 'w "waiting" "aaa") rows))
      (my/agents--render)
      (should (eq (my/agents--id-at (point)) 'y))
      (should (string-match-p "\n AAA " (buffer-string))))))

(ert-deftest my/agents-render-keeps-the-column ()
  "Reading a long line sideways, the redraw leaves the cursor in it."
  (let ((rows (list (my/test-row 'x "working" "config")
                    (my/test-row 'y "idle" "config"))))
    (my/test-with-rows rows
      (goto-char (my/agents--row-position 'y))
      (end-of-line)
      (let ((column (current-column)))
        (my/agents--render)
        (should (eq (my/agents--id-at (point)) 'y))
        (should (= (current-column) column))
        ;; The row goes elsewhere: the cursor goes with it
        (setq rows (list (my/test-row 'x "idle" "config")
                         (my/test-row 'y "waiting" "config")))
        (my/agents--render)
        (should (eq (my/agents--id-at (point)) 'y))
        (should (= (current-column) column))))))

(ert-deftest my/agents-render-keeps-the-header-line ()
  "Outside the rows too, on the quota line, the cursor stays."
  (let ((my/agents-header-functions (list (lambda (_) "Claude 5h 34%"))))
    (my/test-with-rows (list (my/test-row 'x "working" "config"))
      (goto-char (point-min))
      (search-forward "34")
      (let ((spot (point)))
        (my/agents--render)
        (should (= (point) spot))))))

(ert-deftest my/agents-render-updates-the-rows ()
  "Text that reads the same still carries the new row."
  (let ((rows (list (my/test-row 'x "working" "config"))))
    (my/test-with-rows rows
      (setq rows (list (my/test-row 'x "working" "config" :mark 'new)))
      (my/agents--render)
      (should (eq (plist-get (get-text-property (my/agents--row-position 'x)
                                                'my/agents-row)
                             :mark)
                  'new)))))

(ert-deftest my/agents-time-in-state ()
  (let ((rows (list (my/test-row 'x "working" "config")
                    (my/test-row 'h "done" "config" :helper t :since 50.0))))
    (my/test-with-rows rows
      ;; Tracked from the first render, unless the source knows
      (let ((since (cdr (gethash 'x my/agents--since))))
        (should (numberp since))
        (should-not (gethash 'h my/agents--since))
        (my/agents--render)
        (should (= (cdr (gethash 'x my/agents--since)) since)))
      ;; A gone agent is forgotten
      (setq rows (cdr rows))
      (my/agents--render)
      (should-not (gethash 'x my/agents--since)))))

(ert-deftest my/agents-status-changed-tracks-hidden ()
  "A Claude session's change is noted even while the list isn't shown."
  (let ((my/agents--since (make-hash-table :test #'equal)))
    (with-temp-buffer
      (setq-local ghostel-program-status (list (cons "" '(:state working))))
      (my/agents--status-changed "" nil '(:state working))
      (should (equal (car (gethash (current-buffer) my/agents--since))
                     "working"))
      ;; A child record's change isn't the session's
      (setq-local ghostel-program-status (list (cons "" '(:state idle))))
      (my/agents--status-changed "sub" nil nil)
      (should (equal (car (gethash (current-buffer) my/agents--since))
                     "working")))))

(defmacro my/test-with-terminal (name status &rest body)
  "Run BODY with a ghostel-like buffer NAME, its status record STATUS."
  (declare (indent 2))
  `(let ((buffer (generate-new-buffer ,name)))
     (unwind-protect
         (progn
           (with-current-buffer buffer
             (setq-local ghostel-program-status
                         (and ,status (list (cons "" ,status)))))
           ,@body)
       (kill-buffer buffer))))

(ert-deftest my/agents-ghostel-rows ()
  "Every agent reporting to its terminal is listed, a shell isn't."
  (my/test-with-terminal "*ghostel*" '(:state done :app "pi")
    (let ((pi buffer))
      (my/test-with-terminal "config :: claude-ide" nil
        (let ((claude buffer))
          (my/test-with-terminal "config :: shell" nil
            (let ((shell buffer))
              (my/test-with-terminal "org :: codex" '(:state working :app "codex")
                (cl-letf (((symbol-function 'my/agents--terminals)
                           (lambda () (list pi claude shell buffer))))
                  (should (equal (mapcar (lambda (row)
                                           (list (plist-get row :buffer)
                                                 (plist-get row :agent)
                                                 (plist-get row :state)
                                                 (plist-get row :workspace)))
                                         (my/agents--ghostel-rows))
                                 (list (list pi "pi" "done" nil)
                                       (list claude "claude-ide" "idle" "config")
                                       (list buffer "codex" "working" "org")))))))))))))

(ert-deftest my/agents-tags ()
  "Each state reads as a tag of the same width, what it says beyond that
as its detail."
  (dolist (case '(("waiting" "[WAIT]" nil)
                  ("waiting: permission" "[WAIT]" "permission")
                  ("done" "[DONE]" nil)
                  ("undelivered" "[DONE]" "undelivered")
                  ("error" "[FAIL]" nil)
                  ("working" "[ RUN]" nil)
                  ("idle" "[IDLE]" nil)))
    (should (equal (my/agents--tag (nth 0 case)) (nth 1 case)))
    (should (equal (my/agents--detail (nth 0 case)) (nth 2 case))))
  (should (eq (my/agents--face "error") 'my/agents-failed)))

(ert-deftest my/agents-logos ()
  (require 'nerd-icons)
  (let ((claude (my/agents--logo "claude-ide")))
    (should (string= claude (nerd-icons-codicon "nf-cod-claude")))
    (should (memq 'my/agents-claude
                  (ensure-list (plist-get (get-text-property 0 'face claude)
                                          :inherit)))))
  (should (string= (my/agents--logo "pi-local #ab12") (nerd-icons-mdicon "nf-md-pi")))
  (should (string= (my/agents--logo "codex") (nerd-icons-codicon "nf-cod-openai")))
  (should (string= (my/agents--logo "gptel") (nerd-icons-sucicon "nf-custom-emacs")))
  (should-not (my/agents--logo "zsh")))

(unless (fboundp 'ghostel-mode)
  (define-derived-mode ghostel-mode fundamental-mode "Ghostel"))

(defun my/test-as-ghostel ()
  "Put this buffer in ghostel-mode, keeping the status record set before:
a mode starts by killing the buffer's local variables."
  (let ((status ghostel-program-status))
    (ghostel-mode)
    (setq-local ghostel-program-status status)))

(ert-deftest my/agents-terminal-icons ()
  "A terminal's icon is its agent's logo, a shell's a terminal; other
modes keep theirs."
  (require 'nerd-icons)
  (let ((terminal (nerd-icons-devicon "nf-dev-terminal"))
        (icon (lambda () (nerd-icons-icon-for-mode major-mode))))
    (my/test-with-terminal "config :: claude-ide" nil
      (with-current-buffer buffer
        (my/test-as-ghostel)
        (should (string= (funcall icon) (my/agents--logo "claude")))))
    (my/test-with-terminal "*ghostel*" '(:state working :app "pi")
      (with-current-buffer buffer
        (my/test-as-ghostel)
        (should (string= (funcall icon) (my/agents--logo "pi")))))
    (my/test-with-terminal "config :: shell" nil
      (with-current-buffer buffer
        (my/test-as-ghostel)
        (should (string= (funcall icon) terminal))))
    (with-temp-buffer
      (emacs-lisp-mode)
      ;; nerd-icons' own, from its table
      (let ((own (cdr (assq 'emacs-lisp-mode nerd-icons-mode-icon-alist))))
        (should (string= (funcall icon) (apply (car own) (cdr own))))))))

(ert-deftest my/agents-navigation ()
  (my/test-with-rows (list (my/test-row 'a "waiting" "one")
                           (my/test-row 'b "idle" "two")
                           (my/test-row 'c "idle" "two"))
    (should (eq (my/agents--id-at (point)) 'a))
    (my/agents-next-row)
    (should (eq (my/agents--id-at (point)) 'b))
    (my/agents-next-row)
    (my/agents-next-row)
    (should (eq (my/agents--id-at (point)) 'c))
    (my/agents-previous-row)
    (my/agents-previous-row)
    (should (eq (my/agents--id-at (point)) 'a))
    (my/agents-previous-row)
    (should (eq (my/agents--id-at (point)) 'a))))

(ert-deftest my/agents-visit-and-dismiss-use-the-row ()
  (let* ((visited nil)
         (dismissed nil)
         (rows (list (my/test-row 'h "done" "one" :helper t
                                  :visit (lambda () (setq visited t))
                                  :dismiss (lambda () (setq dismissed t)))
                     (my/test-row 'a "idle" "one"))))
    (my/test-with-rows rows
      (goto-char (my/agents--row-position 'h))
      (my/agents-visit)
      (my/agents-dismiss)
      (should (and visited dismissed))
      (goto-char (my/agents--row-position 'a))
      (should-error (my/agents-dismiss) :type 'user-error)
      (goto-char (point-min))
      (should-error (my/agents-visit) :type 'user-error))))

;;; The next agent waiting, C-c o n

(defmacro my/test-with-waiting (count &rest body)
  "Run BODY with `agents', COUNT buffers of agents needing you, the most
urgent first, and `went', those `my/agents-next' went to, the last first."
  (declare (indent 1))
  `(let ((agents (mapcar (lambda (n) (generate-new-buffer (format "p%d :: claude-ide" n)))
                         (number-sequence 1 ,count)))
         (went nil))
     (unwind-protect
         ;; ghostel isn't here: what it says is.  Not a `let' of `features',
         ;; which binds it lexically
         (cl-letf (((symbol-value 'features) (cons 'ghostel-status features))
                   ((symbol-function 'ghostel-status-buffers) (lambda (&rest _) agents))
                   ((symbol-function 'my/agents--go-to)
                    (lambda (buffer &rest _) (push buffer went) (set-buffer buffer)))
                   ((symbol-function 'message) #'ignore))
           (with-temp-buffer ,@body))
       (mapc #'kill-buffer agents))))

(ert-deftest my/agents-next-walks-and-starts-over ()
  "The most urgent first, then each of the others, then the first again."
  (my/test-with-waiting 3
    (dotimes (_ 4) (my/agents-next))
    (should (equal (reverse went) (append agents (list (car agents)))))))

(ert-deftest my/agents-next-with-one-agent ()
  "It goes there, and stays when it is the one you are in."
  (my/test-with-waiting 1
    (my/agents-next)
    (my/agents-next)
    (should (equal went agents))))

(ert-deftest my/agents-next-with-none ()
  (my/test-with-waiting 0
    (should-error (my/agents-next) :type 'user-error)
    (should-not went)))

;;; Each project's git status, on its heading

(ert-deftest my/agents-parse-git-status ()
  (should (equal (my/agents--parse-git-status
                  (concat "# branch.oid 0123\n# branch.head main\n"
                          "# branch.upstream origin/main\n# branch.ab +2 -1\n"
                          "1 .M N... 100644 100644 100644 a b doom/lisp/agents.el\n"
                          "2 R. N... 100644 100644 100644 a b R100 new\told\n"
                          "? notes.org\n"))
                 '(:changed 3 :branch "main" :upstream "origin/main" :ahead 2)))
  ;; No upstream: no ahead count
  (should (equal (my/agents--parse-git-status "# branch.oid 0123\n# branch.head work\n")
                 '(:changed 0 :branch "work" :upstream nil :ahead nil)))
  (should (equal (plist-get (my/agents--parse-git-status
                             "# branch.oid 0123\n# branch.head (detached)\n")
                            :branch)
                 "(detached)")))

(ert-deftest my/agents-header-lines-follow-the-summary ()
  (let ((my/agents-header-functions
         (list (lambda (now) (format "at %s\nand on" now)) (lambda (_) nil))))
    (with-temp-buffer
      (my/agents--insert nil 42)
      (should (equal (buffer-string) " No agents running\n at 42\n and on\n")))))

(ert-deftest my/agents-git-summary ()
  (should (equal (my/agents--git-summary
                  '(:changed 3 :branch "main" :upstream "origin/main" :ahead 2))
                 "3 changed · 2 unpushed"))
  ;; Clean and pushed: nothing to say
  (should-not (my/agents--git-summary
               '(:changed 0 :branch "main" :upstream "origin/main" :ahead 0)))
  (should (equal (my/agents--git-summary
                  '(:changed 0 :branch "main" :upstream "origin/main" :ahead 1))
                 "1 unpushed"))
  (should (equal (my/agents--git-summary
                  '(:changed 1 :branch "work" :upstream nil :ahead nil))
                 "1 changed · no upstream"))
  (should (equal (my/agents--git-summary
                  '(:changed 0 :branch "(detached)" :upstream nil :ahead nil))
                 "detached"))
  ;; The upstream branch was deleted
  (should (equal (my/agents--git-summary
                  '(:changed 0 :branch "work" :upstream "origin/work" :ahead nil))
                 "upstream gone"))
  ;; git failed: said, not passed off as clean
  (should (equal (my/agents--git-summary '(:error "fatal: bad object HEAD"))
                 "git: fatal: bad object HEAD"))
  ;; Not read yet
  (should-not (my/agents--git-summary nil)))

(defmacro my/test-with-git (statuses &rest body)
  "Run BODY with every directory in the project at \"/r/\" and the git
statuses STATUSES, an alist of root to status; no git is run."
  (declare (indent 1))
  `(let ((my/agents--git (make-hash-table :test #'equal)))
     (pcase-dolist (`(,root . ,status) ,statuses)
       (puthash root status my/agents--git))
     (cl-letf (((symbol-function 'my/agents--root) (lambda (_dir) "/r/"))
               ((symbol-function 'my/agents--git-fetch) #'ignore))
       ,@body)))

(ert-deftest my/agents-render-git-heading ()
  (my/test-with-git '(("/r/" :changed 3 :branch "main"
                       :upstream "origin/main" :ahead 2))
    (my/test-with-rows (list (my/test-row 'x "working" "config" :dir "/r/sub/")
                             (my/test-row 'y "idle" "notes"))
      (let ((text (buffer-string)))
        (should (string-match-p "\n CONFIG 3 changed · 2 unpushed " text))
        ;; A project without a directory has no status
        (should (string-match-p "\n NOTES  " text)))
      (should (equal (my/agents--roots) '("/r/")))
      (goto-char (point-min))
      (search-forward "CONFIG")
      (should (equal (get-text-property (point) 'my/agents-root) "/r/")))))

(ert-deftest my/agents-visit-heading-opens-magit ()
  (let ((opened nil)
        (+workspaces-main "main"))
    (my/test-with-git nil
      (cl-letf (((symbol-function 'magit-status-setup-buffer)
                 (lambda (dir) (setq opened dir)))
                ((symbol-function '+workspace-current-name) (lambda () "main"))
                ((symbol-function '+workspace-list-names) (lambda () '("main"))))
        (my/test-with-rows (list (my/test-row 'x "working" "config" :dir "/r/"))
          (goto-char (point-min))
          (search-forward "CONFIG")
          (my/agents-visit)
          (should (equal opened "/r/")))))))

(ert-deftest my/agents-go-to-workspace-leaves-the-side ()
  "In the workspace, if it is open, and never in the side column."
  (let ((switched nil))
    (cl-letf (((symbol-function '+workspace-list-names) (lambda () '("main" "a")))
              ((symbol-function '+workspace-switch) (lambda (name) (push name switched))))
      (save-window-excursion
        (delete-other-windows)
        (select-window (display-buffer-in-side-window
                        (get-buffer-create "*side*") '((side . left) (dedicated . t))))
        (my/agents--go-to-workspace "a")
        (should-not (window-parameter nil 'window-side))
        (my/agents--go-to-workspace "gone")
        (should (equal switched '("a")))
        (delete-other-windows)))))

(ert-deftest my/agents-git-fetch-from-a-deleted-folder ()
  "The timer runs in whichever buffer is current: its folder may be gone."
  (let ((my/agents--git-processes (make-hash-table :test #'equal))
        (my/agents--git (make-hash-table :test #'equal))
        (default-directory "/nonexistent/"))
    (cl-letf (((symbol-function 'my/agents--render) #'ignore))
      (my/agents--git-fetch (list "/nonexistent/"))
      (while (accept-process-output nil 0.1))
      (should (string-search "/nonexistent"
                             (plist-get (gethash "/nonexistent/" my/agents--git) :error))))))

(ert-deftest my/agents-git-fetch-reads-a-repository ()
  "The real git, on a repository made here: one change, no upstream."
  (let* ((root (file-name-as-directory (make-temp-file "agents-git" t)))
         (my/agents--git (make-hash-table :test #'equal))
         (my/agents--git-processes (make-hash-table :test #'equal))
         (default-directory root))
    (unwind-protect
        (progn
          (call-process "git" nil nil nil "init" "--quiet" "--initial-branch=main")
          (with-temp-file (expand-file-name "a.txt" root) (insert "a\n"))
          (my/agents--git-fetch (list root))
          ;; Until the sentinel has stored the status, not only until git
          ;; exits: Emacs can run the sentinel a little after that
          (with-timeout (10 (error "No git status after 10 s"))
            (while (not (gethash root my/agents--git))
              (accept-process-output nil 0.05)))
          (should (equal (gethash root my/agents--git)
                         '(:changed 1 :branch "main" :upstream nil :ahead nil))))
      (delete-directory root t))))

;;; The list in each workspace, below treemacs

(defmacro my/test-with-frame (&rest body)
  "Run BODY in one window on *scratch*, outside main, with no refresh.
The workspace is \"proj\"; the timer is off."
  (declare (indent 0))
  `(let ((my/agents-row-functions nil)
          (+workspaces-main "main")
          (switched nil))
     (cl-letf (((symbol-function '+workspace-current-name) (lambda () "proj"))
               ((symbol-function '+workspace-list-names) (lambda () '("main" "proj")))
               ((symbol-function '+workspace-switch)
                (lambda (name &rest _) (setq switched name))))
       (ignore switched)
       (unwind-protect
           (progn
             (switch-to-buffer "*scratch*")
             (ignore-errors (delete-other-windows))
             ,@body)
         (when (get-buffer my/agents-buffer-name)
           (kill-buffer my/agents-buffer-name))
         (when (timerp my/agents--timer)
           (cancel-timer my/agents--timer)
           (setq my/agents--timer nil))
         (dolist (window (window-list))
           (when (window-parameter window 'window-side)
             (delete-window window)))))))

(defun my/test-fake-treemacs ()
  "Show a buffer where treemacs puts its own: the left side, slot -1."
  (display-buffer-in-side-window (get-buffer-create " fake-treemacs")
                                 '((side . left) (slot . -1))))

(ert-deftest my/agents-side-below-treemacs ()
  "The list goes at the bottom of the left column, whichever opens first."
  (my/test-with-frame
    (let* ((treemacs (my/test-fake-treemacs))
           (agents (my/agents-show-in-side)))
      (should (eq (window-buffer agents) (get-buffer my/agents-buffer-name)))
      (should (eq (window-parameter agents 'window-side) 'left))
      (should (= (window-left-column agents) (window-left-column treemacs)))
      (should (> (window-top-line agents) (window-top-line treemacs)))
      ;; Shown once per frame, however often it is asked for
      (should (eq (my/agents-show-in-side) agents))))
  (my/test-with-frame
    (let* ((agents (my/agents-show-in-side))
           (treemacs (my/test-fake-treemacs)))
      (should (> (window-top-line agents) (window-top-line treemacs))))))

(ert-deftest my/agents-side-survives-delete-other-windows ()
  "C-x 1 keeps it, as it keeps treemacs, even after a workspace switch."
  (my/test-with-frame
    (let ((main (selected-window)))
      (my/agents-show-in-side)
      (delete-other-windows main)
      (should (get-buffer-window my/agents-buffer-name))
      ;; A workspace switch saves the layout and puts it back
      (let ((state (window-state-get (frame-root-window))))
        (delete-window (get-buffer-window my/agents-buffer-name))
        (window-state-put state (frame-root-window) t))
      (delete-other-windows (get-mru-window))
      (should (get-buffer-window my/agents-buffer-name)))))

(ert-deftest my/agents-command-stays-in-workspace ()
  "C-c o a outside main focuses the list in this workspace."
  (my/test-with-frame
    (my/agents)
    (should-not switched)
    (should (eq (window-buffer) (get-buffer my/agents-buffer-name)))
    (should (eq (window-parameter nil 'window-side) 'left))))

(ert-deftest my/agents-visit-from-side-keeps-list ()
  "RET in the side list keeps it, and the agent opens in the main area."
  (my/test-with-frame
    (let* ((agent (get-buffer-create "proj :: claude"))
           (my/agents-row-functions
            (list (lambda () (list (my/test-row 'a "done" "proj" :buffer agent))))))
      (unwind-protect
          (progn
            (my/agents)
            (my/agents--render)
            (goto-char (my/agents--row-position 'a))
            (my/agents-visit)
            (should (get-buffer-window my/agents-buffer-name))
            (should (eq (window-buffer) agent))
            (should-not (window-parameter nil 'window-side)))
        (kill-buffer agent)))))

(ert-deftest my/agents-visit-goes-to-the-agents-window ()
  "Over the agent shown there, not over the code, used last."
  (my/test-with-frame
    (let* ((shown (get-buffer-create "proj :: codex"))
           (agent (get-buffer-create "proj :: claude"))
           (code (window-buffer))
           (pane (split-window nil nil 'right)))
      (unwind-protect
          (progn
            (set-window-buffer pane shown)
            (my/agents--go-to agent)
            (should (eq (selected-window) pane))
            (should (eq (window-buffer pane) agent))
            (should (get-buffer-window code)))
        (kill-buffer agent)
        (kill-buffer shown)))))

;;; agents-test.el ends here
