;;; notes-search-test.el --- tests for doom/lisp/notes-search.el -*- lexical-binding: t; -*-

;; Run (no Doom, no daemon, no embedding server):
;;   emacs -Q --batch -l doom/test/notes-search-test.el -f ert-run-tests-batch-and-exit
;; The server is replaced by a bag-of-words stub, so the ranking is
;; deterministic; the real model is checked live (README).

(require 'ert)
(require 'cl-lib)

(defconst my/test-dir (file-name-directory (or load-file-name buffer-file-name)))
(dolist (dir (file-expand-wildcards (format "~/.config/emacs/.local/straight/build-%s/*" emacs-version)))
  (add-to-list 'load-path dir t))

;; Doom's macro, reduced to what these files use
(defmacro after! (feature &rest body) `(with-eval-after-load ',feature ,@body))
;; Before secrets.el, which computes the secrets directory from it
(defvar org-directory (file-name-as-directory (make-temp-file "notes-test-org" t)))
(defvar savehist-save-hook nil)
(load (expand-file-name "../lisp/secrets.el" my/test-dir) nil t)
(load (expand-file-name "../lisp/llm-tools.el" my/test-dir) nil t)
(load (expand-file-name "../lisp/notes-search.el" my/test-dir) nil t)
(require 'gptel)

(defconst my/test-enc (concat "." "gpg") "Spelled apart, as in agents/pi/test.")
(defconst my/test-notes-dir (file-name-as-directory (make-temp-file "notes-test-md" t)))

(defun my/test-write (file text)
  (make-directory (file-name-directory file) t)
  (with-temp-file file (insert text)))

(defun my/test-place (file text)
  "Put TEXT at FILE with another program, cp, not through Emacs.
secrets.el refuses to save or copy plain text into the secrets directory,
and an encrypted file's name would make Emacs encrypt it; the index must
skip such files all the same."
  (let ((source (make-temp-file "note")))
    (with-temp-file source (insert text))
    (make-directory (file-name-directory file) t)
    (unless (zerop (call-process "cp" nil nil nil source file))
      (error "cp failed for %s" file))
    (delete-file source)))

(defun my/test-make-notes ()
  "Fill the test org and Markdown directories afresh."
  (delete-directory org-directory t)
  (delete-directory my/test-notes-dir t)
  (my/test-write (concat org-directory "travel.org")
                 "#+title: Plans\n* Holidays\nTrip to Lisbon in May, flights booked.\n* Work\n** Lean\nProving the scheduler correct in Lean 4.\n")
  (my/test-write (concat org-directory "network.org")
                 "* Home network\nWireGuard tunnel to the NAS, VPN on the router.\n")
  ;; Never indexed: the secrets directory, encrypted files, hidden directories
  (my/test-place (concat org-directory "secrets/plan.org") "* Door code\n1234\n")
  (my/test-place (concat org-directory "diary.org" my/test-enc) "encrypted\n")
  (my/test-place (concat org-directory "old.org.age") "encrypted\n")
  (my/test-write (concat org-directory ".git/hidden.org") "* Hidden\n")
  (my/test-write (concat my/test-notes-dir "guide.md")
                 "# Setup\nInstall llama on the laptop.\n## GPU\nCUDA drivers for the graphics card.\n"))

(defun my/test-embed-one (text)
  "A stand-in embedding: words hashed into the vector, normalized."
  (let ((vector (make-vector my/notes-dimensions 0.0)))
    (dolist (word (split-string (downcase text) "[^[:alnum:]]+" t))
      (let ((i (mod (sxhash-equal word) my/notes-dimensions)))
        (aset vector i (1+ (aref vector i)))))
    (my/notes-normalize vector)))

(defvar my/test-embed-calls 0)

(defmacro my/test-with-index (&rest body)
  "Run BODY on fresh notes and a fresh index, with the stub server."
  `(let ((my/notes-index-file (make-temp-file "notes-index" nil ".sqlite"))
         (process-environment (cons (concat "MY_NOTES_DIR=" my/test-notes-dir)
                                    process-environment))
         (my/test-embed-calls 0))
     (my/notes-close)
     (my/test-make-notes)
     (unwind-protect
         (cl-letf (((symbol-function 'my/notes-embed)
                    (lambda (texts callback)
                      (cl-incf my/test-embed-calls)
                      (funcall callback (mapcar #'my/test-embed-one texts) nil))))
           ,@body)
       (my/notes-close)
       (delete-file my/notes-index-file))))

(defun my/test-update ()
  "Update the index; return the number of files embedded, or signal."
  (let (result)
    (my/notes-update (lambda (count error) (setq result (list count error))))
    (when (cadr result) (error "Update failed: %s" (cadr result)))
    (car result)))

(defun my/test-search (query)
  "Search for QUERY; return the files of the results, best first."
  (let (result)
    (my/notes-search-async query (lambda (results error) (setq result (list results error))))
    (when (cadr result) (error "Search failed: %s" (cadr result)))
    (mapcar (lambda (r) (file-name-nondirectory (nth 1 r))) (car result))))

;;; Cutting notes

(ert-deftest notes-chunks-org-headings ()
  (let ((chunks (my/notes-chunks "#+title: Plans\n* Holidays\nLisbon.\n* Work\n** Lean\nProofs.\n" nil)))
    (should (equal (mapcar (lambda (c) (plist-get c :heading)) chunks)
                   '(nil "Holidays" "Work" "Work / Lean")))
    (should (equal (mapcar (lambda (c) (plist-get c :line)) chunks) '(1 2 4 5)))
    (should (equal (plist-get (nth 3 chunks) :text) "** Lean\nProofs."))))

(ert-deftest notes-chunks-keep-the-heading-when-the-section-before-is-cut ()
  ;; Cutting the previous section runs regexps of its own; the heading's match
  ;; must be read before that. Forced here by a matching function in between.
  (cl-letf* ((split (symbol-function 'my/notes--split))
             ((symbol-function 'my/notes--split)
              (lambda (text line)
                (string-match "\\(x\\)" "x")
                (funcall split text line))))
    (should (equal (mapcar (lambda (c) (plist-get c :heading))
                           (my/notes-chunks "* A\nfirst\n* B\nsecond\n" nil))
                   '("A" "B")))))

(ert-deftest notes-chunks-markdown-headings ()
  (let ((chunks (my/notes-chunks "# Setup\nInstall.\n## GPU\nCUDA.\n# Usage\nRun it.\n" t)))
    (should (equal (mapcar (lambda (c) (plist-get c :heading)) chunks)
                   '("Setup" "Setup / GPU" "Usage")))))

(ert-deftest notes-chunks-long-sections-are-split ()
  (let* ((para (make-string 700 ?a))
         (text (concat "* Long\n" (string-join (make-list 5 para) "\n\n")))
         (chunks (my/notes-chunks text nil)))
    (should (> (length chunks) 1))
    (should (seq-every-p (lambda (c) (<= (length (plist-get c :text)) my/notes-chunk-max-chars))
                         chunks))
    (should (seq-every-p (lambda (c) (equal (plist-get c :heading) "Long")) chunks))
    ;; One paragraph longer than a piece is cut too
    (should (seq-every-p (lambda (c) (<= (length (plist-get c :text)) my/notes-chunk-max-chars))
                         (my/notes-chunks (concat "* Huge\n" (make-string 4000 ?b)) nil)))))

;;; What gets indexed

(ert-deftest notes-files-leave-out-secrets-encrypted-and-hidden ()
  (my/test-with-index
   (should (equal (sort (mapcar (lambda (f) (file-name-nondirectory (car f))) (my/notes-files))
                        #'string<)
                  '("guide.md" "network.org" "travel.org")))))

;;; Index and search

(ert-deftest notes-search-finds-by-topic ()
  (my/test-with-index
   (should (= (my/test-update) 3))
   (should (equal (car (my/test-search "WireGuard VPN tunnel")) "network.org"))
   (should (equal (car (my/test-search "CUDA drivers graphics")) "guide.md"))))

(ert-deftest notes-update-is-incremental ()
  (my/test-with-index
   (my/test-update)
   (setq my/test-embed-calls 0)
   ;; Nothing changed: nothing embedded
   (should (= (my/test-update) 0))
   (should (= my/test-embed-calls 0))
   ;; One file changed: only it is embedded again
   (my/test-write (concat org-directory "travel.org") "* Holidays\nTrip to Kyoto in autumn.\n")
   (set-file-times (concat org-directory "travel.org") (time-add nil 60))
   (should (= (my/test-update) 1))
   (should (equal (car (my/test-search "Kyoto autumn trip")) "travel.org"))
   ;; A deleted file leaves the index
   (delete-file (concat org-directory "network.org"))
   (my/test-update)
   (should-not (member "network.org" (my/test-search "WireGuard VPN tunnel")))))

(ert-deftest notes-update-errors-end-the-update ()
  (my/test-with-index
   ;; The server fails: the caller hears it, and the next update can run
   (cl-letf (((symbol-function 'my/notes-embed)
              (lambda (_texts callback) (funcall callback nil "server down"))))
     (let (result)
       (my/notes-update (lambda (count error) (setq result (list count error))))
       (should (equal result '(nil "server down")))))
   (should-not my/notes--waiting)
   ;; Storing fails, from inside the server's callback
   (cl-letf (((symbol-function 'my/notes--store) (lambda (&rest _) (error "disk full"))))
     (let (result)
       (my/notes-update (lambda (count error) (setq result (list count error))))
       (should (equal result '(nil "disk full")))))
   (should-not my/notes--waiting)
   ;; And it recovers
   (should (= (my/test-update) 3))))

(ert-deftest notes-embed-request-is-whole-before-url-loads ()
  "The first request is a POST with the key and the texts, url loaded or not."
  ;; In an Emacs of its own: in this one, gptel has loaded url
  (let ((form
         `(progn
            (defmacro after! (&rest _))
            (defvar org-directory ,org-directory)
            (load ,(expand-file-name "../lisp/notes-search.el" my/test-dir) nil t)
            (defalias 'my/gptel-llama-key (lambda () "KEY"))
            (when (featurep 'url-vars) (error "url is loaded: nothing tested"))
            (defalias 'url-retrieve
              (lambda (&rest _)
                (require 'url-vars)
                (princ (format "%s|%s|%s" url-request-method
                               (alist-get "Authorization" url-request-extra-headers
                                          nil nil #'equal)
                               url-request-data))))
            (my/notes--embed-request '("hello") #'ignore))))
    (with-temp-buffer
      (call-process (expand-file-name invocation-name invocation-directory)
                    nil t nil "-Q" "--batch" "--eval" (prin1-to-string form))
      (should (equal (buffer-string)
                     "POST|Bearer KEY|{\"input\":[\"hello\"]}")))))

(ert-deftest notes-format-for-the-model ()
  (let ((text (my/notes-format '((0.8 "/n/a.org" 3 "Work / Lean" "Proving\nthings")))))
    (should (equal text "/n/a.org:3: Work / Lean — Proving things (score 0.80)")))
  (should (string-match-p "my/notes-index" (my/notes-format nil))))

(ert-deftest notes-the-tool-is-registered-and-async ()
  (let ((tool (seq-find (lambda (tool) (equal (gptel-tool-name tool) "search_notes"))
                        gptel-tools)))
    (should tool)
    (should (gptel-tool-async tool))
    (should-not (gptel-tool-confirm tool))))
