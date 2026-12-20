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

;;; Capture from Firefox

;; Two bookmarks in Firefox send the page here through org-protocol, which
;; Doom loads when emacsclient gets such a link (doom/org-protocol.desktop
;; hands it the link): roam-note opens the page's own note, roam-today clips
;; the page into today's note. What was selected on the page comes quoted.

(defun my/notes-quote (text)
  "TEXT, the selection on a page, as an Org quote block; \"\" when empty."
  (if (string-blank-p (or text ""))
      ""
    (format "#+begin_quote\n%s\n#+end_quote\n" (string-trim text))))

;; A page's note, tied to its URL by org-roam (ROAM_REFS): capturing the page
;; again adds to the same note.
(setq org-roam-capture-ref-templates
      '(("r" "page" plain "%i%?"
         :target (file+head "%<%Y%m%d%H%M%S>-${slug}.org" "#+title: ${title}\n")
         :unnarrowed t)))

(defconst my/notes-clip-template
  `("w" "page" entry "* %<%H:%M> %a\n%i"
    :target ,my/notes-daily-target
    :immediate-finish t)
  "A clip of a page in today's note: the time, a link to the page, the
selection. Done at once, so the browser keeps the focus.")

(defun my/notes-protocol-note (info)
  "Open org-protocol://roam-note's page (INFO's :ref) in its own note.
org-roam's roam-ref, with the selection (:body) quoted."
  (require 'org-roam-protocol)
  (org-roam-protocol-open-ref
   (list :template "r"
         :ref (plist-get info :ref)
         :title (plist-get info :title)
         :body (my/notes-quote (plist-get info :body)))))

(defun my/notes-protocol-today (info)
  "Clip org-protocol://roam-today's page (INFO's :url) into today's note.
INFO comes decoded by org-protocol."
  (require 'org-roam-dailies)
  (let* ((url (or (plist-get info :url) (user-error "roam-today: no url")))
         (title (plist-get info :title))
         (description (if (string-blank-p (or title "")) url title)))
    (org-link-store-props :link url
                          :description description
                          :annotation (org-link-make-string url description)
                          :initial (my/notes-quote (plist-get info :body)))
    ;; As org-protocol's own capture: the link above is %a, not the
    ;; buffer Emacs happens to be in
    (let ((org-capture-link-is-already-stored t)
          (org-roam-dailies-capture-templates (list my/notes-clip-template)))
      (org-roam-dailies-capture-today nil "w"))
    (message "Clipped to today's note: %s" description))
  ;; No file for emacsclient to open
  nil)

(with-eval-after-load 'org-protocol
  (add-to-list 'org-protocol-protocol-alist
               '("roam-note" :protocol "roam-note" :function my/notes-protocol-note))
  (add-to-list 'org-protocol-protocol-alist
               '("roam-today" :protocol "roam-today" :function my/notes-protocol-today)))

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
