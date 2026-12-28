;;; lisp/notes-search.el -*- lexical-binding: t; -*-

;; Search the notes by meaning, not just by regex as search_org does (README,
;; "Memory and search by meaning"). Each note is cut at its headings, each
;; piece is turned into a vector by an embedding model on the local
;; llama-embed service (llama/llama-embed.service), and a query matches
;; the pieces whose vectors point the same way. The index lives in Emacs's
;; own SQLite and is brought up to date before each search, re-embedding only
;; the files that changed.
;;
;; Never indexed: `my/secrets-dir', encrypted files, and the credential paths
;; the gptel tools refuse (lisp/llm-tools.el). Files are read with no file
;; handlers, so nothing is decrypted, and nothing leaves the machine.

(require 'sqlite)                       ; with-sqlite-transaction
(declare-function org-fold-show-context "org-fold")
(defvar org-directory)
;; Declared special so the `let' in `my/notes--embed-request' binds them for
;; url.el, even when url-vars isn't loaded yet
(defvar url-request-method)
(defvar url-request-extra-headers)
(defvar url-request-data)
;; lisp/secrets.el, lisp/llm.el and lisp/llm-tools.el, loaded first
(defvar my/secrets-dir)
(defvar my/gptel-llama-key-file)
(defvar my/gptel-tool-denied-regexp)
(declare-function my/secrets-file-p "secrets")
(declare-function my/gptel-llama-key "llm")
(declare-function my/gptel-tool-denied-p "llm-tools")

(defconst my/notes-embed-host "127.0.0.1:9092"
  "Where the llama-embed service listens, as in llama/llama-embed.service.")

