;;; lisp/notes.el -*- lexical-binding: t; -*-

;; The second brain (README, "Second brain"): org-roam notes under
;; ~/org/roam, a daily note per day under its daily/, and the TODOs kept in
;; the notes with one agenda over them. Doom binds the keys (C-c n r f finds
;; a note, C-c n r n captures one, C-c n r d n captures into today's note);
;; this file sets where notes go and what capture offers. The notes stay on
;; their machine: only this code is shared.

;; Doom's default too, set here so the agenda below can use it before
;; org-roam loads.
(setq org-roam-directory (file-name-as-directory (expand-file-name "roam" org-directory))
      org-roam-dailies-directory "daily/")

(defconst my/notes-subdirs '("daily" "people" "projects")
  "Directories under `org-roam-directory' that capture files notes into.")

(defconst my/notes-daily-target
  '(file+head "%<%Y-%m-%d>.org" "#+title: %<%Y-%m-%d>\n")
  "Where a daily capture goes: today's note, created with its title.")

;; A quick thought and a meeting both go to today's note, timestamped; the
;; meeting's action items are TODOs, so they reach the agenda.
(setq org-roam-dailies-capture-templates
      `(("t" "thought" entry "* %<%H:%M> %?"
         :target ,my/notes-daily-target)
        ("m" "meeting" entry
         "* %<%H:%M> %^{Meeting} :meeting:\n:PROPERTIES:\n:ATTENDEES: %^{Attendees}\n:END:\n%?\n** Actions\n"
         :target ,my/notes-daily-target)))

;; What lasts: a note, a person, a project. Meetings link to people and
;; projects, whose backlinks then list those meetings.
(setq org-roam-capture-templates
      '(("n" "note" plain "%?"
         :target (file+head "%<%Y%m%d%H%M%S>-${slug}.org" "#+title: ${title}\n")
         :unnarrowed t)
        ("p" "person" plain "%?"
         :target (file+head "people/${slug}.org" "#+title: ${title}\n#+filetags: :person:\n")
         :unnarrowed t)
        ("j" "project" plain "* Goal\n%?\n* Tasks\n"
         :target (file+head "projects/${slug}.org" "#+title: ${title}\n#+filetags: :project:\n")
         :unnarrowed t)))

(defun my/notes-agenda-files ()
  "The agenda's files: `org-directory''s own and each notes directory's.
Org reads a directory's files, not its subdirectories', so each one is
named; a missing directory would make org ask to drop it, so they're made
first. `org-agenda-file-regexp' only matches plain .org files."
  (let ((dirs (cons org-roam-directory
                    (mapcar (lambda (dir) (expand-file-name dir org-roam-directory))
                            my/notes-subdirs))))
    (dolist (dir dirs)
      (make-directory dir t))
    (cons (expand-file-name org-directory) dirs)))

;; Before org loads, so Doom, which sets it only when unset, keeps this
(setq org-agenda-files (my/notes-agenda-files))

;;; Secrets stay out of org-roam

;; Only gptel on the local model reads the secrets (README, "Secrets").
;; org-roam opens encrypted .org files as notes, and indexing one writes its
;; titles, links and tags in plain text into org-roam.db, which any agent
;; could read. So no file in `my/secrets-dir' and no encrypted file is a
;; note, wherever `org-roam-directory' points. Every way in asks
;; `org-roam-file-p': listing the files, the database sync, autosync on save.
;; `my/secrets-file-p' comes from lisp/secrets.el, loaded first: if it failed
;; to load, this fails loudly rather than letting files through.

(defun my/notes-secret-p (file)
  "Non-nil if FILE must stay out of org-roam.
That is, it's in `my/secrets-dir' or encrypted the two ways org-roam opens."
  (or (my/secrets-file-p file)
      (string-match-p "\\.\\(?:gpg\\|age\\)\\'" file)))

(define-advice org-roam-file-p (:around (fn &optional file) my/no-secrets)
  "Never count a secret or encrypted FILE as a note (`my/notes-secret-p')."
  (let ((path (or file (buffer-file-name (buffer-base-buffer)))))
    (and (not (and path (my/notes-secret-p path)))
         (funcall fn file))))
