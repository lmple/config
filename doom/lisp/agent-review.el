;;; lisp/agent-review.el -*- lexical-binding: t; -*-

;; Review an agent's work as a pull request is reviewed: comment on lines of
;; any magit diff, then send all the comments to the project's agent in one
;; message.  In a magit buffer:
;;   C-c l c  comment on the line at point, or edit its comment
;;   C-c l k  delete the comment at point
;;   C-c l l  list the pending comments and jump to one; with C-u, the last
;;            review sent
;;   C-c l s  send the review
;; The pending comments live in agent-review.json in the repository's git
;; directory (a worktree's own), out of its changes, so a crash doesn't lose
;; half a review; they show under their lines in every magit diff of the
;; same lines, a commit's only in that commit's diff.  The review goes to an
;; agent from the agents list (lisp/agents.el) working in the repository,
;; as a <review> message, which agents/AGENTS.md says is yours to act on.
;; It reaches the agent as a helper's report does (lisp/agent-helpers.el):
;; pasted once the agent is free and you aren't typing to it.

(require 'eieio)
(require 'json)
(require 'seq)
(require 'subr-x)

;; magit loads later
(declare-function magit-current-section "magit-section")
(declare-function magit-section-match "magit-section")
(declare-function magit-map-sections "magit-section")
(declare-function magit-toplevel "magit-git")
(defvar magit-buffer-revision-oid)
;; The slots of magit's sections that `oref' reads
(eieio-declare-slots parent value content end from-range to-range combined)
;; lisp/agents.el and lisp/agent-helpers.el, loaded first
(declare-function my/agents--rows "agents")
(declare-function my/agents--root "agents")
(declare-function my/agents--tag "agents")
(declare-function my/agent-helpers-target-state "agent-helpers")
(declare-function my/agent-helpers-paste "agent-helpers")
(declare-function my/agent-helpers-tell-draft "agent-helpers")
(declare-function my/agent-helpers--attribute "agent-helpers")
(defvar my/agent-helpers-retry-seconds)

(defface my/agent-review-comment
  '((t :inherit font-lock-comment-face :slant italic))
  "A pending review comment, under its line in a magit diff."
  :group 'magit-faces)

(defvar my/agent-review--pending nil
  "Reviews sent and waiting for their agent to be free, as plists:
:root, :agent (its name), :target, :comments and :message.")

(defvar my/agent-review--timer nil
  "The timer of the next delivery attempt, or nil.")

;;; Where the comments are kept

(defun my/agent-review--store (root name)
  "Return the file NAME in the git directory of the repository at ROOT."
  (expand-file-name name (car (process-lines "git" "-C" root "rev-parse"
                                             "--absolute-git-dir"))))

(defun my/agent-review--read (file)
  "Return FILE's JSON, objects as plists and arrays as lists, nil if none."
  (when (file-exists-p file)
    (with-temp-buffer
      (insert-file-contents file)
      (json-parse-buffer :object-type 'plist :array-type 'list
                         :null-object nil :false-object nil))))

(defun my/agent-review--write (file value)
  "Write VALUE to FILE as JSON."
  (with-temp-file file
    (insert (json-serialize value))))

(defun my/agent-review--compact (plist)
  "Return PLIST without its keys whose value is nil, for JSON."
  (let (out)
    (while plist
      (when (cadr plist)
        (setq out (append out (list (car plist) (cadr plist)))))
      (setq plist (cddr plist)))
    out))

(defun my/agent-review-comments (root)
  "Return the pending comments of the repository at ROOT, as plists:
:file, :kind (added, removed or context), :side (new or old, the file
:line is a line of), :text (the line's), :comment, and :commit for a
comment in a commit's diff."
  (my/agent-review--read (my/agent-review--store root "agent-review.json")))

(defun my/agent-review--save (root comments)
  "Make COMMENTS the pending comments of the repository at ROOT."
  (let ((file (my/agent-review--store root "agent-review.json")))
    (if comments
        (my/agent-review--write file (vconcat (mapcar #'my/agent-review--compact
                                                      comments)))
      (when (file-exists-p file)
        (delete-file file)))))

(defun my/agent-review-last (root)
  "Return the last review sent from the repository at ROOT, a plist with
:agent, :sent (when) and :message, or nil."
  (my/agent-review--read (my/agent-review--store root "agent-review-sent.json")))

;;; The lines of a diff

(defun my/agent-review--line-kinds (from to prefixes)
  "Return what each line of a hunk is, from the first characters PREFIXES
of its lines and the hunk's first lines FROM in the old file and TO in
the new one: (KIND SIDE LINE) each, nil for a line that is no line of
either file (\"\\ No newline at end of file\")."
  (let ((old from) (new to) kinds)
    (dolist (prefix prefixes)
      (push (pcase prefix
              (?- (prog1 (list "removed" "old" old) (setq old (1+ old))))
              (?+ (prog1 (list "added" "new" new) (setq new (1+ new))))
              (?\\ nil)
              (_ (prog1 (list "context" "new" new)
                   (setq old (1+ old) new (1+ new)))))
            kinds))
    (nreverse kinds)))

(defun my/agent-review--hunk-locations (hunk)
  "Return ((POS . LOCATION) ...) for the lines of magit section HUNK.
POS is where the line starts; LOCATION a plist :file, :kind, :side, :line
and :text, the line without its prefix."
  (save-excursion
    (let ((file (oref (oref hunk parent) value))
          (end (oref hunk end))
          starts)
      (goto-char (oref hunk content))
      (while (< (point) end)
        (push (point) starts)
        (forward-line))
      (setq starts (nreverse starts))
      (delq nil
            (seq-mapn
             (lambda (start kind)
               (when kind
                 (pcase-let ((`(,kind ,side ,line) kind))
                   (cons start
                         (list :file file :kind kind :side side :line line
                               :text (buffer-substring-no-properties
                                      (1+ start)
                                      (save-excursion (goto-char start)
                                                      (pos-eol))))))))
             starts
             (my/agent-review--line-kinds
              (car (oref hunk from-range)) (car (oref hunk to-range))
              (mapcar #'char-after starts)))))))

(defun my/agent-review--buffer-commit ()
  "Return the commit this magit buffer shows the diff of, or nil."
  (and (derived-mode-p 'magit-revision-mode)
       (bound-and-true-p magit-buffer-revision-oid)))

(defun my/agent-review--location-at-point ()
  "Return the place of the diff line at point: its hunk line's LOCATION
\(`my/agent-review--hunk-locations') with :commit first."
  (let ((section (magit-current-section)))
    (unless (and section (magit-section-match 'hunk section))
      (user-error "Not on a line of a diff"))
    (when (oref section combined)
      (user-error "A merge's combined diff takes no comments"))
    (cons :commit
          (cons (my/agent-review--buffer-commit)
                (or (cdr (assq (pos-bol) (my/agent-review--hunk-locations section)))
                    (user-error "Not on a line of a diff"))))))

(defun my/agent-review--same-place-p (a b)
  "Non-nil if comments or locations A and B are on the same line: the same
file, side, line and commit, and the line still says the same."
  (seq-every-p (lambda (key) (equal (plist-get a key) (plist-get b key)))
               '(:file :side :line :commit :text)))

(defun my/agent-review--root ()
  "Return the root of this buffer's repository."
  (file-name-as-directory
   (expand-file-name (or (magit-toplevel)
                         (user-error "Not in a git repository")))))

;;; Showing them

(defun my/agent-review-show ()
  "Show the pending comments under their lines in this magit buffer."
  (remove-overlays (point-min) (point-max) 'my/agent-review t)
  (when-let* ((root (magit-toplevel))
              (comments (my/agent-review-comments
                         (file-name-as-directory (expand-file-name root)))))
    (let ((commit (my/agent-review--buffer-commit)))
      (magit-map-sections
       (lambda (section)
         (when (and (magit-section-match 'hunk section)
                    (not (oref section combined)))
           (pcase-dolist (`(,start . ,location)
                          (my/agent-review--hunk-locations section))
             (when-let* ((comment (seq-find
                                   (lambda (comment)
                                     (my/agent-review--same-place-p
                                      comment (append (list :commit commit)
                                                      location)))
                                   comments)))
               (let* ((eol (save-excursion (goto-char start) (pos-eol)))
                      (overlay (make-overlay eol eol nil t nil))
                      (text (plist-get comment :comment)))
                 (overlay-put overlay 'my/agent-review t)
                 (overlay-put overlay 'my/agent-review-comment text)
                 (overlay-put overlay 'after-string
                              (propertize
                               (concat "\n    ✎ "
                                       (string-replace "\n" "\n      " text))
                               'face 'my/agent-review-comment)))))))))))

(defun my/agent-review--refresh (root)
  "Show the pending comments anew in every magit buffer of ROOT."
  (dolist (buffer (buffer-list))
    (with-current-buffer buffer
      (when (and (derived-mode-p 'magit-mode)
                 (equal (file-name-as-directory (expand-file-name default-directory))
                        root))
        (my/agent-review-show)))))

(defvar-local my/agent-review--show-pending nil
  "Non-nil while this buffer has a showing of the comments scheduled.")

(defun my/agent-review--section-shown (&rest _)
  "Show the comments soon in this buffer, once: expanding a section can
insert its diff only then, without a refresh."
  (unless my/agent-review--show-pending
    (setq my/agent-review--show-pending t)
    (let ((buffer (current-buffer)))
      (run-at-time 0 nil (lambda ()
                           (when (buffer-live-p buffer)
                             (with-current-buffer buffer
                               (setq my/agent-review--show-pending nil)
                               (my/agent-review-show))))))))

;;; Commenting

(defun my/agent-review-comment ()
  "Comment on the diff line at point, or edit the comment it has.
The comment waits, with the others, for \\[my/agent-review-send]."
  (interactive)
  (let* ((root (my/agent-review--root))
         (here (my/agent-review--location-at-point))
         (comments (my/agent-review-comments root))
         (old (seq-find (lambda (comment) (my/agent-review--same-place-p comment here))
                        comments))
         (text (string-trim
                (read-string (format "Comment on %s:%d: " (plist-get here :file)
                                     (plist-get here :line))
                             (plist-get old :comment)))))
    (when (string-empty-p text)
      (user-error "%s" (substitute-command-keys
                        "Empty comment: \\[my/agent-review-delete] deletes one")))
    (let ((new (append here (list :comment text))))
      (my/agent-review--save root (if old
                                      (mapcar (lambda (c) (if (eq c old) new c))
                                              comments)
                                    (append comments (list new)))))
    (my/agent-review--refresh root)))

(defun my/agent-review-delete ()
  "Delete the comment on the diff line at point."
  (interactive)
  (let* ((root (my/agent-review--root))
         (here (my/agent-review--location-at-point))
         (comments (my/agent-review-comments root))
         (old (or (seq-find (lambda (comment)
                              (my/agent-review--same-place-p comment here))
                            comments)
                  (user-error "No comment on this line"))))
    (my/agent-review--save root (remq old comments))
    (my/agent-review--refresh root)))

(defun my/agent-review--label (comment)
  "Return COMMENT as a line to pick from."
  (format "%s:%d (%s) %s" (plist-get comment :file) (plist-get comment :line)
          (plist-get comment :kind)
          (replace-regexp-in-string "\n" " " (plist-get comment :comment))))

(defun my/agent-review--ordered (labels)
  "Return a completion table of LABELS that keeps their order."
  (lambda (string pred action)
    (if (eq action 'metadata)
        '(metadata (display-sort-function . identity))
      (complete-with-action action labels string pred))))

(defun my/agent-review-list (&optional last)
  "Pick a pending comment and go to it.
Here when this buffer shows it, else in its file when it is on a line of
the worktree.  With prefix argument LAST, show the last review sent."
  (interactive "P")
  (let ((root (my/agent-review--root)))
    (if last
        (let ((review (or (my/agent-review-last root)
                          (user-error "No review sent from this repository"))))
          (with-current-buffer (get-buffer-create "*agent review sent*")
            (let ((inhibit-read-only t))
              (erase-buffer)
              (insert (format "To %s, %s\n\n" (plist-get review :agent)
                              (format-time-string "%F %R" (plist-get review :sent)))
                      (plist-get review :message) "\n"))
            (special-mode)
            (pop-to-buffer (current-buffer))))
      (let* ((comments (or (my/agent-review-comments root)
                           (user-error "No pending comments")))
             (labels (mapcar #'my/agent-review--label comments))
             (comment (nth (seq-position labels
                                         (completing-read
                                          "Comment: " (my/agent-review--ordered labels)
                                          nil t))
                           comments))
             (overlay (seq-find (lambda (overlay)
                                  (and (overlay-get overlay 'my/agent-review)
                                       (equal (overlay-get overlay 'my/agent-review-comment)
                                              (plist-get comment :comment))))
                                (overlays-in (point-min) (point-max)))))
        (cond (overlay (goto-char (overlay-start overlay))
                       (beginning-of-line))
              ((and (equal (plist-get comment :side) "new")
                    (not (plist-get comment :commit)))
               (find-file-other-window (expand-file-name (plist-get comment :file) root))
               (goto-char (point-min))
               (forward-line (1- (plist-get comment :line))))
              (t (message "Not in this buffer: %s" (my/agent-review--label comment))))))))

;;; Sending

(defun my/agent-review-message (project note comments)
  "Return the message sending COMMENTS on PROJECT, after NOTE if any.
The comments go by file and line, each with the line it is on, quoted, so
the agent finds it even once the file has moved on."
  (let ((sorted (sort (copy-sequence comments)
                      (lambda (a b)
                        (if (equal (plist-get a :file) (plist-get b :file))
                            (< (plist-get a :line) (plist-get b :line))
                          (string< (plist-get a :file) (plist-get b :file)))))))
    (concat
     (format "<review from=\"you\" project=\"%s\" comments=\"%d\">\n"
             (my/agent-helpers--attribute project) (length comments))
     (if (string-empty-p note) "" (concat note "\n\n"))
     (mapconcat (lambda (comment)
                  (let ((commit (plist-get comment :commit)))
                    (format "%s:%d (%s%s)\n> %s\n%s\n"
                            (plist-get comment :file) (plist-get comment :line)
                            (plist-get comment :kind)
                            (if commit
                                (format ", in commit %s" (substring commit 0 (min 12 (length commit))))
                              "")
                            (plist-get comment :text)
                            (plist-get comment :comment))))
                sorted "\n")
     "</review>")))

(defun my/agent-review--rank (state)
  "Return the place of an agent in STATE among the ones to send to:
finished first, then idle, working, and last one asking you something."
  (cond ((member state '("done" "error")) 0)
        ((equal state "idle") 1)
        ((equal state "working") 2)
        (t 3)))

(defun my/agent-review--targets (root)
  "Return the rows of the agents working in the repository at ROOT, the
one to send to most likely first: by `my/agent-review--rank', the most
recent in its state first.  Helpers take no input, so none of them."
  (sort (seq-filter (lambda (row)
                      (and (not (plist-get row :helper))
                           (plist-get row :dir)
                           (equal (my/agents--root (plist-get row :dir)) root)))
                    (my/agents--rows (float-time)))
        (lambda (a b)
          (let ((ra (my/agent-review--rank (plist-get a :state)))
                (rb (my/agent-review--rank (plist-get b :state))))
            (if (= ra rb)
                (> (plist-get a :since) (plist-get b :since))
              (< ra rb))))))

(defun my/agent-review--target (row)
  "Return the agent of agents list ROW as a target of
`my/agent-helpers-paste'."
  (list :kind "buffer" :buffer (plist-get row :buffer)))

(defun my/agent-review--pick (root)
  "Return the row of the agent to send ROOT's review to, asking which
when there are several."
  (let ((rows (or (my/agent-review--targets root)
                  (user-error "No agent works in %s: the comments stay for later"
                              (abbreviate-file-name root)))))
    (if (null (cdr rows))
        (car rows)
      (let* ((labels (seq-map-indexed
                      (lambda (row i)
                        (format "%d %s %s %s" (1+ i) (plist-get row :agent)
                                (my/agents--tag (plist-get row :state))
                                (replace-regexp-in-string
                                 "[\n\t]+" " " (or (plist-get row :task) ""))))
                      rows))
             (choice (completing-read "Send the review to: "
                                      (my/agent-review--ordered labels) nil t)))
        (nth (seq-position labels choice) rows)))))

(defun my/agent-review--sent (review)
  "Note REVIEW delivered: its comments are no longer pending, it is the
last review sent."
  (let ((root (plist-get review :root)))
    ;; Only those sent: a comment made while the review waited stays
    (my/agent-review--save root (seq-remove (lambda (comment)
                                              (member comment (plist-get review :comments)))
                                            (my/agent-review-comments root)))
    (my/agent-review--write (my/agent-review--store root "agent-review-sent.json")
                            (list :agent (plist-get review :agent)
                                  :sent (float-time)
                                  :message (plist-get review :message)))
    (my/agent-review--refresh root)))

(defun my/agent-review--deliver (review)
  "Paste REVIEW into its agent if it is free.
Return `delivered', `busy' or `gone'."
  (pcase-let ((`(,state . ,buffer)
               (my/agent-helpers-target-state (plist-get review :target))))
    (pcase state
      ('ready
       (my/agent-helpers-paste (plist-get review :target) buffer
                               (plist-get review :message))
       (my/agent-review--sent review)
       (message "Review sent to %s" (plist-get review :agent))
       'delivered)
      ('gone
       (message "%s is gone: the review's comments stay pending"
                (plist-get review :agent))
       'gone)
      (_ (my/agent-helpers-tell-draft buffer)
         'busy))))

(defun my/agent-review-deliver ()
  "Deliver every review waiting for its agent, if that agent is free.
Tries again in `my/agent-helpers-retry-seconds' while one waits."
  (interactive)
  (setq my/agent-review--timer nil)
  (setq my/agent-review--pending
        (seq-filter (lambda (review) (eq (my/agent-review--deliver review) 'busy))
                    my/agent-review--pending))
  (when (and my/agent-review--pending (not my/agent-review--timer))
    (setq my/agent-review--timer
          (run-at-time my/agent-helpers-retry-seconds nil
                       #'my/agent-review-deliver))))

(defun my/agent-review-send ()
  "Send the pending comments to an agent working in this repository.
The one the agents list knows there, or the one you pick when there are
several; first a note you may add.  The review waits while the agent
works or you type to it; once delivered, its comments are cleared."
  (interactive)
  (let ((root (my/agent-review--root)))
    (unless (my/agent-review-comments root)
      (user-error "%s" (substitute-command-keys
                        "No comments to send: \\[my/agent-review-comment] makes one")))
    (when (seq-find (lambda (review) (equal (plist-get review :root) root))
                    my/agent-review--pending)
      (user-error "A review of %s already waits for its agent"
                  (abbreviate-file-name root)))
    (let* ((row (my/agent-review--pick root))
           (note (string-trim (read-string "Note for the agent (optional): ")))
           ;; Read again: picking can take a while
           (comments (my/agent-review-comments root))
           (review (list :root root
                         :agent (plist-get row :agent)
                         :target (my/agent-review--target row)
                         :comments comments
                         :message (my/agent-review-message
                                   (file-name-nondirectory (directory-file-name root))
                                   note comments))))
      (push review my/agent-review--pending)
      (my/agent-review-deliver)
      (when (memq review my/agent-review--pending)
        (message "The review waits for %s, busy" (plist-get review :agent))))))

;;; In magit

(with-eval-after-load 'magit
  (add-hook 'magit-refresh-buffer-hook #'my/agent-review-show)
  (advice-add 'magit-section-show :after #'my/agent-review--section-shown))

(after! magit
  (map! :map magit-mode-map
        :localleader
        :desc "Comment on line" "c" #'my/agent-review-comment
        :desc "Delete comment" "k" #'my/agent-review-delete
        :desc "List comments" "l" #'my/agent-review-list
        :desc "Send review to agent" "s" #'my/agent-review-send))
