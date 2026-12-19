;;; notes-test.el --- tests for doom/lisp/notes.el -*- lexical-binding: t; -*-

;; Run (no Doom, no daemon):
;;   emacs -Q --batch -l doom/test/notes-test.el -f ert-run-tests-batch-and-exit
;; It loads the org and org-roam Doom installed, and captures for real into a
;; temporary org-directory.

(require 'ert)
(require 'cl-lib)

(defconst my/test-dir (file-name-directory (or load-file-name buffer-file-name)))
(dolist (dir (file-expand-wildcards (format "~/.config/emacs/.local/straight/build-%s/*" emacs-version)))
  (add-to-list 'load-path dir t))

;; Everything the captures write goes to temporary directories, deleted on
;; exit: the notes, org-roam's database and org-id's list of IDs
(defvar org-directory (file-name-as-directory (make-temp-file "notes-test-org" t)))
(defconst my/test-state-dir (make-temp-file "notes-test-state" t))
(setq org-roam-db-location (expand-file-name "org-roam.db" my/test-state-dir)
      org-id-locations-file (expand-file-name "org-id-locations" my/test-state-dir))
(add-hook 'kill-emacs-hook
          (lambda ()
            (delete-directory org-directory t)
            (delete-directory my/test-state-dir t)))
(load (expand-file-name "../lisp/notes.el" my/test-dir) nil t)
(require 'org-roam)
(require 'org-roam-dailies)

(defun my/test-file-text (file)
  (with-temp-buffer
    (insert-file-contents file)
    (buffer-string)))

(defun my/test-today-file ()
  (expand-file-name (format-time-string "%Y-%m-%d.org")
                    (expand-file-name org-roam-dailies-directory org-roam-directory)))

;;; Layout

(ert-deftest my/notes-roam-under-org-directory ()
  (should (equal org-roam-directory (expand-file-name "roam/" org-directory))))

(ert-deftest my/notes-agenda-covers-org-and-notes-dirs ()
  ;; Compared without trailing slashes, which org doesn't need
  (let ((files (mapcar #'directory-file-name (my/notes-agenda-files))))
    (should (member (directory-file-name org-directory) files))
    (dolist (dir (cons "" my/notes-subdirs))
      (let ((path (directory-file-name (expand-file-name dir org-roam-directory))))
        (should (member path files))
        (should (file-directory-p path))))))

(ert-deftest my/notes-agenda-reads-no-encrypted-file ()
  ;; Org lists a directory's files with this regexp: an encrypted note
  ;; (name.org plus an encryption suffix) must not match it
  (require 'org-agenda)
  (should (string-match-p org-agenda-file-regexp "meeting.org"))
  (dolist (suffix '(".gpg" ".age"))
    (should-not (string-match-p org-agenda-file-regexp (concat "meeting.org" suffix)))))

;;; Capture

(ert-deftest my/notes-thought-goes-to-today ()
  (org-roam-dailies-capture-today nil "t")
  (insert "remember the milk")
  (org-capture-finalize)
  (let ((text (my/test-file-text (my/test-today-file))))
    (should (string-match-p (format-time-string "^#\\+title: %Y-%m-%d$") text))
    (should (string-match-p "^\\* [0-9][0-9]:[0-9][0-9] remember the milk" text))))

(ert-deftest my/notes-meeting-goes-to-today-with-attendees ()
  (cl-letf (((symbol-function 'read-string)
             (lambda (prompt &rest _)
               (if (string-match-p "Attendees" prompt) "Ada, Grace" "Standup")))
            ((symbol-function 'completing-read)
             (lambda (prompt &rest _)
               (if (string-match-p "Attendees" prompt) "Ada, Grace" "Standup"))))
    (org-roam-dailies-capture-today nil "m")
    (insert "shipped the release")
    (org-capture-finalize))
  (let ((text (my/test-file-text (my/test-today-file))))
    (should (string-match-p "Standup +:meeting:" text))
    (should (string-match-p ":ATTENDEES: Ada, Grace" text))
    (should (string-match-p "^\\*\\* Actions" text))))

(ert-deftest my/notes-person-and-project-get-their-directory-and-tag ()
  (dolist (case '(("p" "Ada Lovelace" "people/ada_lovelace.org" ":person:")
                  ("j" "Release 2.0" "projects/release_2_0.org" ":project:")))
    (pcase-let ((`(,keys ,title ,file ,tag) case))
      (org-roam-capture- :keys keys :node (org-roam-node-create :title title))
      (org-capture-finalize)
      (let ((text (my/test-file-text (expand-file-name file org-roam-directory))))
        (should (string-match-p (concat "^#\\+title: " (regexp-quote title)) text))
        (should (string-match-p (concat "^#\\+filetags: " tag) text))))))

;;; notes-test.el ends here
