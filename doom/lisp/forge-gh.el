;;; lisp/forge-gh.el -*- lexical-binding: t; -*-

;; Forge (pull requests and issues in magit) reads GitHub with gh's login,
;; the one the agents use too: ghub would otherwise want a second token, in
;; ~/.authinfo.gpg under USER^forge, and the user name in git's github.user,
;; on every machine.  gh keeps both (gh auth login), on Linux, macOS and WSL
;; alike.  Only github.com: another host goes through ghub's own lookup.

(defconst my/forge-gh-api-host "api.github.com"
  "The host ghub asks a token for when it means github.com.")

(defun my/forge-gh--lines (&rest args)
  "Run gh with ARGS and return its first line of output.
Fails loudly when gh fails, not logged in for example: ghub's own error
would send you to create a token this setup doesn't use."
  (with-temp-buffer
    (let ((status (apply #'call-process "gh" nil t nil args)))
      (unless (eql status 0)
        (user-error "gh %s failed (%s): %s  Run gh auth login"
                    (string-join args " ") status (string-trim (buffer-string))))
      (let ((line (car (split-string (buffer-string) "\n" t))))
        (or line (user-error "gh %s printed nothing" (string-join args " ")))))))

(defun my/forge-gh-token (orig host username package &rest args)
  "Around `ghub--token': gh's token for github.com's API HOST.
Called each time, not kept: the token stays in gh's keyring.  ORIG,
USERNAME, PACKAGE and ARGS as ghub gives them, for other hosts."
  (if (equal host my/forge-gh-api-host)
      (my/forge-gh--lines "auth" "token" "--hostname" "github.com")
    (apply orig host username package args)))

(defun my/forge-gh-username (orig &optional host &rest args)
  "Around `ghub--username': gh's login for github.com, when git's
github.user doesn't name one.  ORIG, HOST and ARGS as ghub gives them."
  (if (and (member host (list nil my/forge-gh-api-host "github.com"))
           (not (my/forge-gh--git-user)))
      (my/forge-gh--lines "config" "get" "user" "--host" "github.com")
    (apply orig host args)))

(defun my/forge-gh--git-user ()
  "git's github.user, or nil."
  (with-temp-buffer
    (and (eql (call-process "git" nil t nil "config" "--get" "github.user") 0)
         (car (split-string (buffer-string) "\n" t)))))

(with-eval-after-load 'ghub
  (advice-add 'ghub--token :around #'my/forge-gh-token)
  (advice-add 'ghub--username :around #'my/forge-gh-username))
