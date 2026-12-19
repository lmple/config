;;; notes-tools-test.el --- tests for doom/lisp/notes-tools.el -*- lexical-binding: t; -*-

;; Run (no Doom, no daemon, no server):
;;   emacs -Q --batch -l doom/test/notes-tools-test.el -f ert-run-tests-batch-and-exit
;; It loads the gptel, org and org-roam Doom installed, and writes into a
;; temporary org-directory.

(require 'ert)

(defconst my/test-dir (file-name-directory (or load-file-name buffer-file-name)))
(dolist (dir (file-expand-wildcards (format "~/.config/emacs/.local/straight/build-%s/*" emacs-version)))
  (add-to-list 'load-path dir t))

;; Doom's macro, reduced to what these files use
(defmacro after! (feature &rest body) `(with-eval-after-load ',feature ,@body))
(defvar savehist-save-hook nil)
;; The notes, org-roam's database and org-id's list of IDs go to temporary
;; directories, deleted on exit
(defvar org-directory (file-name-as-directory (make-temp-file "notes-tools-test-org" t)))
(defconst my/test-state-dir (make-temp-file "notes-tools-test-state" t))
(setq org-roam-db-location (expand-file-name "org-roam.db" my/test-state-dir)
      org-id-locations-file (expand-file-name "org-id-locations" my/test-state-dir))
(add-hook 'kill-emacs-hook
          (lambda ()
            (delete-directory org-directory t)
            (delete-directory my/test-state-dir t)))
(load (expand-file-name "../lisp/secrets.el" my/test-dir) nil t)
(load (expand-file-name "../lisp/llm-tools.el" my/test-dir) nil t)
(load (expand-file-name "../lisp/notes.el" my/test-dir) nil t)
(load (expand-file-name "../lisp/notes-tools.el" my/test-dir) nil t)
(require 'gptel)
(require 'org-roam)

(defun my/test-text (file)
  (with-temp-buffer
    (insert-file-contents file)
    (buffer-string)))

(defun my/test-how-many (text regexp)
  (with-temp-buffer (insert text) (goto-char (point-min)) (how-many regexp)))

(defmacro my/test-fresh-notes (&rest body)
  "Run BODY with no notes yet."
  `(progn
     (delete-directory org-roam-directory t)
     (make-directory org-roam-directory t)
     ,@body))

;;; add_to_daily_note

(ert-deftest notes-tools-daily-starts-the-note-and-appends ()
  (my/test-fresh-notes
   (with-temp-buffer
     (should (string-match-p "Added" (my/notes-add-to-daily "Standup\nnotes" "Shipped it.")))
     (my/notes-add-to-daily "Call with Ada" "** TODO send the slides\n* Context\nAbout the release.")
     (let ((text (my/test-text (my/notes-daily-file))))
       ;; A node: ID first, then the date as title
       (should (string-match-p "\\`:PROPERTIES:\n:ID: +[-0-9a-f]+\n:END:\n" text))
       (should (string-match-p (format-time-string "^#\\+title: %Y-%m-%d$") text))
       (should (string-match-p "^\\* [0-9][0-9]:[0-9][0-9] Standup notes\nShipped it\\.$" text))
       (should (string-match-p "^\\* [0-9][0-9]:[0-9][0-9] Call with Ada$" text))
       ;; The body's headings go one level down, under the entry
       (should (string-match-p "^\\*\\*\\* TODO send the slides$" text))
       (should (string-match-p "^\\*\\* Context$" text))
       ;; One ID: the second call appended
       (should (= 1 (my/test-how-many text ":ID:")))))))

(ert-deftest notes-tools-daily-appends-after-a-missing-newline ()
  (my/test-fresh-notes
   (with-temp-buffer
     (make-directory (file-name-directory (my/notes-daily-file)) t)
     (with-temp-file (my/notes-daily-file) (insert "#+title: today\n* 09:00 First"))
     (my/notes-add-to-daily "Second")
     (should (string-match-p "^\\* 09:00 First\n\\* [0-9:]+ Second\n\\'"
                             (my/test-text (my/notes-daily-file)))))))

(ert-deftest notes-tools-daily-refuses-a-title-less-entry ()
  (my/test-fresh-notes
   (with-temp-buffer
     (should-error (my/notes-add-to-daily " \n "))
     (should-not (file-exists-p (my/notes-daily-file))))))

;;; create_note

(ert-deftest notes-tools-create-each-kind-where-capture-would ()
  (my/test-fresh-notes
   (with-temp-buffer
     (my/notes-create "person" "Ada Lovelace" "Works on the engine.")
     (my/notes-create "project" "Release 2.0")
     (my/notes-create "note" "Why we cache")
     (let ((ada (my/test-text (expand-file-name "people/ada_lovelace.org" org-roam-directory))))
       (should (string-match-p "\\`:PROPERTIES:\n:ID: +[-0-9a-f]+\n:END:\n#\\+title: Ada Lovelace\n#\\+filetags: :person:\n" ada))
       (should (string-match-p "Works on the engine\\." ada)))
     (should (file-exists-p (expand-file-name "projects/release_2_0.org" org-roam-directory)))
     (should (directory-files org-roam-directory nil "\\`[0-9]\\{14\\}-why_we_cache\\.org\\'"))
     ;; org-roam knows them at once
     (should (org-roam-db-query [:select title :from nodes :where (= title "Ada Lovelace")])))))

(ert-deftest notes-tools-create-refuses-an-existing-note-or-unknown-kind ()
  (my/test-fresh-notes
   (with-temp-buffer
     (my/notes-create "person" "Grace Hopper" "First.")
     (should-error (my/notes-create "person" "Grace Hopper" "Second."))
     (should-not (string-match-p "Second" (my/test-text (expand-file-name "people/grace_hopper.org"
                                                                          org-roam-directory))))
     (should-error (my/notes-create "recipe" "Bread")))))

;;; Refusals: secrets and places

(ert-deftest notes-tools-refuse-in-a-secret-chat ()
  (my/test-fresh-notes
   (with-temp-buffer
     (setq-local my/gptel-holds-secrets t)
     (should-error (my/notes-add-to-daily "The door code" "1234"))
     (should-error (my/notes-create "note" "The door code" "1234"))
     (should-not (directory-files-recursively org-roam-directory "\\.org\\'")))))

(ert-deftest notes-tools-refuse-outside-the-notes-or-into-secrets ()
  (with-temp-buffer
    ;; A misconfigured notes directory: the secrets directory itself
    (let ((org-roam-directory my/secrets-dir))
      (should-error (my/notes-add-to-daily "Leak" "text"))
      (should-error (my/notes-create "note" "Leak" "text")))
    (should-error (my/notes--check-target (expand-file-name "elsewhere.org" org-directory)))))

(ert-deftest notes-tools-refuse-over-unsaved-changes ()
  (my/test-fresh-notes
   (with-temp-buffer
     (my/notes-add-to-daily "First")
     (let ((buffer (find-file-noselect (my/notes-daily-file))))
       (unwind-protect
           (progn
             (with-current-buffer buffer (insert "typing"))
             (should-error (my/notes-add-to-daily "Second")))
         (with-current-buffer buffer (set-buffer-modified-p nil))
         (kill-buffer buffer))))))

;;; The tools

(ert-deftest notes-tools-registered-and-ask ()
  (dolist (name '("add_to_daily_note" "create_note"))
    (let ((tool (seq-find (lambda (tool) (equal (gptel-tool-name tool) name)) gptel-tools)))
      (should tool)
      (should (gptel-tool-confirm tool)))))

(ert-deftest notes-tools-errors-reach-the-model-as-text ()
  (with-temp-buffer
    (setq-local my/gptel-holds-secrets t)
    (let ((tool (seq-find (lambda (tool) (equal (gptel-tool-name tool) "create_note")) gptel-tools)))
      (should (string-prefix-p "Error: This chat holds text"
                               (funcall (gptel-tool-function tool) "note" "x" "y"))))))

;;; notes-tools-test.el ends here
