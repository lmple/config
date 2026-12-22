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
;; Doom's macro, reduced to what lisp/secrets.el uses
(defmacro after! (feature &rest body) `(with-eval-after-load ',feature ,@body))
(defvar savehist-save-hook nil)
(load (expand-file-name "../lisp/secrets.el" my/test-dir) nil t)
(load (expand-file-name "../lisp/notes.el" my/test-dir) nil t)
(require 'org-roam)
(require 'org-roam-dailies)
;; As Doom's org +roam2 does: saving a note updates the database
(org-roam-db-autosync-mode 1)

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

;;; Capture from Firefox, through the links its bookmarks open

(require 'org-protocol)

(defun my/test-protocol (protocol &rest params)
  "Open org-protocol://PROTOCOL?PARAMS as emacsclient would hand it over:
PARAMS are (KEY . VALUE), each value encoded as the bookmark's
encodeURIComponent does."
  (org-protocol-check-filename-for-protocol
   (concat "org-protocol://" protocol "?"
           (mapconcat (pcase-lambda (`(,key . ,value))
                        (concat key "=" (url-hexify-string value)))
                      params
                      "&"))
   nil nil))

(defun my/test-notes-with (text)
  "The notes outside daily/ whose text contains TEXT."
  (seq-filter (lambda (file)
                (and (not (string-match-p "/daily/" file))
                     (string-search text (my/test-file-text file))))
              (directory-files-recursively org-roam-directory "\\.org\\'")))

(ert-deftest my/notes-quote-only-a-selection ()
  (should (equal (my/notes-quote "  a line \n") "#+begin_quote\na line\n#+end_quote\n"))
  (should (equal (my/notes-quote "") ""))
  (should (equal (my/notes-quote nil) "")))

(ert-deftest my/notes-clip-goes-to-today ()
  (my/test-protocol "roam-today" '("url" . "https://example.org/a?b=1&c=2")
                    '("title" . "Some & page") '("body" . "the quoted bit"))
  (let ((text (my/test-file-text (my/test-today-file))))
    (should (string-match-p
             (regexp-quote "[[https://example.org/a?b=1&c=2][Some & page]]") text))
    (should (string-match-p "^\\* [0-9][0-9]:[0-9][0-9] \\[\\[https://example.org/a" text))
    (should (string-match-p "#\\+begin_quote\nthe quoted bit\n#\\+end_quote" text)))
  ;; Done at once: no capture left waiting
  (should-not (get-buffer "CAPTURE-*")))

