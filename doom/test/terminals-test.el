;;; terminals-test.el --- tests for doom/lisp/terminals.el -*- lexical-binding: t; -*-

;; Run (no Doom, no daemon, no ghostel or zellij):
;;   emacs -Q --batch -l doom/test/terminals-test.el -f ert-run-tests-batch-and-exit
;; Covers how a new terminal is named after its workspace; Doom's workspaces
;; and the zellij sessions are stubbed.

(require 'ert)
(require 'cl-lib)
(require 'project)

(defconst my/test-dir (file-name-directory (or load-file-name buffer-file-name)))

;; Doom's macros, reduced to what terminals.el uses at load time
(defmacro after! (feature &rest body) `(with-eval-after-load ',feature ,@body))
(defmacro map! (&rest _) nil)
(defmacro use-package! (&rest _) nil)
(load (expand-file-name "../lisp/terminals.el" my/test-dir) nil t)

(defmacro my/test-in-workspace (workspace directory &rest body)
  "Run BODY in Doom workspace WORKSPACE, from DIRECTORY."
  (declare (indent 2))
  `(let ((default-directory ,directory))
     (cl-letf (((symbol-function '+workspace-current-name)
                (lambda () ,workspace)))
       ,@body)))

(defmacro my/test-with-project (var &rest body)
  "Run BODY with VAR bound to a new project's root, a git repository."
  (declare (indent 1))
  `(let ((,var (file-name-as-directory (make-temp-file "myproj" t))))
     (unwind-protect
         (progn (make-directory (expand-file-name ".git" ,var))
                ,@body)
       (delete-directory ,var t))))

(ert-deftest my/workspace-terminal-names-outside-a-project ()
  "A workspace with no project of its own names the terminal after itself."
  (let ((dir (file-name-as-directory (make-temp-file "plain" t))))
    (unwind-protect
        (my/test-in-workspace "main" dir
          (should (equal (my/workspace-terminal-names "term-1")
                         '("main :: term-1" . "emacs-main-term-1"))))
      (delete-directory dir t))))

(ert-deftest my/workspace-terminal-names-in-its-project ()
  "In a project's workspace, the names are the project's, as C-c o T's."
  (my/test-with-project root
    (let ((project (file-name-nondirectory (directory-file-name root))))
      (my/test-in-workspace project (expand-file-name "sub/" root)
        (should (equal (my/workspace-terminal-names "term-1")
                       (my/project-terminal-names "term-1")))
        (should (equal (car (my/workspace-terminal-names "term-1"))
                       (format "%s :: term-1" project)))))))

(ert-deftest my/workspace-terminal-names-follow-the-workspace ()
  "A project's file opened from another workspace gives that workspace's."
  (my/test-with-project root
    (my/test-in-workspace "main" root
      (should (equal (my/workspace-terminal-names "term-1")
                     '("main :: term-1" . "emacs-main-term-1"))))))

(ert-deftest my/free-terminal-names-skips-taken ()
  "Neither an open buffer nor a live session's name is taken again."
  (let ((names (lambda (name) (cons (concat "ws :: " name)
                                    (concat "emacs-ws-" name))))
        (buffer (get-buffer-create "ws :: term-1")))
    (unwind-protect
        (progn
          (should (equal (my/free-terminal-names names '("emacs-ws-term-2"))
                         '("ws :: term-3" . "emacs-ws-term-3")))
          (kill-buffer buffer)
          (should (equal (my/free-terminal-names names nil)
                         '("ws :: term-1" . "emacs-ws-term-1"))))
      (when (buffer-live-p buffer) (kill-buffer buffer)))))

(ert-deftest my/ghostel-new-opens-a-workspace-terminal ()
  "ghostel-new starts here, in a zellij session of the current workspace."
  (let ((dir (file-name-as-directory (make-temp-file "plain" t)))
        opened)
    (unwind-protect
        (my/test-in-workspace "org" dir
          (cl-letf (((symbol-function 'my/zellij-live-sessions)
                     (lambda () '("emacs-org-term-1")))
                    ((symbol-function 'my/ghostel-session)
                     (lambda (&rest args) (setq opened args) 'terminal))
                    ;; ghostel isn't loaded: only the advice runs
                    ((symbol-function 'ghostel-new) #'ignore))
            (advice-add 'ghostel-new :override #'my/workspace-ghostel-new)
            (should (eq (ghostel-new) 'terminal))
            (should (equal opened
                           (list dir "org :: term-2" "emacs-org-term-2")))))
      (delete-directory dir t))))

;;; terminals-test.el ends here
