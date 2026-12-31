;;; open-file-test.el --- tests for doom/lisp/open-file.el -*- lexical-binding: t; -*-

;; Run (no Doom, no daemon, no agent):
;;   emacs -Q --batch -l doom/test/open-file-test.el -f ert-run-tests-batch-and-exit
;; Real files and windows; Doom's workspaces and the agents are stand-ins.

(require 'ert)
(require 'cl-lib)
;; For what its mode derives from
(require 'shell)

(defconst my/test-dir (file-name-directory (or load-file-name buffer-file-name)))
(defvar +workspaces-main "main")
;; From lisp/llm-tools.el
(defconst my/gptel-tool-denied-regexp
  (concat "\\.\\(" "gpg" "\\|age\\)\\'"))
(define-derived-mode ghostel-mode fundamental-mode "Terminal")
;; From lisp/agent-graph.el
(defun my/agent-graph-p (buffer)
  (string-prefix-p "*zoe: " (buffer-name buffer)))
;; From lisp/agent-tabs.el
(defun my/agent-buffer-p (buffer)
  (equal (buffer-name buffer) "*llama-cpp*"))
(load (expand-file-name "../lisp/open-file.el" my/test-dir) nil t)

;;; Stand-ins

(defvar my/test-root nil "The folder the projects are in.")
(defvar my/test-current nil "The workspace on screen.")
(defvar my/test-workspaces nil "The workspaces open: (NAME . PARAMETERS).")
(defvar my/test-members nil "What was added to a workspace: (NAME . BUFFER).")
(defvar my/test-secrets nil "The folder of the secret notes.")

(defun my/agents--root (dir)
  (when-let* ((top (locate-dominating-file dir ".git")))
    (file-name-as-directory (expand-file-name top))))
(defun my/worktree-name (_dir) nil)
(defun my/agents--project (buffer)
  (car (split-string (buffer-name buffer) " :: ")))
(defun my/secrets-file-p (file)
  (string-prefix-p my/test-secrets (file-truename file)))
(defun my/worktrees--target (caller) caller)
(defun my/agent-helpers--target-buffer (caller) (get-buffer caller))
(defun +workspace-current-name () my/test-current)
(defun +workspace-exists-p (name) (assoc name my/test-workspaces))
(defun +workspace-get (name &optional _noerror) (assoc name my/test-workspaces))
(defun persp-parameter (key workspace) (alist-get key (cdr workspace)))
(defun set-persp-parameter (key value workspace)
  (setf (alist-get key (cdr workspace)) value))
(defun persp-add-buffer (buffer workspace &rest _)
  (push (cons (car workspace) buffer) my/test-members))

(defun my/test-file (name &optional text)
  "Make file NAME, a path under the projects, and return its path."
  (let ((file (expand-file-name name my/test-root))
        ;; By an encrypted file's name, Emacs would encrypt it
        (file-name-handler-alist nil))
    (make-directory (file-name-directory file) t)
    (write-region (or text "one\ntwo\nthree\n") nil file nil 'silent)
    file))

(defun my/test-run-timers ()
  "Run what was left for just after the answer to the agent."
  (dolist (timer (seq-filter (lambda (timer)
                               (memq (timer--function timer)
                                     '(my/open-file--show my/open-file--show-pending)))
                             timer-list))
    (cancel-timer timer)
    (apply (timer--function timer) (timer--args timer))))

(defun my/test-open (path &optional line caller)
  "Call the tool as an agent does, then let Emacs do its part."
  (prog1 (my/open-file path line (or caller "app :: codex"))
    (my/test-run-timers)))

(defmacro my/test-with-projects (&rest body)
  "Run BODY with projects app and lib, app on screen: code beside its agent.
The agent's window is selected, as when you talk to it."
  `(let* ((my/test-root (file-truename (file-name-as-directory
                                       (make-temp-file "open-file" t))))
          (my/test-secrets (expand-file-name "private/" my/test-root))
          (my/test-current "app")
          (my/test-workspaces (list (list "main") (list "app") (list "lib")))
          (my/test-members nil)
          (before (buffer-list))
          (code (find-file-noselect (my/test-file "app/code.py")))
          (agent (get-buffer-create "app :: codex")))
     (make-directory (expand-file-name "app/.git" my/test-root) t)
     (make-directory (expand-file-name "lib/.git" my/test-root) t)
     (unwind-protect
         (save-window-excursion
           (with-current-buffer agent
             (ghostel-mode)
             (setq default-directory (expand-file-name "app/" my/test-root)))
           (delete-other-windows)
           (switch-to-buffer code)
           (select-window (split-window-right))
           (switch-to-buffer agent)
           ,@body)
       (dolist (buffer (seq-difference (buffer-list) before))
         (with-current-buffer buffer (set-buffer-modified-p nil))
         (kill-buffer buffer))
       (delete-directory my/test-root t))))

(defun my/test-shown ()
  "The names of the files and buffers on screen, sorted."
  (sort (mapcar (lambda (window) (buffer-name (window-buffer window)))
                (window-list nil 'never))
        #'string<))

;;; In the workspace on screen

(ert-deftest open-file-goes-over-the-code ()
  "Over the code, not the agent, and the cursor stays where it is."
  (my/test-with-projects
   (my/test-file "app/spec.md")
   (should (string-match-p "app" (my/test-open "spec.md")))
   (should (equal (my/test-shown) '("app :: codex" "spec.md")))
   (should (eq (window-buffer) agent))
   (should (equal (mapcar #'car my/test-members) '("app")))))

(ert-deftest open-file-at-a-line ()
  (my/test-with-projects
   (my/test-open (my/test-file "app/spec.md") "3")
   (should (equal (with-selected-window (get-buffer-window "spec.md")
                    (line-number-at-pos))
                  3))
   (should-error (my/open-file "spec.md" "three" "app :: codex"))))

(ert-deftest open-file-never-takes-the-window-you-are-in ()
  "What you type must not land in a file an agent opened."
  (my/test-with-projects
   (select-window (get-buffer-window code))
   (my/test-open (my/test-file "app/spec.md"))
   (should (eq (window-buffer) code))
   (should (equal (my/test-shown) '("app :: codex" "code.py" "spec.md")))
   ;; The next one goes over it: no window more for each file
   (my/test-open (my/test-file "app/plan.md"))
   (should (equal (my/test-shown) '("app :: codex" "code.py" "plan.md")))))

(defun my/test-picture (name)
  "Return a buffer of picture NAME, as `image-mode' leaves one.
Not by that mode, which needs a display.  Its buffer isn't read-only, only
its text is."
  (with-current-buffer (find-file-noselect (my/test-file name))
    (setq major-mode 'image-mode)
    (current-buffer)))

(ert-deftest open-file-goes-over-the-picture-you-are-in ()
  "Nothing is typed into a picture: no window more beside the agent."
  (my/test-with-projects
   (let ((window (get-buffer-window code)))
     (select-window window)
     (switch-to-buffer (my/test-picture "app/one.svg"))
     (my/test-open (my/test-file "app/two.txt"))
     (should (equal (my/test-shown) '("app :: codex" "two.txt")))
     (should (eq (selected-window) window)))))

(ert-deftest open-file-goes-over-the-read-only-buffer-you-are-in ()
  "A PDF, whose modes make it read-only, or any other one."
  (my/test-with-projects
   (select-window (get-buffer-window code))
   (setq buffer-read-only t)
   (my/test-open (my/test-file "app/spec.md"))
   (should (equal (my/test-shown) '("app :: codex" "spec.md")))
   ;; Which you can edit: the next one goes elsewhere
   (my/test-open (my/test-file "app/plan.md"))
   (should (equal (my/test-shown) '("app :: codex" "plan.md" "spec.md")))
   (should (equal (buffer-name (window-buffer)) "spec.md"))))

(ert-deftest open-file-prefers-another-window-to-the-one-you-are-in ()
  (my/test-with-projects
   (let ((picture (my/test-picture "app/one.svg")))
     (select-window (get-buffer-window code))
     (select-window (split-window-below))
     (switch-to-buffer picture)
     ;; Another file's
     (my/test-open (my/test-file "app/spec.md"))
     (should (equal (my/test-shown) '("app :: codex" "one.svg" "spec.md")))
     ;; Or, with none, one that holds no file
     (set-window-buffer (get-buffer-window "spec.md") (get-buffer-create "*notes*"))
     (my/test-open (my/test-file "app/plan.md"))
     (should (equal (my/test-shown) '("app :: codex" "one.svg" "plan.md")))
     ;; The one that shows it already, even so
     (my/test-open (expand-file-name "app/one.svg" my/test-root))
     (should (equal (my/test-shown) '("app :: codex" "one.svg" "plan.md"))))))

(ert-deftest open-file-never-goes-over-a-shell ()
  "Whether you are in it or not, and read-only, as term's is, or not."
  (dolist (mode '(ghostel-mode shell-mode eshell-mode term-mode))
    (dolist (selected '(nil t))
      (my/test-with-projects
       (with-selected-window (get-buffer-window code)
         (switch-to-buffer (get-buffer-create "a shell"))
         (setq major-mode mode buffer-read-only t))
       (when selected (select-window (get-buffer-window "a shell")))
       (my/test-open (my/test-file "app/spec.md"))
       (ert-info ((format "%s, selected: %s" mode selected))
         (should (equal (my/test-shown) '("a shell" "app :: codex" "spec.md"))))))))

(ert-deftest open-file-never-goes-over-a-chat ()
  "gptel's, an agent like the others, though its buffer is no terminal."
  (my/test-with-projects
   (set-window-buffer (get-buffer-window code) (get-buffer-create "*llama-cpp*"))
   (my/test-open (my/test-file "app/spec.md"))
   (should (equal (my/test-shown) '("*llama-cpp*" "app :: codex" "spec.md")))))

(ert-deftest open-file-goes-over-an-agent-s-graph ()
  "Which stays a tab away; but not while you are in it, where your keys
would land in the file."
  (my/test-with-projects
   (let ((graph (get-buffer-create "*zoe: app codex*"))
         (window (get-buffer-window code)))
     (with-current-buffer graph (ghostel-mode) (setq buffer-read-only t))
     (set-window-buffer window graph)
     (my/test-open (my/test-file "app/spec.md"))
     (should (equal (my/test-shown) '("app :: codex" "spec.md")))
     (set-window-buffer window graph)
     (select-window window)
     (my/test-open (my/test-file "app/plan.md"))
     (should (eq (window-buffer) graph))
     (should (equal (my/test-shown) '("*zoe: app codex*" "app :: codex" "plan.md"))))))

(ert-deftest open-file-leaves-dedicated-and-side-windows ()
  "Over a picture too, with you in it."
  (my/test-with-projects
   (select-window (get-buffer-window code))
   (switch-to-buffer (my/test-picture "app/one.svg"))
   (set-window-dedicated-p (selected-window) t)
   (my/test-open (my/test-file "app/spec.md"))
   (should (equal (my/test-shown) '("app :: codex" "one.svg" "spec.md"))))
  (my/test-with-projects
   (let ((picture (my/test-picture "app/one.svg")))
     (delete-window (get-buffer-window code))
     (select-window (display-buffer-in-side-window picture '((side . left))))
     (my/test-open (my/test-file "app/spec.md"))
     (should (equal (my/test-shown) '("app :: codex" "one.svg" "spec.md"))))))

(ert-deftest open-file-beside-an-agent-alone ()
  (my/test-with-projects
   (delete-other-windows)
   (my/test-open (my/test-file "app/spec.md"))
   (should (eq (window-buffer) agent))
   (should (equal (my/test-shown) '("app :: codex" "spec.md")))))

(ert-deftest open-file-shows-it-where-it-already-is ()
  (my/test-with-projects
   (my/test-open (my/test-file "app/code.py") "2")
   (should (equal (my/test-shown) '("app :: codex" "code.py")))))

(ert-deftest open-file-reads-it-again-without-asking ()
  "The agent has just written it: Emacs must show that, and not ask."
  (my/test-with-projects
   (my/test-file "app/code.py" "new\n")
   (set-file-times (expand-file-name "app/code.py" my/test-root)
                   (time-add nil 10))
   (my/test-open "code.py")
   (should (equal (with-current-buffer code (buffer-string)) "new\n"))))

(ert-deftest open-file-keeps-your-unsaved-changes ()
  (my/test-with-projects
   (with-current-buffer code (insert "mine "))
   (my/test-file "app/code.py" "new\n")
   (set-file-times (expand-file-name "app/code.py" my/test-root)
                   (time-add nil 10))
   (my/test-open "code.py")
   (should (string-prefix-p "mine " (with-current-buffer code (buffer-string))))))

;;; Only in the workspace it belongs to

(ert-deftest open-file-waits-in-a-workspace-not-on-screen ()
  (my/test-with-projects
   (let ((notes (my/test-file "lib/notes.md"))
         (plan (my/test-file "lib/plan.md")))
     (should (string-match-p "lib" (my/test-open notes)))
     (my/test-open plan "2")
     ;; Nothing here, not even a buffer
     (should (equal (my/test-shown) '("app :: codex" "code.py")))
     (should-not (find-buffer-visiting notes))
     (should-not my/test-members)
     ;; Until you go there: the last one is on top, the other a buffer
     (setq my/test-current "lib")
     (my/open-file--arrive-h)
     (my/test-run-timers)
     (should (get-buffer-window (find-buffer-visiting plan)))
     (should (find-buffer-visiting notes))
     (should (equal (delete-dups (mapcar #'car my/test-members)) '("lib")))
     ;; Once
     (should-not (persp-parameter 'my/open-file-pending (+workspace-get "lib"))))))

(ert-deftest open-file-that-waited-goes-over-the-code-you-come-to ()
  "You have just arrived: nothing is being typed there."
  (my/test-with-projects
   (my/test-open (my/test-file "lib/notes.md"))
   (setq my/test-current "lib")
   (select-window (get-buffer-window code))
   (my/open-file--arrive-h)
   (my/test-run-timers)
   (should (equal (my/test-shown) '("app :: codex" "notes.md")))))

(ert-deftest open-file-leaves-out-a-waiting-file-since-deleted ()
  (my/test-with-projects
   (let ((notes (my/test-file "lib/notes.md")))
     (my/test-open notes)
     (delete-file notes)
     (setq my/test-current "lib")
     (my/open-file--arrive-h)
     (my/test-run-timers)
     (should-not (find-buffer-visiting notes)))))

(ert-deftest open-file-stays-put-when-you-leave-first ()
  "You pass through a workspace: what waits there waits on."
  (my/test-with-projects
   (let ((notes (my/test-file "lib/notes.md")))
     (my/test-open notes)
     (setq my/test-current "lib")
     (my/open-file--arrive-h)
     (setq my/test-current "app")
     (my/test-run-timers)
     (should-not (find-buffer-visiting notes))
     (should (persp-parameter 'my/open-file-pending (+workspace-get "lib"))))))

(ert-deftest open-file-of-no-open-project-goes-to-the-agents ()
  "A picture in /tmp, a project without a workspace: with who opened it."
  (my/test-with-projects
   (should (equal (my/open-file--workspace (my/test-file "tmp/plot.txt") agent) "app"))
   (make-directory (expand-file-name "other/.git" my/test-root) t)
   (should (equal (my/open-file--workspace (my/test-file "other/a.txt") agent) "app"))
   (should (equal (my/open-file--workspace (my/test-file "tmp/plot.txt") nil) "main"))))

;;; Refused

(ert-deftest open-file-refuses-secrets-and-what-is-not-there ()
  (my/test-with-projects
   (let ((secret (my/test-file "private/plan.org"))
         (link (expand-file-name "app/link.org" my/test-root)))
     (make-symbolic-link secret link)
     (dolist (path (list secret link "../private/plan.org"
                         (my/test-file (concat "app/notes.org." "gpg"))
                         (my/test-file "app/notes.org.age")
                         "/ssh:host:/etc/hosts" "nothing-there.md" ""))
       (should-error (my/open-file path nil "app :: codex"))))
   ;; Whose folder would it be relative to?
   (should-error (my/open-file "code.py" nil ""))
   (should (equal (my/test-shown) '("app :: codex" "code.py")))))

(ert-deftest open-file-refuses-what-is-too-large ()
  "A file of the largest size still opens; one byte more doesn't."
  (my/test-with-projects
   (let ((my/open-file-max-bytes 10))
     (my/test-file "app/fits.txt" (make-string 10 ?a))
     (my/test-file "app/large.txt" (make-string 11 ?a))
     (my/test-open "fits.txt")
     (should (get-buffer-window "fits.txt"))
     (should (string-match-p
              "too large"
              (cadr (should-error (my/test-open "large.txt")))))
     (should-not (get-buffer "large.txt")))))

;;; From treemacs

(defvar my/test-node nil "The path of the line you are on in treemacs.")
(defun treemacs-current-button () (and my/test-node 'button))
(defun treemacs--nearest-path (_button) my/test-node)
(defun treemacs-visit-node-in-most-recently-used-window (&optional _arg)
  "Where treemacs' own goes."
  (select-window (get-mru-window (selected-frame) nil t))
  (find-file my/test-node))

(ert-deftest open-file-from-treemacs-goes-over-the-code ()
  "Whichever window you were in last; where it is already, if it is shown."
  (my/test-with-projects
   (let ((tree (display-buffer-in-side-window (get-buffer-create "tree")
                                              '((side . left))))
         (pane (get-buffer-window code))
         (my/test-node (my/test-file "app/spec.md")))
     ;; Talking to the agent, then to treemacs
     (select-window (get-buffer-window agent))
     (select-window tree)
     (my/open-file-from-treemacs)
     (should (eq (selected-window) pane))
     (should (equal (my/test-shown) '("app :: codex" "spec.md" "tree")))
     ;; Shown in a second window: there, not twice
     (let ((second (with-selected-window pane (split-window-below))))
       (set-window-buffer second code)
       (setq my/test-node (buffer-file-name code))
       (select-window tree)
       (my/open-file-from-treemacs)
       (should (eq (selected-window) second))
       (delete-window second))
     ;; The agent alone: beside it
     (delete-window pane)
     (select-window tree)
     (my/open-file-from-treemacs)
     (should (equal (my/test-shown) '("app :: codex" "code.py" "tree"))))))
