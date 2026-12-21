;;; llm-tools-test.el --- tests for doom/lisp/llm-tools.el -*- lexical-binding: t; -*-

;; Run (no Doom, no daemon, no gptel):
;;   emacs -Q --batch -l doom/test/llm-tools-test.el -f ert-run-tests-batch-and-exit

(require 'ert)
(require 'seq)

(defconst my/test-dir (file-name-directory (or load-file-name buffer-file-name)))
;; Doom's macro, reduced to what these files use
(defmacro after! (feature &rest body) `(with-eval-after-load ',feature ,@body))
(defvar savehist-save-hook nil)
(defvar org-directory (file-name-as-directory (make-temp-file "llm-tools-test" t)))
(add-hook 'kill-emacs-hook (lambda () (delete-directory org-directory t)))
(load (expand-file-name "../lisp/secrets.el" my/test-dir) nil t)
(load (expand-file-name "../lisp/llm-tools.el" my/test-dir) nil t)

(defun my/test-write (file)
  "Make FILE under `org-directory' hold a line to find; return its path."
  (let ((path (expand-file-name file org-directory)))
    (make-directory (file-name-directory path) t)
    (write-region "findme\n" nil path nil 'silent)
    path))

(ert-deftest llm-tools-denies-the-agents-logins ()
  (dolist (login '("~/.claude/.credentials.json" "~/.codex/auth.json" "~/.pi/agent/auth.json"))
    (should (my/gptel-tool-denied-p (expand-file-name login)))))

(ert-deftest llm-tools-search-refuses-a-directory-holding-a-denied-one ()
  "rg would read ~/.config/llama-server when asked for ~/.config."
  (my/test-write ".config/server/api-key")
  (my/test-write ".config/app/settings")
  (let ((my/gptel-tool-denied-paths
         (list (expand-file-name ".config/server/" org-directory))))
    (should-error (my/gptel-rg "findme" (expand-file-name ".config" org-directory)))
    (should (string-match-p "settings:1:findme"
                            (my/gptel-rg "findme" (expand-file-name ".config/app" org-directory))))))

(ert-deftest llm-tools-search-allows-one-rg-never-enters ()
  "A denied path under a hidden directory: rg skips it, so ~ stays searchable."
  (my/test-write ".config/server/api-key")
  (my/test-write "notes/a.org")
  (let ((my/gptel-tool-denied-paths
         (list (expand-file-name ".config/server/" org-directory))))
    (let ((found (my/gptel-rg "findme" org-directory)))
      (should (string-match-p "a\\.org:1:findme" found))
      (should-not (string-match-p "api-key" found)))))
