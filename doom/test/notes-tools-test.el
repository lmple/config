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
(defvar doom-user-dir (expand-file-name "../" my/test-dir))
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
(load (expand-file-name "../lisp/notes-search.el" my/test-dir) nil t)
(load (expand-file-name "../lisp/notes-tools.el" my/test-dir) nil t)
(let ((build (car (file-expand-wildcards "~/.config/emacs/.local/straight/build-*/mcp-server-lib"))))
  (when build (add-to-list 'load-path build)))
(load (expand-file-name "../lisp/emacs-tools.el" my/test-dir) nil t)
(require 'gptel)
(require 'org-roam)
(require 'json)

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

;;; Search for MCP clients

(defmacro my/test-with-local-backend (&rest body)
  "Run BODY as if gptel's global backend were the local one, which is when
gptel's own tools would decrypt the secrets."
  `(cl-letf (((symbol-function 'my/gptel-local-p) (lambda () t)))
     ,@body))

(defun my/test-plant-in-secrets (name text)
  "Put a plain file NAME holding TEXT in the secrets directory, with cp:
Emacs itself refuses to write plain text there (lisp/secrets.el)."
  (let ((source (make-temp-file "notes-tools-plant" nil ".org" text)))
    (make-directory my/secrets-dir t)
    (call-process "cp" nil nil nil source (expand-file-name name my/secrets-dir))
    (delete-file source)))

(ert-deftest notes-tools-mcp-search-org-finds-notes-never-secrets ()
  (my/test-fresh-notes
   (my/test-with-local-backend
    (my/notes-create "note" "Rollout" "the needle is here")
    (my/test-plant-in-secrets "plan.org" "the needle is secret")
    (let ((out (my/notes-mcp-search-org "needle")))
      (should (string-match-p "the needle is here" out))
      (should-not (string-match-p "secret" out)))
    (should-error (my/notes-mcp-search-org "needle" "secrets"))
    (should-error (my/notes-mcp-search-org "needle" "secrets/plan.org"))
    (should-error (my/notes-mcp-search-org "needle" "../"))
    (should-error (my/notes-mcp-search-org "needle" "/etc")))))

(ert-deftest notes-tools-mcp-drop-hidden-keeps-other-lines ()
  (let ((out (my/notes--mcp-drop-hidden
              (concat (expand-file-name "roam/a.org" org-directory) ":3:fine\n"
                      (expand-file-name "plan.org" my/secrets-dir) ":1:hidden\n"
                      (expand-file-name "roam/b.org" org-roam-directory) ".age:2:hidden too\n"
                      "[cut off: showing the first 10 of 20 characters]"))))
    (should (string-match-p ":3:fine" out))
    (should-not (string-match-p "hidden" out))
    (should (string-match-p "cut off" out))))

(ert-deftest notes-tools-mcp-search-notes-waits-and-filters ()
  (my/test-with-local-backend
   (cl-letf (((symbol-function 'my/notes-search-async)
              (lambda (_query callback)
                (run-at-time 0.1 nil callback
                             (list (list 0.9 (expand-file-name "roam/a.org" org-directory) 1 "Rollout" "public text")
                                   (list 0.8 (expand-file-name "plan.org" my/secrets-dir) 1 "Plan" "secret text"))
                             nil))))
     (let ((out (my/notes-mcp-search-notes "rollout")))
       (should (string-match-p "public text" out))
       (should-not (string-match-p "secret text" out))))))

(ert-deftest notes-tools-mcp-search-notes-errors-and-times-out ()
  (cl-letf (((symbol-function 'my/notes-search-async)
             (lambda (_query callback) (funcall callback nil "no server"))))
    (should-error (my/notes-mcp-search-notes "x")))
  (cl-letf (((symbol-function 'my/notes-search-async) #'ignore))
    (let ((my/notes-mcp-timeout 0.3))
      (should-error (my/notes-mcp-search-notes "x")))))

(defun my/test-rpc (method &optional params)
  "Send METHOD with PARAMS to server \"emacs\"; return the parsed reply."
  (json-parse-string
   (mcp-server-lib-process-jsonrpc
    (json-encode `((jsonrpc . "2.0") (id . 1) (method . ,method)
                   ,@(when params `((params . ,params)))))
    "emacs")
   :object-type 'alist))

(defun my/test-mcp-tool-names ()
  (mapcar (lambda (tool) (alist-get 'name tool))
          (alist-get 'tools (alist-get 'result (my/test-rpc "tools/list")))))

(ert-deftest notes-tools-mcp-only-when-switched-on ()
  (skip-unless (locate-library "mcp-server-lib"))
  (let* ((dir (make-temp-file "emacs-mcp-" t))
         (my/emacs-mcp-script (expand-file-name "emacs-mcp-stdio.sh" dir)))
    (unwind-protect
        (progn
          (let ((my/notes-mcp-search nil))
            (my/emacs-mcp-setup)
            (should-not (member "search_notes" (my/test-mcp-tool-names)))
            (should-not (member "search_org" (my/test-mcp-tool-names)))
            (mcp-server-lib-stop))
          (let ((my/notes-mcp-search t))
            (my/emacs-mcp-setup)
            (should (member "search_notes" (my/test-mcp-tool-names)))
            (should (member "search_org" (my/test-mcp-tool-names)))
            ;; A path into the secrets is a tool error, even with the local
            ;; backend gptel would decrypt them for
            (my/test-with-local-backend
             (let ((result (alist-get 'result (my/test-rpc "tools/call"
                                                           '((name . "search_org")
                                                             (arguments . ((pattern . "needle")
                                                                           (path . "secrets"))))))))
               (should (eq (alist-get 'isError result) t))
               (should (string-match-p "off limits"
                                       (alist-get 'text (aref (alist-get 'content result) 0))))))))
      (ignore-errors (mcp-server-lib-stop))
      (delete-directory dir t))))

;;; notes-tools-test.el ends here