(defconst my/notes-dimensions 256
  "How much of each 768-dimension embedding to keep.
embeddinggemma is trained so its first 256 dimensions work on their own
(Matryoshka); a third of the vector makes the index and each search a third
the size, for little loss.")

(defconst my/notes-chunk-max-chars 1500
  "A heading's section longer than this is split at blank lines.
~400 tokens, under the model's 2048 per input.")

(defconst my/notes-batch-size 32
  "How many pieces go to the embedding server per request.")

(defconst my/notes-results 8
  "How many pieces a search returns.")

(defvar my/notes-index-file
  (expand-file-name "notes-index.sqlite"
                    (or (bound-and-true-p doom-cache-dir) user-emacs-directory))
  "The index: Emacs's SQLite, rebuilt from the notes whenever it's deleted.")

(defun my/notes-dirs ()
  "Return the note directories that exist, as (DIRECTORY . FILE-REGEXP).
`org-directory' for org notes, and MY_NOTES_DIR (or ~/notes) for Markdown:
the folder pi's local model answers from (agents/pi/extensions/local-model.ts)."
  (seq-filter
   (lambda (entry) (file-directory-p (car entry)))
   (list (cons (file-name-as-directory (expand-file-name org-directory)) "\\.org\\'")
         (cons (file-name-as-directory
                (expand-file-name (or (getenv "MY_NOTES_DIR") "~/notes")))
               "\\.md\\'"))))

(defun my/notes-indexable-p (file)
  "Non-nil if FILE may go in the index: not secret, encrypted or a credential."
  (not (or (my/secrets-file-p file)
           (string-match-p my/gptel-tool-denied-regexp file)
           (my/gptel-tool-denied-p file))))

(defun my/notes-files ()
  "Return the note files to index, as an alist of (FILE . MTIME).
Hidden directories (.git, .attach) and `my/secrets-dir' aren't even entered."
  (let ((secrets (directory-file-name (file-truename my/secrets-dir))))
    (seq-keep
     (lambda (file)
       (when (my/notes-indexable-p file)
         (cons file (float-time (file-attribute-modification-time
                                 (file-attributes file))))))
     (mapcan (pcase-lambda (`(,dir . ,regexp))
               (directory-files-recursively
                dir regexp nil
                (lambda (sub)
                  (not (or (string-prefix-p "." (file-name-nondirectory sub))
                           (equal (file-truename sub) secrets))))))
             (my/notes-dirs)))))

;;; Cutting a note into pieces

(defun my/notes--split (text line)
  "Split TEXT, starting at LINE, into pieces of at most the chunk size.
Cut at blank lines, or anywhere when one paragraph alone is too long.
Return a list of (LINE . TEXT)."
  (let ((pieces nil) (current "") (current-line line) (next-line line))
    (dolist (para (split-string text "\n\n"))
      (let ((para-lines (1+ (cl-count ?\n para))))
        (when (and (not (string-empty-p current))
                   (> (+ (length current) 2 (length para)) my/notes-chunk-max-chars))
          (push (cons current-line current) pieces)
          (setq current "" current-line next-line))
        (setq current (if (string-empty-p current) para (concat current "\n\n" para)))
        ;; One paragraph longer than a piece: cut it as it is
        (while (> (length current) my/notes-chunk-max-chars)
          (push (cons current-line (substring current 0 my/notes-chunk-max-chars)) pieces)
          (setq current (substring current my/notes-chunk-max-chars)))
        (setq next-line (+ next-line para-lines 1))))
    (unless (string-blank-p current)
      (push (cons current-line current) pieces))
    (nreverse pieces)))

(defun my/notes-chunks (text markdown)
  "Cut TEXT, a note, into one piece per heading's section.
MARKDOWN non-nil means # headings, else org's *.  Return a list of plists
(:line LINE :heading PATH :text TEXT), PATH being the headings above the
piece joined by \" / \", or nil before the first heading."
  (let ((heading-re (if markdown "^\\(#+\\)[ \t]+\\(.*\\)$" "^\\(\\*+\\)[ \t]+\\(.*\\)$"))
        (stack nil)                     ; ((LEVEL . TITLE) ...), deepest first
        (section nil) (section-line 1) (section-heading nil)
        (chunks nil) (line 0))
    (cl-flet ((flush ()
                (let ((body (string-trim (string-join (nreverse section) "\n"))))
                  (unless (string-empty-p body)
                    (dolist (piece (my/notes--split body section-line))
                      (push (list :line (car piece) :heading section-heading
                                  :text (cdr piece))
                            chunks))))
                (setq section nil)))
      (dolist (text-line (split-string text "\n"))
        (cl-incf line)
        (when (string-match heading-re text-line)
          ;; Read the match before `flush', whose own matching replaces it
          (let ((level (length (match-string 1 text-line)))
                (title (string-trim (match-string 2 text-line))))
            (flush)
            (setq stack (cons (cons level title)
                              (seq-drop-while (lambda (h) (>= (car h) level)) stack))
                  section-line line
                  section-heading (mapconcat #'cdr (reverse stack) " / "))))
        (push text-line section))
      (flush))
    (nreverse chunks)))

;;; Vectors

(defun my/notes-normalize (vector)
  "Return VECTOR cut to `my/notes-dimensions', scaled to length 1.
Then a dot product of two vectors is their cosine similarity."
  (let* ((cut (seq-take vector my/notes-dimensions))
         (norm (sqrt (seq-reduce (lambda (sum x) (+ sum (* x x))) cut 0.0))))
    (when (zerop norm)
      (error "The embedding server returned a zero vector"))
    (vconcat (seq-map (lambda (x) (/ x norm)) cut))))

(defun my/notes-dot (a b)
  "Dot product of the vectors A and B, of the same length."
  (let ((sum 0.0))
    (dotimes (i (length a))
      (setq sum (+ sum (* (aref a i) (aref b i)))))
    sum))

(defun my/notes--vector-to-string (vector)
  (mapconcat (lambda (x) (format "%.5f" x)) vector " "))

(defun my/notes--string-to-vector (string)
  (vconcat (mapcar #'string-to-number (split-string string))))

;;; The embedding server

(defun my/notes-embed (texts callback)
  "Embed TEXTS, a list of strings, on the llama-embed service.
Call CALLBACK with the list of normalized vectors and nil, or with nil and
an error message.  Asynchronous: Emacs keeps going while the server works.
It never signals: a failure goes to CALLBACK too, so a caller waiting on it
always hears back."
  (condition-case err
      (my/notes--embed-request texts callback)
    (error (funcall callback nil (error-message-string err)))))

(defun my/notes--embed-request (texts callback)
  "Send TEXTS to the embedding server, for `my/notes-embed'."
  (let ((url-request-method "POST")
        (url-request-extra-headers
         `(("Content-Type" . "application/json")
           ("Authorization" . ,(concat "Bearer "
                                       (or (my/gptel-llama-key)
                                           (error "No llama-server API key in %s (see README)"
                                                  my/gptel-llama-key-file))))))
        (url-request-data
         (encode-coding-string (json-serialize `(:input ,(vconcat texts))) 'utf-8)))
    (url-retrieve
     (format "http://%s/v1/embeddings" my/notes-embed-host)
     (lambda (status)
       (let ((result
              (condition-case err
                  (progn
                    (when-let* ((failure (plist-get status :error)))
                      (error "llama-embed at %s: %s (systemctl --user status llama-embed)"
                             my/notes-embed-host (cdr failure)))
                    (goto-char (point-min))
                    (re-search-forward "\r?\n\r?\n")
                    (let ((data (gethash "data" (json-parse-buffer))))
                      (list (mapcar (lambda (item) (my/notes-normalize (gethash "embedding" item)))
                                    (sort (append data nil)
                                          (lambda (a b) (< (gethash "index" a)
                                                           (gethash "index" b)))))
                            nil)))
                (error (list nil (error-message-string err))))))
         (kill-buffer (current-buffer))
         (apply callback result)))
     nil t t)))

(defun my/notes-document (chunk)
  "The text embedded for CHUNK, in embeddinggemma's form for documents."
  (format "title: %s | text: %s" (or (plist-get chunk :heading) "none")
          (plist-get chunk :text)))

(defun my/notes-query (query)
  "The text embedded for QUERY, in embeddinggemma's form for searches."
  (concat "task: search result | query: " query))

;;; The index

(defvar my/notes--db nil "The open index, or nil.")
(defvar my/notes--cache nil
  "The index's pieces in memory, (FILE LINE HEADING TEXT VECTOR) each.
Nil until the first search after an update.")

(defun my/notes--db ()
  "Return the open index, opening and creating it the first time."
  (or my/notes--db
      (let ((db (sqlite-open my/notes-index-file)))
        (sqlite-execute db "CREATE TABLE IF NOT EXISTS files (file TEXT PRIMARY KEY, mtime REAL)")
        (sqlite-execute db "CREATE TABLE IF NOT EXISTS chunks
 (file TEXT, line INTEGER, heading TEXT, text TEXT, vector TEXT)")
        (sqlite-execute db "CREATE INDEX IF NOT EXISTS chunks_file ON chunks (file)")
        (setq my/notes--db db))))

(defun my/notes-close ()
  "Close the index, so the next use reopens `my/notes-index-file'."
  (when my/notes--db
    (sqlite-close my/notes--db))
  (setq my/notes--db nil my/notes--cache nil))

(defun my/notes--store (file mtime chunks vectors)
  "Replace FILE's pieces in the index with CHUNKS and their VECTORS."
  (let ((db (my/notes--db)))
    (with-sqlite-transaction db
      (sqlite-execute db "DELETE FROM chunks WHERE file = ?" (list file))
      (cl-mapc (lambda (chunk vector)
                 (sqlite-execute db "INSERT INTO chunks VALUES (?, ?, ?, ?, ?)"
                                 (list file (plist-get chunk :line)
                                       (or (plist-get chunk :heading) "")
                                       (plist-get chunk :text)
                                       (my/notes--vector-to-string vector))))
               chunks vectors)
      (sqlite-execute db "INSERT OR REPLACE INTO files VALUES (?, ?)" (list file mtime)))))

(defun my/notes--forget (file)
  "Remove FILE from the index."
  (let ((db (my/notes--db)))
    (with-sqlite-transaction db
      (sqlite-execute db "DELETE FROM chunks WHERE file = ?" (list file))
      (sqlite-execute db "DELETE FROM files WHERE file = ?" (list file)))))

(defun my/notes--embed-chunks (chunks callback)
  "Embed CHUNKS in batches; call CALLBACK with their vectors and nil, or nil
and an error message."
  (let ((batches (seq-split (mapcar #'my/notes-document chunks) my/notes-batch-size))
        (vectors nil))
    (cl-labels ((next ()
                  (if (null batches)
                      (funcall callback (apply #'append (nreverse vectors)) nil)
                    (my/notes-embed (pop batches)
                                    (lambda (batch error)
                                      (if error
                                          (funcall callback nil error)
                                        (push batch vectors)
                                        (next)))))))
      (next))))

(defvar my/notes--waiting nil
  "Callbacks of the update running now, or nil when none runs.
A search during an update waits for it rather than starting another.")

(defun my/notes--finish (count error)
  "End the update: call every waiting callback with COUNT and ERROR."
  (let ((callbacks my/notes--waiting))
    (setq my/notes--waiting nil)
    (dolist (callback (reverse callbacks))
      (funcall callback count error))))

(defun my/notes-update (callback)
  "Bring the index up to date with the notes, then call CALLBACK.
Files that changed since they were indexed are cut and embedded again,
deleted ones are dropped.  CALLBACK gets the number of files embedded and
nil, or nil and an error message: the update stops at the first error.
Every path ends in `my/notes--finish', errors included, so no caller waits
forever."
  (if my/notes--waiting
      (push callback my/notes--waiting)
    (setq my/notes--waiting (list callback))
    (condition-case err
        (my/notes--update-files)
      (error (my/notes--finish nil (error-message-string err))))))

(defun my/notes--update-files ()
  "Drop the deleted notes from the index, then embed the changed ones."
  (let* ((on-disk (my/notes-files))
         (indexed (mapcar (pcase-lambda (`(,file ,mtime)) (cons file mtime))
                          (sqlite-select (my/notes--db) "SELECT file, mtime FROM files")))
         (changed (seq-remove (pcase-lambda (`(,file . ,mtime))
                                (equal (cdr (assoc file indexed)) mtime))
                              on-disk))
         (total (length changed))
         (done 0))
    (dolist (entry indexed)
      (unless (assoc (car entry) on-disk)
        (my/notes--forget (car entry))
        (setq my/notes--cache nil)))
    (cl-labels ((next ()
                  ;; Runs from the embedding server's callbacks too, where an
                  ;; error would otherwise go nowhere
                  (condition-case err
                      (step)
                    (error (my/notes--finish nil (error-message-string err)))))
                (step ()
                  (if (null changed)
                      (my/notes--finish total nil)
                    (pcase-let* ((`(,file . ,mtime) (pop changed))
                                 (chunks (my/notes-chunks
                                          (with-temp-buffer
                                            (let ((file-name-handler-alist nil))
                                              (insert-file-contents file))
                                            (buffer-string))
                                          (string-suffix-p ".md" file))))
                      (when (> total 1)
                        (message "Notes index: %d/%d files" (cl-incf done) total))
                      (my/notes--embed-chunks
                       chunks
                       (lambda (vectors error)
                         (if error
                             (my/notes--finish nil error)
                           (my/notes--store file mtime chunks vectors)
                           (setq my/notes--cache nil)
                           (next))))))))
      (next))))

(defun my/notes--load-cache ()
  "Return the index's pieces, loading them from SQLite the first time."
  (or my/notes--cache
      (setq my/notes--cache
            (mapcar (pcase-lambda (`(,file ,line ,heading ,text ,vector))
                      (list file line heading text (my/notes--string-to-vector vector)))
                    (sqlite-select (my/notes--db)
                                   "SELECT file, line, heading, text, vector FROM chunks")))))

(defun my/notes-rank (vector count)
  "Return the COUNT pieces closest to VECTOR, best first, score consed in front."
  (seq-take (sort (mapcar (lambda (piece) (cons (my/notes-dot vector (nth 4 piece)) piece))
                          (my/notes--load-cache))
                  (lambda (a b) (> (car a) (car b))))
            count))

(defun my/notes-search-async (query callback)
  "Search the notes for QUERY by meaning, after updating the index.
Call CALLBACK with the best pieces (see `my/notes-rank') and nil, or nil and
an error message."
  (my/notes-update
   (lambda (_count error)
     (if error
         (funcall callback nil error)
       (my/notes-embed (list (my/notes-query query))
                       (lambda (vectors error)
                         (if error
                             (funcall callback nil error)
                           (pcase (condition-case err
                                      (list (my/notes-rank (car vectors) my/notes-results) nil)
                                    (error (list nil (error-message-string err))))
                             (`(,results ,error) (funcall callback results error))))))))))

(defun my/notes-format (results)
  "RESULTS as lines of path:line: heading - excerpt, for the model."
  (if (null results)
      "No notes indexed. The user can run M-x my/notes-index (see README)."
    (mapconcat
     (pcase-lambda (`(,score ,file ,line ,heading ,text))
       (let ((excerpt (string-trim (replace-regexp-in-string "[ \t\n]+" " " text))))
         (format "%s:%d: %s%s (score %.2f)"
                 file line
                 (if (string-empty-p heading) "" (concat heading " — "))
                 (truncate-string-to-width excerpt 240 nil nil "…")
                 score)))
     results "\n")))

;;; For you, and for gptel

(defun my/notes-index ()
  "Build or update the notes index in the background.
The first run embeds every note, which takes a few minutes; later ones
only what changed."
  (interactive)
  (message "Notes index: updating...")
  (my/notes-update
   (lambda (count error)
     (if error
         (message "Notes index failed: %s" error)
       (message "Notes index: up to date, %d file%s embedded"
                count (if (= count 1) "" "s"))))))

(defun my/notes-search (query)
  "Search the notes for QUERY by meaning, and go to the piece picked."
  (interactive "sSearch notes for: ")
  (message "Searching notes...")
  (my/notes-search-async
   query
   (lambda (results error)
     (cond
      (error (message "Notes search failed: %s" error))
      ((null results) (message "No notes indexed yet: M-x my/notes-index"))
      (t
       (let* ((candidates
               (mapcar (pcase-lambda (`(,_score ,file ,line ,heading ,text))
                         (cons (format "%s  %s:%d"
                                       (if (string-empty-p heading)
                                           (truncate-string-to-width
                                            (replace-regexp-in-string "\n" " " text) 60)
                                         heading)
                                       (abbreviate-file-name file) line)
                               (cons file line)))
                       results))
              (choice (cdr (assoc (completing-read "Note: " candidates nil t)
                                  candidates))))
         (find-file (car choice))
         (goto-char (point-min))
         (forward-line (1- (cdr choice)))
         (when (derived-mode-p 'org-mode)
           (org-fold-show-context))))))))

;; After lisp/llm-tools.el's own `after! gptel', which sets the list
(after! gptel
  (setq gptel-tools
        (append gptel-tools
                (list
                 (gptel-make-tool
                  :name "search_notes"
                  :category "local"
                  :async t
                  :description "Search the user's notes by meaning: finds the
passages about a topic even when they use other words. Use it for questions
about a subject; use search_org for an exact word or name. Returns the best
passages as path:line: heading — excerpt, with absolute paths that read_file
accepts. The private notes aren't searched; search_secrets covers them."
                  :args '((:name "query" :type string
                           :description "What to look for, in a few words or a question"))
                  :function
                  (lambda (callback query)
                    (condition-case err
                        (my/notes-search-async
                         query
                         (lambda (results error)
                           (funcall callback (if error
                                                 (format "Error: %s" error)
                                               (my/notes-format results)))))
                      (error (funcall callback
                                      (format "Error: %s" (error-message-string err)))))))))))
