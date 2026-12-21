;;; agent-review-test.el --- tests for doom/lisp/agent-review.el -*- lexical-binding: t; -*-

;; Run (no Doom, no daemon, no ghostel or agents):
;;   emacs -Q --batch -l doom/test/agent-review-test.el -f ert-run-tests-batch-and-exit
;; Real git and the magit Doom installed, on repositories made here; the
;; agents are stub rows, and pasting into them is stubbed.

(require 'ert)
(require 'cl-lib)

(defconst my/test-dir (file-name-directory (or load-file-name buffer-file-name)))
(dolist (dir (file-expand-wildcards
              (format "~/.config/emacs/.local/straight/build-%s/*" emacs-version)))
  (add-to-list 'load-path dir t))
(require 'magit)

(defmacro after! (feature &rest body) `(with-eval-after-load ',feature ,@body))
(defmacro map! (&rest _) nil)
(defvar doom-user-dir (expand-file-name "../" my/test-dir))
(defun my/terminal-role (buffer-name)
  (and (string-match ".* :: \\(.+\\)\\'" buffer-name)
       (match-string 1 buffer-name)))
(defvar my/agent-helpers-dir (make-temp-file "agent-helpers" t))

(load (expand-file-name "../lisp/agents.el" my/test-dir) nil t)
(load (expand-file-name "../lisp/agent-helpers.el" my/test-dir) nil t)
(load (expand-file-name "../lisp/agent-review.el" my/test-dir) nil t)

(defun my/test-git (&rest args)
  (unless (zerop (apply #'call-process "git" nil nil nil args))
    (error "git %S failed" args)))

(defmacro my/test-with-repo (&rest body)
  "Run BODY in a new repository, `root', whose a.txt has a commit,
then a change not staged: two → 2, four added."
  (declare (indent 0))
  `(let* ((root (file-name-as-directory (make-temp-file "agent-review" t)))
          (default-directory root)
          (my/agent-review--pending nil))
     (unwind-protect
         (progn
           (my/test-git "init" "--quiet" "--initial-branch=main")
           (my/test-git "config" "user.email" "test@example.com")
           (my/test-git "config" "user.name" "Test")
           (with-temp-file "a.txt" (insert "one\ntwo\nthree\n"))
           (my/test-git "add" "a.txt")
           (my/test-git "commit" "--quiet" "--message" "first")
           (with-temp-file "a.txt" (insert "one\n2\nthree\nfour\n"))
           ,@body)
       (dolist (buffer (buffer-list))
         (when (and (buffer-live-p buffer)
                    (with-current-buffer buffer (derived-mode-p 'magit-mode)))
           (kill-buffer buffer)))
       (delete-directory root t))))

(defun my/test-goto-line (text)
  "Go to the diff line that is TEXT, prefix included."
  (goto-char (point-min))
  (re-search-forward (concat "^" (regexp-quote text) "$"))
  (beginning-of-line))

(defun my/test-comments-shown ()
  "The comments this buffer shows, in order."
  (mapcar (lambda (overlay) (overlay-get overlay 'my/agent-review-comment))
          (sort (seq-filter (lambda (overlay) (overlay-get overlay 'my/agent-review))
                            (overlays-in (point-min) (point-max)))
                (lambda (a b) (< (overlay-start a) (overlay-start b))))))

(defmacro my/test-commenting (text &rest body)
  "Run BODY with every comment asked for answered TEXT."
  (declare (indent 1))
  `(cl-letf (((symbol-function 'read-string) (lambda (&rest _) ,text)))
     ,@body))

;;; Pure parts

(ert-deftest my/agent-review-line-kinds ()
  (should (equal (my/agent-review--line-kinds 10 20 '(?\s ?- ?+ ?+ ?\\ ?\s))
                 '(("context" "new" 20) ("removed" "old" 11) ("added" "new" 21)
                   ("added" "new" 22) nil ("context" "new" 23)))))

(ert-deftest my/agent-review-message ()
  (let ((comments
         (list (list :file "b.el" :kind "added" :side "new" :line 3
                     :text "(foo)" :comment "Why foo?")
               (list :file "a.el" :kind "removed" :side "old" :line 9
                     :text "(bar)" :comment "Keep bar.\nIt's used."
                     :commit "0123456789abcdef0123"))))
    (should (equal (my/agent-review-message "con\"fig" "Nice work." comments)
                   (concat "<review from=\"you\" project=\"con&quot;fig\" comments=\"2\">\n"
                           "Nice work.\n\n"
                           "a.el:9 (removed, in commit 0123456789ab)\n> (bar)\nKeep bar.\nIt's used.\n\n"
                           "b.el:3 (added)\n> (foo)\nWhy foo?\n"
                           "</review>")))
    ;; No note: straight to the comments
    (should (string-prefix-p "<review from=\"you\" project=\"p\" comments=\"2\">\na.el:9"
                             (my/agent-review-message "p" "" comments)))))

;;; Where the comments are kept

(ert-deftest my/agent-review-store ()
  (my/test-with-repo
    (should-not (my/agent-review-comments root))
    (let ((comment (list :file "a.txt" :kind "added" :side "new" :line 2
                         :text "2" :comment "Two, in words")))
      (my/agent-review--save root (list comment))
      (should (file-exists-p (expand-file-name ".git/agent-review.json" root)))
      (should (equal (my/agent-review-comments root) (list comment)))
      ;; Kept out of the repository's changes
      (should (equal (string-trim (shell-command-to-string "git status --porcelain"))
                     "M a.txt"))
      (my/agent-review--save root nil)
      (should-not (file-exists-p (expand-file-name ".git/agent-review.json" root))))))

;;; Commenting in magit

(ert-deftest my/agent-review-location-at-point ()
  (my/test-with-repo
    (with-current-buffer (magit-diff-unstaged)
      (my/test-goto-line "+2")
      (should (equal (my/agent-review--location-at-point)
                     '(:commit nil :file "a.txt" :kind "added" :side "new"
                       :line 2 :text "2")))
      (my/test-goto-line "-two")
      (should (equal (plist-get (my/agent-review--location-at-point) :line) 2))
      (should (equal (plist-get (my/agent-review--location-at-point) :side) "old"))
      (my/test-goto-line " three")
      (should (equal (plist-get (my/agent-review--location-at-point) :kind) "context"))
      (should (equal (plist-get (my/agent-review--location-at-point) :line) 3))
      (my/test-goto-line "+four")
      (should (equal (plist-get (my/agent-review--location-at-point) :line) 4))
      (goto-char (point-min))
      (should-error (my/agent-review--location-at-point) :type 'user-error))))

(defun my/test-should-name-the-key (err)
  "Check that ERR's message has its command's key, not \\\\=[command]."
  (should-not (string-search "\\[" (error-message-string err))))

(ert-deftest my/agent-review-comment-edit-delete ()
  (my/test-with-repo
    (with-current-buffer (magit-diff-unstaged)
      (my/test-goto-line "+2")
      (my/test-commenting "Two, in words"
        (my/agent-review-comment))
      (should (equal (mapcar (lambda (c) (plist-get c :comment))
                             (my/agent-review-comments root))
                     '("Two, in words")))
      (should (equal (my/test-comments-shown) '("Two, in words")))
      ;; Again on the same line edits it
      (my/test-goto-line "+2")
      (my/test-commenting "  Spell it out  "
        (my/agent-review-comment))
      (should (equal (mapcar (lambda (c) (plist-get c :comment))
                             (my/agent-review-comments root))
                     '("Spell it out")))
      (should (equal (my/test-comments-shown) '("Spell it out")))
      (my/test-goto-line "-two")
      (my/test-commenting "Why?"
        (my/agent-review-comment))
      (should (equal (my/test-comments-shown) '("Why?" "Spell it out")))
      (my/test-goto-line "+2")
      (my/agent-review-delete)
      (should (equal (my/test-comments-shown) '("Why?")))
      (should-error (my/agent-review-delete) :type 'user-error)
      (my/test-commenting "   "
        (my/test-should-name-the-key
         (should-error (my/agent-review-comment) :type 'user-error))))))

(ert-deftest my/agent-review-comments-follow-their-diff ()
  "A comment shows in the diffs of the same lines, a commit's only in that
commit's, and not once its line has changed."
  (my/test-with-repo
    (with-current-buffer (magit-diff-unstaged)
      (my/test-goto-line "+2")
      (my/test-commenting "In the worktree"
        (my/agent-review-comment)))
    (my/test-git "commit" "--quiet" "--all" "--message" "second")
    (with-current-buffer (magit-revision-setup-buffer "HEAD" nil nil)
      (should-not (my/test-comments-shown))
      (my/test-goto-line "+four")
      (my/test-commenting "In the commit"
        (my/agent-review-comment))
      (should (equal (my/test-comments-shown) '("In the commit")))
      (should (equal (plist-get (car (last (my/agent-review-comments root))) :commit)
                     (string-trim (shell-command-to-string "git rev-parse HEAD")))))
    ;; The worktree's line 2 is now another
    (with-temp-file "a.txt" (insert "one\nTWO\nthree\nfour\n"))
    (with-current-buffer (magit-diff-unstaged)
      (should-not (my/test-comments-shown)))))

;;; Sending

(defun my/test-agent (id state root &rest more)
  (append more (list :id id :state state :workspace "p" :agent (format "agent-%s" id)
                     :task "task" :dir root :since 100.0)))

(defmacro my/test-with-agents (rows &rest body)
  "Run BODY with the agents list's rows ROWS, `pasted' collecting what
is pasted as (TARGET . TEXT), and each target's state from `states', an
alist of target to state, `ready' when missing."
  (declare (indent 1))
  `(let ((my/agents-row-functions (list (lambda () ,rows)))
          (my/agents--since (make-hash-table :test #'equal))
          (pasted nil)
          (states nil))
     (cl-letf (((symbol-function 'my/agent-helpers-target-state)
                (lambda (target) (list (alist-get target states 'ready nil #'equal))))
               ((symbol-function 'my/agent-helpers-paste)
                (lambda (target _buffer text) (push (cons target text) pasted))))
       ,@body)))

(ert-deftest my/agent-review-targets ()
  (my/test-with-repo
    (let ((other (make-temp-file "elsewhere" t)))
      (my/test-with-agents
          (list (my/test-agent 'idle "idle" root :since 500.0)
                (my/test-agent 'old "done" root :since 100.0)
                (my/test-agent 'new "done" (expand-file-name "sub/" root) :since 300.0)
                (my/test-agent 'busy "working" root)
                (my/test-agent 'helper "done" root :helper t)
                (my/test-agent 'away "done" other))
        ;; Finished first, the latest first; then idle, then working
        (should (equal (mapcar (lambda (row) (plist-get row :id))
                               (my/agent-review--targets root))
                       '(new old idle busy))))
      (delete-directory other t))))

(ert-deftest my/agent-review-target-of-a-row ()
  (let ((buffer (get-buffer-create " agent")))
    (should (equal (my/agent-review--target (list :id buffer :buffer buffer))
                   (list :kind "buffer" :buffer buffer)))
    (kill-buffer buffer)))

(defun my/test-comment-two ()
  (with-current-buffer (magit-diff-unstaged)
    (my/test-goto-line "+2")
    (my/test-commenting "Two, in words"
      (my/agent-review-comment))))

(ert-deftest my/agent-review-send ()
  (my/test-with-repo
    (my/test-comment-two)
    (my/test-with-agents (list (my/test-agent 'a "done" root :buffer (get-buffer-create " agent")))
      (with-current-buffer (magit-diff-unstaged)
        (my/test-commenting "Almost there."
          (my/agent-review-send))
        (should (equal (length pasted) 1))
        (should (equal (car (car pasted)) (list :kind "buffer" :buffer (get-buffer " agent"))))
        (should (string-match-p "\\`<review from=\"you\" project=\"[^\"]+\" comments=\"1\">\nAlmost there\\.\n\na\\.txt:2 (added)\n> 2\nTwo, in words\n</review>\\'"
                                (cdr (car pasted))))
        ;; Sent: no longer pending, nor shown, but kept as the last review
        (should-not (my/agent-review-comments root))
        (should-not (my/test-comments-shown))
        (should (equal (plist-get (my/agent-review-last root) :message)
                       (cdr (car pasted))))
        (should-error (my/agent-review-send) :type 'user-error)))))

(ert-deftest my/agent-review-send-waits-for-a-busy-agent ()
  (my/test-with-repo
    (my/test-comment-two)
    (let* ((buffer (get-buffer-create " agent"))
           (target (list :kind "buffer" :buffer buffer)))
      (my/test-with-agents (list (my/test-agent 'a "done" root :buffer buffer))
        (push (cons target 'busy) states)
        (with-current-buffer (magit-diff-unstaged)
          (my/test-commenting ""
            (my/agent-review-send))
          (should-not pasted)
          (should (my/agent-review-comments root))
          ;; One review per repository at a time
          (my/test-commenting ""
            (should-error (my/agent-review-send) :type 'user-error))
          ;; A comment made meanwhile stays for the next review
          (my/test-goto-line "+four")
          (my/test-commenting "Four?"
            (my/agent-review-comment))
          (setf (alist-get target states nil nil #'equal) 'ready)
          (my/agent-review-deliver)
          (should (equal (length pasted) 1))
          (should-not my/agent-review--pending)
          (should (equal (mapcar (lambda (c) (plist-get c :comment))
                                 (my/agent-review-comments root))
                         '("Four?"))))))))

(ert-deftest my/agent-review-send-to-a-gone-agent-keeps-the-comments ()
  (my/test-with-repo
    (my/test-comment-two)
    (let* ((buffer (get-buffer-create " agent"))
           (target (list :kind "buffer" :buffer buffer)))
      (my/test-with-agents (list (my/test-agent 'a "done" root :buffer buffer))
        (push (cons target 'gone) states)
        (with-current-buffer (magit-diff-unstaged)
          (my/test-commenting ""
            (my/agent-review-send))
          (should-not pasted)
          (should-not my/agent-review--pending)
          (should (my/agent-review-comments root)))))))

(ert-deftest my/agent-review-send-without-agent-or-comments ()
  (my/test-with-repo
    (my/test-with-agents nil
      (with-current-buffer (magit-diff-unstaged)
        ;; Nothing to send
        (my/test-should-name-the-key
         (should-error (my/agent-review-send) :type 'user-error))
        (my/test-comment-two)
        ;; No agent in this repository: the comments stay
        (my/test-commenting ""
          (should-error (my/agent-review-send) :type 'user-error))
        (should (my/agent-review-comments root))))))

(ert-deftest my/agent-review-pick-among-several ()
  (my/test-with-repo
    (my/test-comment-two)
    (my/test-with-agents (list (my/test-agent 'a "done" root
                                              :buffer (get-buffer-create " agent 1"))
                               (my/test-agent 'b "idle" root
                                              :buffer (get-buffer-create " agent 2")))
      (cl-letf (((symbol-function 'completing-read)
                 (lambda (_prompt collection &rest _)
                   ;; The idle one, listed second
                   (cadr (all-completions "" collection)))))
        (with-current-buffer (magit-diff-unstaged)
          (my/test-commenting ""
            (my/agent-review-send))))
      (should (equal (car (car pasted))
                     (list :kind "buffer" :buffer (get-buffer " agent 2")))))))

;;; agent-review-test.el ends here
