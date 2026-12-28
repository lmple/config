;;; lisp/notes-tools.el -*- lexical-binding: t; -*-

;; gptel writes to the second brain (lisp/notes.el; README, "Second brain")
;; when asked: an entry in today's note, or a new note. Like write_file, each
;; call asks first (gptel's `:confirm'). The notes are plain text, backed up,
;; and at work searched by cloud agents, so both tools refuse in a chat that
;; holds secret text, as `remember' does (lisp/llm-memory.el). Loaded after
;; lisp/llm-tools.el, whose `after! gptel' sets the tool list this extends
;; and whose secrets checks it uses.
;;
;; It also offers the notes' search to MCP clients (pi, Claude Code), read
;; only and only where `my/notes-mcp-search' is on: at work, not at home.

;; Org and org-roam load later
(defvar org-directory)
(defvar org-roam-directory)
(defvar org-roam-dailies-directory)
(declare-function org-id-new "org-id")
(declare-function org-roam-db-update-file "org-roam-db")
(declare-function org-roam-node-create "org-roam-node")
(declare-function org-roam-node-slug "org-roam-node")
;; lisp/secrets.el, lisp/llm-tools.el, lisp/notes.el and lisp/notes-search.el,
;; loaded first
(defvar my/secrets-dir)
(declare-function my/gptel-chat-secret-p "llm-tools")
(declare-function my/gptel-tool-safely "llm-tools")
(declare-function my/gptel-tool-denied-p "llm-tools")
(declare-function my/gptel-rg "llm-tools")
(declare-function my/notes-secret-p "notes")
(declare-function my/notes-search-async "notes-search")
(declare-function my/notes-format "notes-search")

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

;;; Search for MCP clients, on the machines that allow it

(defvar my/notes-mcp-search nil
  "Non-nil to offer search_notes and search_org to MCP clients (pi, Claude Code).
Off by default, so cloud agents don't read the notes; set it in
extra_config.el on the machine where they may (README, \"Second brain\").
Read when the MCP server starts (`my/emacs-mcp-setup').")

(defconst my/notes-mcp-timeout 60
  "Seconds search_notes waits for an answer before giving up.
A search first embeds the notes changed since the last one.")

(defun my/notes--mcp-allowed-p (file)
  "Non-nil if an MCP client may see FILE.
Never a secret or encrypted file, nor a credential path.  Unlike gptel's
tools, whatever gptel's backend is: an MCP call has no chat, so
`my/gptel-local-p' would read Emacs's global backend, the local one."
  (not (or (my/notes-secret-p file) (my/gptel-tool-denied-p file))))

(defun my/notes--mcp-drop-hidden (output)
  "OUTPUT of `my/gptel-rg' without the lines of files MCP clients may not see."
  (mapconcat #'identity
             (seq-remove (lambda (line)
                           (and (string-match "\\`\\(.+?\\):[0-9]+:" line)
                                (not (my/notes--mcp-allowed-p (match-string 1 line)))))
                         (split-string output "\n"))
             "\n"))

(defun my/notes-mcp-search-org (pattern &optional path)
  "Search the user's org notes for PATTERN, a regular expression, with ripgrep.
Only .org files; case is ignored unless PATTERN has a capital letter.
Returns matching lines as path:line:text, with absolute paths.

MCP Parameters:
  pattern - Regular expression (ripgrep syntax)
  path - Subdirectory or file of the notes to search instead of all of
      them, relative to the notes directory"
  (let ((root (file-name-as-directory (expand-file-name org-directory))))
    ;; Before expanding: TRAMP connects to expand a remote path
    (when (and path (file-remote-p path))
      (error "Remote paths are off limits: %s" path))
    (let ((target (expand-file-name (if (or (null path) (string-empty-p path)) "." path) root)))
      (unless (file-in-directory-p target root)
        (error "%s is outside the notes (%s)" path (abbreviate-file-name root)))
      (unless (my/notes--mcp-allowed-p target)
        (error "%s is off limits" path))
      ;; --type=org leaves encrypted files out; the filter is for anything
      ;; else under a refused directory
      (my/notes--mcp-drop-hidden
       (my/gptel-rg pattern target "--smart-case" "--type=org")))))

(defun my/notes-mcp-search-notes (query)
  "Search the user's notes by meaning for QUERY: the passages about a topic,
even in other words.  Use search_org for an exact word or name.  Returns the
best passages as path:line: heading — excerpt, with absolute paths.

MCP Parameters:
  query - What to look for, in a few words or a question"
  (let (done found failure)
    (my/notes-search-async query (lambda (results error)
                                   (setq found results failure error done t)))
    (with-timeout (my/notes-mcp-timeout
                   (error "The notes search took over %d seconds (the index may be updating): try again shortly"
                          my/notes-mcp-timeout))
      (while (not done)
        (accept-process-output nil 0.1)))
    (when failure
      (error "Notes search failed: %s" failure))
    (my/notes-format (seq-filter (lambda (result) (my/notes--mcp-allowed-p (nth 1 result)))
                                 found))))

(defconst my/notes-mcp-tools
  '(("search_notes" my/notes-mcp-search-notes
     "Search the user's notes by meaning: finds the passages about a topic even when they use other words. Use search_org for an exact word or name. Returns the best passages as path:line: heading — excerpt.")
    ("search_org" my/notes-mcp-search-org
     "Search the user's org notes for a regular expression with ripgrep. Only .org files; case is ignored unless the pattern has a capital letter. Returns matching lines as path:line:text."))
  "The tools `my/emacs-mcp-setup' adds when `my/notes-mcp-search' is on:
name, function, description.")
