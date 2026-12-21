;;; forge-gh-test.el --- tests for doom/lisp/forge-gh.el -*- lexical-binding: t; -*-

;; Run (no Doom, no ghub, no gh: call-process is stubbed):
;;   emacs -Q --batch -l doom/test/forge-gh-test.el -f ert-run-tests-batch-and-exit

(require 'ert)
(require 'cl-lib)

(defconst my/test-dir (file-name-directory (or load-file-name buffer-file-name)))
(load (expand-file-name "../lisp/forge-gh.el" my/test-dir) nil t)

(defmacro my/test-with-processes (table &rest body)
  "Run BODY with call-process answering from TABLE: ((PROGRAM ARGS STATUS
OUTPUT) ...).  Returns BODY's value; the calls made are in `calls'."
  (declare (indent 1))
  `(let ((calls nil))
     (cl-letf (((symbol-function 'call-process)
                (lambda (program _infile destination _display &rest args)
                  (push (cons program args) calls)
                  (let ((row (cl-find-if (lambda (r) (and (equal (nth 0 r) program)
                                                          (equal (nth 1 r) args)))
                                         ,table)))
                    (unless row (error "Unexpected call: %s %S" program args))
                    (when (eq destination t) (insert (nth 3 row)))
                    (nth 2 row)))))
       ,@body)))

(defun my/test-orig (&rest args) (cons 'orig args))

;;; The token

(ert-deftest my/forge-gh-token-for-github-comes-from-gh ()
  (my/test-with-processes '(("gh" ("auth" "token" "--hostname" "github.com") 0 "gho_x\n"))
    (should (equal (my/forge-gh-token #'my/test-orig "api.github.com" "me" 'forge)
                   "gho_x"))))

(ert-deftest my/forge-gh-token-elsewhere-is-ghub-s ()
  (my/test-with-processes nil
    (should (equal (my/forge-gh-token #'my/test-orig "gitlab.com/api/v4" "me" 'forge t 'gitlab)
                   '(orig "gitlab.com/api/v4" "me" forge t gitlab)))
    (should (null calls))))

(ert-deftest my/forge-gh-token-fails-loudly-without-a-login ()
  (my/test-with-processes '(("gh" ("auth" "token" "--hostname" "github.com") 1
                             "no oauth token found for github.com\n"))
    (let ((err (should-error (my/forge-gh-token #'my/test-orig "api.github.com" "me" 'forge)
                             :type 'user-error)))
      (should (string-match-p "gh auth login" (cadr err)))
      (should (string-match-p "no oauth token" (cadr err))))))

;;; The user name

(ert-deftest my/forge-gh-username-from-gh-when-git-has-none ()
  (my/test-with-processes '(("git" ("config" "--get" "github.user") 1 "")
                            ("gh" ("config" "get" "user" "--host" "github.com") 0 "me\n"))
    (should (equal (my/forge-gh-username #'my/test-orig "api.github.com") "me"))
    (should (equal (my/forge-gh-username #'my/test-orig) "me"))))

(ert-deftest my/forge-gh-username-git-s-wins ()
  (my/test-with-processes '(("git" ("config" "--get" "github.user") 0 "other\n"))
    (should (equal (my/forge-gh-username #'my/test-orig "api.github.com")
                   '(orig "api.github.com")))))

(ert-deftest my/forge-gh-username-elsewhere-is-ghub-s ()
  (my/test-with-processes nil
    (should (equal (my/forge-gh-username #'my/test-orig "gitlab.com/api/v4" 'gitlab)
                   '(orig "gitlab.com/api/v4" gitlab)))
    (should (null calls))))

;;; Wired into ghub

(ert-deftest my/forge-gh-advises-the-installed-ghub ()
  "ghub still has the two functions this advises, with the arguments it
passes on."
  (let ((build (format "~/.config/emacs/.local/straight/build-%s/" emacs-version)))
    (skip-unless (file-directory-p (expand-file-name "ghub" build)))
    (let ((load-path (append (file-expand-wildcards (concat build "*")) load-path)))
      (require 'ghub)
      (should (advice-member-p #'my/forge-gh-token 'ghub--token))
      (should (advice-member-p #'my/forge-gh-username 'ghub--username))
      (should (equal (help-function-arglist (advice--cd*r (symbol-function 'ghub--token)) t)
                     '(host username package &optional nocreate forge))))))
