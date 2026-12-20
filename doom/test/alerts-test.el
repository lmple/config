;;; alerts-test.el --- tests for doom/lisp/alerts.el -*- lexical-binding: t; -*-

;; Run (no Doom, no daemon, no alert package):
;;   emacs -Q --batch -l doom/test/alerts-test.el -f ert-run-tests-batch-and-exit

(require 'ert)
(require 'cl-lib)
;; Loaded now, so loading it later can't undo the tests' stubs
(require 'notifications)

(defconst my/test-dir (file-name-directory (or load-file-name buffer-file-name)))
;; Doom's macro, reduced to what alerts.el uses
(defmacro after! (feature &rest body) `(with-eval-after-load ',feature ,@body))
(load (expand-file-name "../lisp/alerts.el" my/test-dir) nil t)

;;; The style per platform

(ert-deftest my/alerts-style-per-platform ()
  (should (eq (my/alerts-style 'gnu/linux "6.18.2-arch1-1") 'notifications))
  (should (eq (my/alerts-style 'darwin nil) 'osx-notifier))
  ;; WSL's kernel names Microsoft; Windows' notifications aren't wanted
  (should (eq (my/alerts-style 'gnu/linux "6.6.87.2-microsoft-standard-WSL2") 'message))
  (should (eq (my/alerts-style 'gnu/linux nil) 'notifications))
  (should (eq (my/alerts-style 'windows-nt nil) 'message)))

(ert-deftest my/alerts-style-reaches-alert ()
  "In a fresh Emacs, the style picked here is alert's default once alert
loads, and alert has it."
  (let ((build (car (file-expand-wildcards
                     "~/.config/emacs/.local/straight/build-*/alert"))))
    (skip-unless build)
    (with-temp-buffer
      (call-process
       (expand-file-name invocation-name invocation-directory) nil t nil
       "-Q" "--batch" "-L" build
       "--eval" "(defmacro after! (f &rest b) `(with-eval-after-load ',f ,@b))"
       "-l" (expand-file-name "../lisp/alerts.el" my/test-dir)
       "--eval" "(require 'alert)"
       "--eval" "(princ (list alert-default-style (and (assq alert-default-style alert-styles) t)))")
      (should (equal (buffer-string)
                     (format "(%s t)" (my/alerts-style system-type (my/alerts--osrelease))))))))

;;; An alert that waits for an answer

(ert-deftest my/alerts-attention-desktop-closes-once-answered ()
  "Critical, so mako keeps it until clicked: the closer takes it down."
  (let (sent closed)
    (cl-letf (((symbol-function 'notifications-notify)
               (lambda (&rest args) (push args sent) 42))
              ((symbol-function 'notifications-close-notification)
               (lambda (id &rest _) (push id closed))))
      (let ((close (my/alerts-attention "Emacs" "An agent wants you" 'notifications)))
        (should (eq (plist-get (car sent) :urgency) 'critical))
        (should (equal (plist-get (car sent) :body) "An agent wants you"))
        (should-not closed)
        (funcall close)
        (should (equal closed '(42)))))))

(ert-deftest my/alerts-attention-elsewhere-goes-through-alert ()
  (let (alerted)
    (cl-letf (((symbol-function 'alert)
               (lambda (message &rest args) (push (cons message args) alerted))))
      (let ((close (my/alerts-attention "Emacs" "An agent wants you" 'osx-notifier)))
        (should (equal (car alerted)
                       '("An agent wants you" :title "Emacs" :severity urgent
                         :persistent t :style osx-notifier)))
        (should (functionp close))
        (funcall close)))))

(ert-deftest my/alerts-attention-failure-is-said ()
  "No D-Bus, say: the question still gets asked, and the message says why
no popup came."
  (let (messages)
    (cl-letf (((symbol-function 'notifications-notify)
               (lambda (&rest _) (error "No D-Bus session")))
              ((symbol-function 'message)
               (lambda (format &rest args) (push (apply #'format format args) messages))))
      (funcall (my/alerts-attention "Emacs" "An agent wants you" 'notifications))
      (should (string-match-p "No D-Bus session" (car messages))))))
