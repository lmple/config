;;; lisp/agent-helpers.el -*- lexical-binding: t; -*-

;; Helpers report back.  An agent hands a task to a helper agent with
;; `agent-helper start' (agents/agent-helper), which runs it headless in
;; the zellij session agent-helpers and leaves its report in
;; `my/agent-helpers-dir'/done/.  This file delivers the report into the
;; input of the agent that asked, as an <agent from="..."> message:
;; - Claude in Emacs (claude-code-ide), known by its IDE port: a bracketed
;;   paste into its ghostel buffer;
;; - an agent in zellij, known by its pane: zellij's own paste.
;; A report waits while its agent works or asks you something, and while
;; you type to it; one whose agent is gone stays, flagged in C-c o a, and
;; is never dropped unless you say so.  Emacs watches the directory, so
;; nothing calls into Emacs from outside.
;; The delivery works for any agent, not only a helper's parent:
;; `my/agent-helpers-target-state' and `my/agent-helpers-paste' take a
;; target, which is how reviews reach their agent (lisp/agent-review.el).

(require 'json)
(require 'filenotify)
(require 'project)

;; ghostel and claude-code-ide load later, or not in the tests
(defvar ghostel--last-send-time)
(defvar claude-code-ide--session)
(declare-function ghostel-paste-string "ghostel")
(declare-function ghostel-send-key "ghostel")
(declare-function claude-code-ide-mcp-session-port "claude-code-ide-mcp")
;; lisp/terminals.el and lisp/agents.el, loaded first
(declare-function my/ghostel-session "terminals")
(declare-function my/terminal-role "terminals")
(declare-function my/agents--project "agents")
(declare-function my/agents--claude-buffer-state "agents")
(declare-function my/agents--render "agents")
(defvar my/agents-row-functions)
(defvar my/agents-buffer-name)
(defvar my/zellij-session)

(defvar my/agent-helpers-dir
  (expand-file-name "agent-helpers"
                    (or (getenv "XDG_STATE_HOME") "~/.local/state"))
  "Where agents/agent-helper keeps its helpers.
One directory per helper, in running/ while it works, in done/ once it
has finished, in delivered/ once its report has gone to its agent.")

(defvar my/agent-helpers-session "agent-helpers"
  "The zellij session the helpers run in, as in agents/agent-helper.")

(defvar my/agent-helpers-max-chars 8000
  "Longest report pasted into an agent; past it, the message says where
the whole report is.")

(defvar my/agent-helpers-typing-seconds 10
  "A report waits this long after you last typed to its agent in Emacs,
so it doesn't land in the middle of what you're writing.")

(defvar my/agent-helpers-retry-seconds 5
  "Seconds between tries for a report whose agent is busy.")

(defvar my/agent-helpers--watch nil
  "The `file-notify' watch on done/, or nil.")

(defvar my/agent-helpers--timer nil
  "The timer of the next delivery attempt, or nil.")

(defvar my/agent-helpers--gone nil
  "IDs of the reports whose agent is gone, already told about.")

;;; Reading the helpers

(defun my/agent-helpers--file (dir name)
  "Return the contents of file NAME in DIR, or nil if there's none."
  (let ((file (expand-file-name name dir)))
    (and (file-exists-p file)
         (with-temp-buffer
           (insert-file-contents file)
           (buffer-string)))))

(defun my/agent-helpers--read (dir)
  "Return the helper in DIR as a plist, or nil while it is being created.
Its meta.json's fields (:id, :agent, :task, :read_only, :cwd, :started
and :parent, itself a plist), plus :dir, and once it has finished :status
\(the exit code) and :finished (when, as a float time)."
  (when-let* ((meta (my/agent-helpers--file dir "meta.json")))
    (let ((status (expand-file-name "status" dir)))
      (append (list :dir dir)
              (and (file-exists-p status)
                   (list :status (string-to-number
                                  (my/agent-helpers--file dir "status"))
                         :finished (float-time
                                    (file-attribute-modification-time
                                     (file-attributes status)))))
              (json-parse-string meta :object-type 'plist
                                 :false-object nil)))))

(defun my/agent-helpers-list (state)
  "Return the helpers in STATE, \"running\" or \"done\", oldest first."
  (let ((dir (expand-file-name state my/agent-helpers-dir)))
    (and (file-directory-p dir)
         (sort (delq nil (mapcar #'my/agent-helpers--read
                                 (directory-files dir t "\\`[^.]")))
               (lambda (a b) (< (plist-get a :started)
                                (plist-get b :started)))))))

;;; The message

(defun my/agent-helpers--attribute (text)
  "Return TEXT fit for an attribute of the message's tag."
  (let ((one-line (replace-regexp-in-string "[\n\t ]+" " " (string-trim text))))
    (replace-regexp-in-string
     "[&\"<>]"
     (lambda (char) (pcase char
                      ("&" "&amp;") ("\"" "&quot;") ("<" "&lt;") (_ "&gt;")))
     (truncate-string-to-width one-line 200 nil nil "…")
     t t)))

(defun my/agent-helpers-message (helper report errors)
  "Return the message HELPER's agent gets: REPORT, its output.
A report longer than `my/agent-helpers-max-chars' is cut, saying where
the whole one is.  A helper that failed adds the end of its ERRORS."
  (let* ((max my/agent-helpers-max-chars)
         (status (plist-get helper :status))
         (body (string-trim (or report "")))
         ;; pi prints nothing when its last turn holds no text, as when the
         ;; local model runs out of context: say so rather than send nothing
         (body (if (string-empty-p body)
                   (format "[No report: the helper printed nothing. Its session in pi or Claude, or `zellij attach %s` while it is open, may say why.]"
                           my/agent-helpers-session)
                 body))
         (whole (expand-file-name
                 "out" (expand-file-name (plist-get helper :id)
                                         (expand-file-name
                                          "delivered" my/agent-helpers-dir))))
         (body (if (> (length body) max)
                   (format "%s\n[Cut at %d characters: the whole report is in %s]"
                           (substring body 0 max) max whole)
                 body))
         (errors (string-trim (or errors "")))
         (body (if (or (eql status 0) (string-empty-p errors))
                   body
                 (format "%s\n[It failed; the end of its errors:]\n%s"
                         body
                         (substring errors (max 0 (- (length errors) 2000)))))))
    (format "<agent from=\"%s #%s\" task=\"%s\" exit=\"%s\">\n%s\n</agent>"
            (plist-get helper :agent) (plist-get helper :id)
            (my/agent-helpers--attribute (plist-get helper :task))
            status body)))

;;; Its agent

(defun my/agent-helpers--ide-buffer (port)
  "Return the buffer of the claude-code-ide session on PORT, or nil."
  (seq-find (lambda (buffer)
              (and (local-variable-p 'claude-code-ide--session buffer)
                   (when-let* ((session (buffer-local-value
                                         'claude-code-ide--session buffer)))
                     (equal (claude-code-ide-mcp-session-port session) port))))
            (buffer-list)))

(defun my/agent-helpers--zellij (&rest args)
  "Run zellij with ARGS and return its output; signal if it fails."
  (with-temp-buffer
    (let ((code (apply #'call-process "zellij" nil t nil args)))
      (unless (zerop code)
        (error "zellij %s failed (%s): %s"
               (string-join args " ") code (string-trim (buffer-string))))
      (buffer-string))))

(defun my/agent-helpers--zellij-pane (session pane)
  "Return terminal PANE of zellij SESSION as a plist, or nil if it's gone."
  (when-let* ((json (ignore-errors
                      ;; A session that is gone fails: so is its pane
                      (my/agent-helpers--zellij "-s" session "action"
                                                "list-panes" "--all" "--json"))))
    (seq-find (lambda (p)
                (and (equal (format "%s" (plist-get p :id)) pane)
                     (not (plist-get p :is_plugin))
                     (not (plist-get p :exited))))
              (json-parse-string json :object-type 'plist :array-type 'list
                                 :false-object nil :null-object nil))))

(defun my/agent-helpers--typing-p (buffer)
  "Non-nil if you typed to terminal BUFFER in the last few seconds."
  (when-let* (((local-variable-p 'ghostel--last-send-time buffer))
              (sent (buffer-local-value 'ghostel--last-send-time buffer)))
    (< (float-time (time-since sent)) my/agent-helpers-typing-seconds)))

(defun my/agent-helpers--buffer-state (buffer)
  "Return (STATE . BUFFER) for the agent in terminal BUFFER, see
`my/agent-helpers-target-state'."
  (cond ((not (buffer-live-p buffer)) (list 'gone))
        ((or (not (member (with-current-buffer buffer
                            (my/agents--claude-buffer-state))
                          '("idle" "done" "error")))
             (my/agent-helpers--typing-p buffer))
         (cons 'busy buffer))
        (t (cons 'ready buffer))))

(defun my/agent-helpers-target-state (target)
  "Return (STATE . BUFFER) for agent TARGET, a plist by :kind:
\"emacs\", Claude in Emacs by its IDE :port; \"buffer\", any agent in a
ghostel :buffer of its own; \"zellij\", an agent in zellij by :session and
:pane.  STATE is `ready' to take a message, `busy' (working, asking you
something, or you're typing to it) or `gone'.  BUFFER is its terminal in
Emacs, for the first two kinds."
  (pcase (plist-get target :kind)
    ("emacs"
     (my/agent-helpers--buffer-state
      (my/agent-helpers--ide-buffer (plist-get target :port))))
    ("buffer" (my/agent-helpers--buffer-state (plist-get target :buffer)))
    ("zellij"
     (let ((pane (my/agent-helpers--zellij-pane (plist-get target :session)
                                                (plist-get target :pane))))
       (cond ((not pane) (list 'gone))
             ;; What Claude Code sets in zellij (doom/agents.sh); pi sets
             ;; nothing, so it is always ready
             ((member (plist-get (plist-get pane :attention) :status)
                      '("Working" "NeedsYou"))
              (list 'busy))
             (t (list 'ready)))))
    (kind (error "Unknown kind of agent %S in %S" kind target))))

(defun my/agent-helpers--parent (helper)
  "Return (STATE . BUFFER) for HELPER's agent, see
`my/agent-helpers-target-state'."
  (my/agent-helpers-target-state (plist-get helper :parent)))

(defun my/agent-helpers-paste (target buffer text)
  "Paste TEXT into agent TARGET, in its terminal BUFFER when it is in
Emacs, and send it.  TARGET as for `my/agent-helpers-target-state'."
  (pcase (plist-get target :kind)
    ((or "emacs" "buffer")
     (with-current-buffer buffer
       (ghostel-paste-string text))
     ;; Return a moment later: sent with the paste, it can arrive before
     ;; the agent has taken the paste in
     (run-at-time 0.3 nil (lambda ()
                            (when (buffer-live-p buffer)
                              (with-current-buffer buffer
                                (ghostel-send-key "return"))))))
    ("zellij"
     (let ((session (plist-get target :session))
           (pane (plist-get target :pane)))
       (my/agent-helpers--zellij "-s" session "action" "paste"
                                 "--pane-id" pane text)
       (run-at-time 0.3 nil #'my/agent-helpers--zellij
                    "-s" session "action" "write-chars"
                    "--pane-id" pane "\r")))
    (kind (error "Unknown kind of agent %S in %S" kind target))))

(defun my/agent-helpers--paste (helper buffer text)
  "Paste TEXT into HELPER's agent, in BUFFER when it is in Emacs, and send it."
  (my/agent-helpers-paste (plist-get helper :parent) buffer text))

;;; Delivering

(defun my/agent-helpers--move (helper state)
  "Move finished HELPER's directory to STATE's, \"delivered\"."
  (let ((to (expand-file-name state my/agent-helpers-dir)))
    (make-directory to t)
    (rename-file (directory-file-name (plist-get helper :dir))
                 (expand-file-name (plist-get helper :id) to))))

(defun my/agent-helpers--deliver (helper)
  "Deliver finished HELPER's report if its agent is ready.
Return `delivered', `busy' or `gone'.  The first time its agent is found
gone, says so."
  (pcase-let* ((`(,state . ,buffer) (my/agent-helpers--parent helper))
               (id (plist-get helper :id)))
    (pcase state
      ('ready
       (let ((dir (plist-get helper :dir)))
         (my/agent-helpers--paste
          helper buffer
          (my/agent-helpers-message helper
                                    (my/agent-helpers--file dir "out")
                                    (my/agent-helpers--file dir "err"))))
       (my/agent-helpers--move helper "delivered")
       'delivered)
      ('gone
       (unless (member id my/agent-helpers--gone)
         (push id my/agent-helpers--gone)
         (message "Helper %s #%s finished, but its agent is gone: C-c o a lists its report"
                  (plist-get helper :agent) id))
       'gone)
      (_ 'busy))))

(defun my/agent-helpers-deliver ()
  "Deliver every finished helper's report whose agent is ready.
Tries again in `my/agent-helpers-retry-seconds' while one waits for a
busy agent."
  (interactive)
  (setq my/agent-helpers--timer nil)
  ;; One report per agent per try: its return goes a moment after the
  ;; paste, so a second one now would land in the same input
  (let* ((served nil)
         (results
          (mapcar (lambda (helper)
                    (let ((parent (plist-get helper :parent)))
                      (if (member parent served)
                          'busy
                        (let ((result (my/agent-helpers--deliver helper)))
                          (when (eq result 'delivered)
                            (push parent served))
                          result))))
                  (my/agent-helpers-list "done"))))
    (when (memq 'busy results)
      (my/agent-helpers--soon my/agent-helpers-retry-seconds))
    (when (and (memq 'delivered results)
               (get-buffer my/agents-buffer-name))
      (my/agents--render))))

(defun my/agent-helpers--soon (&optional seconds)
  "Deliver in SECONDS, by default at once; one attempt pending at a time."
  (unless my/agent-helpers--timer
    (setq my/agent-helpers--timer
          (run-at-time (or seconds 0.5) nil #'my/agent-helpers-deliver))))

(defun my/agent-helpers-watch ()
  "Deliver the reports as they arrive, and those that came while Emacs was down."
  (let ((done (expand-file-name "done" my/agent-helpers-dir)))
    (make-directory done t)
    (unless my/agent-helpers--watch
      (setq my/agent-helpers--watch
            (file-notify-add-watch done '(change)
                                   (lambda (_event) (my/agent-helpers--soon)))))
    (my/agent-helpers--soon)))

;;; In the agents list

(defun my/agent-helpers--parent-buffer (helper)
  "Return the terminal of HELPER's agent in Emacs, or nil."
  (let ((parent (plist-get helper :parent)))
    (pcase (plist-get parent :kind)
      ("emacs" (my/agent-helpers--ide-buffer (plist-get parent :port)))
      ("zellij"
       (seq-find (lambda (buffer)
                   (equal (buffer-local-value 'my/zellij-session buffer)
                          (plist-get parent :session)))
                 (seq-filter (lambda (buffer)
                               (local-variable-p 'my/zellij-session buffer))
                             (buffer-list)))))))

(defun my/agent-helpers--row (helper state)
  "Return HELPER's row in the agents list, in STATE."
  (let* ((parent (my/agent-helpers--parent-buffer helper))
         (cwd (plist-get helper :cwd))
         (project (or (and parent (my/agents--project parent))
                      (when-let* ((project (project-current nil cwd)))
                        (project-name project))
                      (file-name-nondirectory (directory-file-name cwd)))))
    (list :id (list 'helper (plist-get helper :id))
          :helper t
          :state state
          :workspace project
          :dir cwd
          :agent (format "%s #%s" (plist-get helper :agent)
                         (plist-get helper :id))
          :task (format "%s  (for %s)" (plist-get helper :task)
                        (if parent
                            (or (my/terminal-role (buffer-name parent))
                                (buffer-name parent))
                          (let ((p (plist-get helper :parent)))
                            (or (plist-get p :session)
                                (format "Claude on port %s" (plist-get p :port))))))
          :since (or (plist-get helper :finished) (plist-get helper :started))
          :visit (lambda () (my/agent-helpers-visit helper))
          :dismiss (lambda () (my/agent-helpers-dismiss helper)))))

(defun my/agent-helpers--rows ()
  "Return the agents list's rows for the helpers: running, then finished.
A finished one shows done while its report waits for its agent, and
undelivered once its agent is gone."
  (append
   (mapcar (lambda (helper) (my/agent-helpers--row helper "working"))
           (my/agent-helpers-list "running"))
   (mapcar (lambda (helper)
             (my/agent-helpers--row
              helper (if (member (plist-get helper :id) my/agent-helpers--gone)
                         "undelivered"
                       "done")))
           (my/agent-helpers-list "done"))))

(defun my/agent-helpers-visit (helper)
  "Show HELPER: its pane in zellij while it runs, else its report."
  (let ((out (expand-file-name "out" (plist-get helper :dir))))
    (if (and (not (plist-get helper :status)) (file-directory-p (plist-get helper :dir)))
        (my/ghostel-session (expand-file-name "~/") "~ :: agent-helpers"
                            my/agent-helpers-session)
      (unless (file-exists-p out)
        (user-error "Helper #%s's report has moved on: it was delivered"
                    (plist-get helper :id)))
      (find-file-read-only out))))

(defun my/agent-helpers-dismiss (helper)
  "Drop finished HELPER's report without delivering it, once you confirm."
  (unless (plist-get helper :status)
    (user-error "Helper #%s is still running: stop it in zellij session %s"
                (plist-get helper :id) my/agent-helpers-session))
  (when (y-or-n-p (format "Drop the report of helper %s #%s undelivered? "
                          (plist-get helper :agent) (plist-get helper :id)))
    (my/agent-helpers--move helper "delivered")
    (setq my/agent-helpers--gone (delete (plist-get helper :id)
                                         my/agent-helpers--gone))
    (my/agents--render)))

(add-to-list 'my/agents-row-functions #'my/agent-helpers--rows t)

(unless noninteractive
  (my/agent-helpers-watch))
