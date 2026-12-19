;;; lisp/notes-tools.el -*- lexical-binding: t; -*-

;; gptel writes to the second brain (lisp/notes.el; README, "Second brain")
;; when asked: an entry in today's note, or a new note. Like write_file, each
;; call asks first (gptel's `:confirm'). The notes are plain text, backed up,
;; and at work searched by cloud agents, so both tools refuse in a chat that
;; holds secret text, as `remember' does (lisp/llm-memory.el). Loaded after
;; lisp/llm-tools.el, whose `after! gptel' sets the tool list this extends
;; and whose secrets checks it uses.

(defconst my/notes-kinds
  '(("note" nil nil)
    ("person" "people" "person")
    ("project" "projects" "project"))
  "What `create_note' makes: kind, directory under `org-roam-directory', tag.
The same as the capture templates in lisp/notes.el.")

(defun my/notes-daily-file ()
  "Today's note, as `org-roam-dailies-capture-today' names it."
  (expand-file-name (format-time-string "%Y-%m-%d.org")
                    (expand-file-name org-roam-dailies-directory org-roam-directory)))

(defun my/notes--one-line (text)
  "TEXT trimmed, its line breaks folded into spaces."
  (string-trim (replace-regexp-in-string "[\n\r]+" " " (or text ""))))

(defun my/notes--check-target (file)
  "Signal an error unless this chat may write FILE.
Not from a chat holding secret text, never a secret or encrypted file,
only under `org-roam-directory', and not over unsaved changes in Emacs."
  (when (my/gptel-chat-secret-p)
    (error "This chat holds text from %s, and the notes are plain text: nothing written"
           (abbreviate-file-name my/secrets-dir)))
  (when (my/notes-secret-p file)
    (error "%s is read only for the model" (abbreviate-file-name file)))
  (unless (file-in-directory-p file org-roam-directory)
    (error "%s is outside the notes (%s)" (abbreviate-file-name file)
           (abbreviate-file-name org-roam-directory)))
  (when-let* ((buffer (get-file-buffer file))
              ((buffer-modified-p buffer)))
    (error "%s has unsaved changes in Emacs: ask the user to save it first"
           (abbreviate-file-name file))))

(defun my/notes--head (title &optional tag)
  "The start of a new note: an ID, so org-roam counts it, TITLE and TAG."
  (concat (format ":PROPERTIES:\n:ID:       %s\n:END:\n" (org-id-new))
          (format "#+title: %s\n" title)
          (when tag (format "#+filetags: :%s:\n" tag))))

(defun my/notes--demote (text)
  "TEXT with each org heading one level deeper, so it stays under an entry."
  (replace-regexp-in-string "^\\(\\*+ \\)" "*\\1" text))

(defun my/notes--ends-in-newline-p (file)
  (with-temp-buffer
    (let ((file-name-handler-alist nil))
      (insert-file-contents file))
    (or (= (point-min) (point-max))
        (eq (char-before (point-max)) ?\n))))

(defun my/notes--write (file text append)
  "Write TEXT to FILE (APPEND: at its end), then refresh what shows it.
A buffer visiting FILE is reverted; org-roam's database learns of it now if
org-roam is loaded, else from Doom's sync when org-roam first needs it."
  (make-directory (file-name-directory file) t)
  (let ((file-name-handler-alist nil))
    (write-region text nil file append 'silent))
  (when-let* ((buffer (get-file-buffer file)))
    (with-current-buffer buffer
      (revert-buffer t t t)))
  (when (featurep 'org-roam)
    (org-roam-db-update-file file)))

(defun my/notes-add-to-daily (title &optional body)
  "Add an entry titled TITLE, with BODY under it, to today's note.
Return what was done, for the model."
  (require 'org-id)
  (let ((title (my/notes--one-line title))
        (file (my/notes-daily-file)))
    (when (string-empty-p title)
      (error "The entry needs a title"))
    (my/notes--check-target file)
    (let ((new (not (file-exists-p file))))
      (my/notes--write
       file
       (concat (when new (my/notes--head (format-time-string "%Y-%m-%d")))
               (when (and (not new) (not (my/notes--ends-in-newline-p file))) "\n")
               (format "* %s %s\n" (format-time-string "%H:%M") title)
               (when (and body (not (string-blank-p body)))
                 (concat (my/notes--demote (string-trim-right body)) "\n")))
       (not new)))
    (format "Added \"%s\" to %s" title (abbreviate-file-name file))))

(defun my/notes-create (kind title &optional body)
  "Create a note of KIND (see `my/notes-kinds') titled TITLE, holding BODY.
Return what was done, for the model."
  (require 'org-roam)
  (let* ((title (my/notes--one-line title))
         (spec (or (assoc kind my/notes-kinds)
                   (error "Unknown kind %S: note, person or project" kind)))
         (slug (org-roam-node-slug (org-roam-node-create :title title)))
         (file (if (nth 1 spec)
                   (expand-file-name (concat slug ".org")
                                     (expand-file-name (nth 1 spec) org-roam-directory))
                 (expand-file-name (format "%s-%s.org" (format-time-string "%Y%m%d%H%M%S") slug)
                                   org-roam-directory))))
    (when (string-empty-p title)
      (error "The note needs a title"))
    (my/notes--check-target file)
    (when (file-exists-p file)
      (error "%s already exists: ask the user before changing it" (abbreviate-file-name file)))
    (my/notes--write file
                     (concat (my/notes--head title (nth 2 spec))
                             (when (and body (not (string-blank-p body)))
                               (concat "\n" (string-trim body) "\n")))
                     nil)
    (format "Created %s" (abbreviate-file-name file))))

(after! gptel
  (setq gptel-tools
        (append gptel-tools
                (list
                 (gptel-make-tool
                  :name "add_to_daily_note"
                  :category "notes"
                  :confirm t
                  :description "Add an entry to today's note in the user's notes:
a meeting summary, a decision, a follow-up. Use it only when the user asks
you to note something down. Write TODO items as \"** TODO ...\" lines in the
body. The user is asked to approve every call."
                  :args '((:name "title" :type string
                           :description "The entry's title, one line")
                          (:name "body" :type string :optional t
                           :description "The entry's text, in org markup"))
                  :function (my/gptel-tool-safely #'my/notes-add-to-daily))
                 (gptel-make-tool
                  :name "create_note"
                  :category "notes"
                  :confirm t
                  :description "Create a new note in the user's notes: a topic
to keep (note), a person, or a project. Use it only when the user asks for a
note. Link other notes as [[id:ID][Title]] when you know their ID. Fails if
the note exists. The user is asked to approve every call."
                  :args '((:name "kind" :type string :enum ["note" "person" "project"]
                           :description "What the note is about")
                          (:name "title" :type string
                           :description "The note's title: a topic, a person's name, a project's name")
                          (:name "body" :type string :optional t
                           :description "The note's text, in org markup"))
                  :function (lambda (kind title &optional body)
                              (funcall (my/gptel-tool-safely #'my/notes-create)
                                       kind title body)))))))