(ert-deftest my/notes-clip-without-selection-or-title ()
  (my/test-protocol "roam-today" '("url" . "https://example.org/bare"))
  (let ((text (my/test-file-text (my/test-today-file))))
    (should (string-match-p
             (regexp-quote "[[https://example.org/bare][https://example.org/bare]]") text))))

(ert-deftest my/notes-page-note-made-then-reused ()
  (my/test-protocol "roam-note" '("ref" . "https://example.org/paper")
                    '("title" . "A paper") '("body" . "first quote"))
  (insert "my thoughts")
  (org-capture-finalize)
  ;; The page is found again through the database, not by both notes
  ;; getting the same timestamped name in the same second
  (should (org-roam-node-from-ref "https://example.org/paper"))
  (my/test-protocol "roam-note" '("ref" . "https://example.org/paper")
                    '("title" . "A paper") '("body" . "second quote"))
  (org-capture-finalize)
  (let ((files (my/test-notes-with "https://example.org/paper")))
    (should (= (length files) 1))
    (let ((text (my/test-file-text (car files))))
      (should (string-match-p "^#\\+title: A paper" text))
      (should (string-match-p ":ROAM_REFS: https://example.org/paper" text))
      (should (string-match-p "first quote\n#\\+end_quote\nmy thoughts" text))
      (should (string-match-p "second quote" text)))))

;; A page chooses its title, its text and its address: none of it may be
;; expanded as a capture template, which can run Lisp
(defvar my/test-ran nil "What a page's text got to run.")
(defun my/test-run (&rest args)
  (push args my/test-ran)
  "RAN")

(defconst my/test-hostile
  "%(my/test-run 1) ${my/test-run} %^{Prompt} %[/etc/hostname] %<%Y> %a %? 100%"
  "Every kind of template escape, as a page could write them.")

(ert-deftest my/notes-clip-runs-nothing-from-the-page ()
  (setq my/test-ran nil)
  (let ((url "https://example.org/%(my/test-run)/caf%c3%a9"))
    (my/test-protocol "roam-today" (cons "url" url)
                      (cons "title" (concat "Clip " my/test-hostile))
                      (cons "body" (concat "Body " my/test-hostile)))
    (should-not my/test-ran)
    (let ((text (my/test-file-text (my/test-today-file))))
      (should (string-search (concat "[[" url "][Clip ") text))
      (should (string-search (concat "\nBody " my/test-hostile "\n") text)))))

(ert-deftest my/notes-page-note-runs-nothing-from-the-page ()
  (setq my/test-ran nil)
  (let ((url "https://example.org/%(my/test-run)/caf%c3%a8"))
    ;; Twice: a new note, then the same one found by its address
    (dolist (body '("First " "Second "))
      (my/test-protocol "roam-note" (cons "ref" url)
                        (cons "title" (concat "Note " my/test-hostile))
                        (cons "body" (concat body my/test-hostile)))
      (org-capture-finalize))
    (should-not my/test-ran)
    (let ((files (my/test-notes-with (concat "First " my/test-hostile))))
      (should (= (length files) 1))
      (let ((text (my/test-file-text (car files))))
        (should (string-search (concat "#+title: Note " my/test-hostile "\n") text))
        (should (string-search (concat "Second " my/test-hostile) text))))))

(ert-deftest my/notes-roam-ref-runs-nothing-from-the-page ()
  ;; org-roam's own link, which a page can open without the bookmarks
  (setq my/test-ran nil)
  (my/test-protocol "roam-ref" '("template" . "r") '("ref" . "https://example.org/direct")
                    (cons "title" (concat "Direct " my/test-hostile))
                    (cons "body" (concat "Straight " my/test-hostile)))
  (org-capture-finalize)
  (should-not my/test-ran)
  (should (= (length (my/test-notes-with (concat "Straight " my/test-hostile))) 1)))

;;; Secrets stay out of org-roam

(defun my/test-write (file text)
  "Write TEXT to FILE as it is: with no file name handler, so a name ending
in .gpg isn't encrypted (which would wait for a passphrase)."
  (make-directory (file-name-directory file) t)
  (let ((file-name-handler-alist nil))
    (with-temp-file file (insert text))))

(ert-deftest my/notes-roam-skips-encrypted-files ()
  ;; Named as encrypted notes but plain inside: if org-roam opened them, the
  ;; database would hold their title
  (let ((plain (expand-file-name "plain.org" org-roam-directory))
        (hidden (list (expand-file-name "hidden.org.gpg" org-roam-directory)
                      (expand-file-name "people/hidden.org.age" org-roam-directory))))
    (my/test-write plain ":PROPERTIES:\n:ID: plain-id\n:END:\n#+title: Plain\n")
    (dolist (file hidden)
      (my/test-write file ":PROPERTIES:\n:ID: secret-id\n:END:\n#+title: Secret title\n"))
    (should (org-roam-file-p plain))
    (dolist (file hidden)
      (should-not (org-roam-file-p file))
      (should-not (member file (org-roam-list-files)))
      (with-temp-buffer
        (setq buffer-file-name file)
        (should-not (org-roam-file-p))))
    (org-roam-db-sync 'force)
    (should (org-roam-db-query [:select title :from nodes :where (= id "plain-id")]))
    (should-not (org-roam-db-query [:select * :from nodes :where (= id "secret-id")]))
    (should-not (seq-some (lambda (row) (my/notes-secret-p (car row)))
                          (org-roam-db-query [:select file :from files])))))

(ert-deftest my/notes-roam-skips-secrets-dir-even-under-roam ()
  ;; With org-roam-directory widened to all of ~/org, the secrets directory
  ;; is inside it; its files still aren't notes, encrypted or not
  (let ((org-roam-directory org-directory))
    (dolist (name '("plan.org" "sub/plan.org" "plan.org.gpg"))
      (should-not (org-roam-file-p (expand-file-name name my/secrets-dir))))
    (should (org-roam-file-p (expand-file-name "roam/plain.org" org-directory)))))

;;; notes-test.el ends here
