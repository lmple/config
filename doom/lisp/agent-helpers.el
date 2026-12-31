;;; lisp/agent-helpers.el -*- lexical-binding: t; -*-

;; Helpers report back.  An agent hands a task to a helper agent with
;; `agent-helper start' (agents/agent-helper), which asks Emacs to run it
;; headless (`my/agent-helpers-run'), as a process whose output has a
;; buffer of its own; it leaves its report in `my/agent-helpers-dir'/done/.
;; A helper stops with Emacs, as the agents do.  This file delivers the
;; report into the input of the agent that asked, as an <agent from="...">
;; message, a bracketed paste into its ghostel buffer: Claude in Emacs
;; (claude-code-ide) is known by its IDE port, any other agent by its
;; terminal's buffer name.  A report waits while its agent works or asks
;; you something, and while what you typed to it isn't sent; one whose agent is gone stays,
;; flagged in C-c o a, and is never dropped unless you say so.  Emacs
;; watches the directory for reports.
;; The delivery works for any agent, not only a helper's parent:
;; `my/agent-helpers-target-state' and `my/agent-helpers-paste' take a
;; target, which is how reviews reach their agent (lisp/agent-review.el).

(require 'json)
(require 'filenotify)
(require 'project)

;; ghostel and claude-code-ide load later, or not in the tests
(defvar ghostel--last-send-time)
(defvar claude-code-ide--session)
(defvar ghostel-program-status)
(declare-function ghostel-paste-string "ghostel")
(declare-function ghostel-send-key "ghostel")
(declare-function claude-code-ide-mcp-session-port "claude-code-ide-mcp")
;; lisp/terminals.el and lisp/agents.el, loaded first
(declare-function my/terminal-role "terminals")
(declare-function my/agents--project "agents")
(declare-function my/agents--claude-buffer-state "agents")
(declare-function my/agents--render "agents")
(defvar my/agents-row-functions)
(defvar my/agents-buffer-name)

(defvar my/agent-helpers-dir
  (expand-file-name "agent-helpers"
                    (or (getenv "XDG_STATE_HOME") "~/.local/state"))
  "Where agents/agent-helper keeps its helpers.
One directory per helper, in running/ while it works, in done/ once it
has finished, in delivered/ once its report has gone to its agent.")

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

(defvar my/agent-helpers--told nil
  "IDs of your own helpers' reports, already announced.")

(defvar my/agent-helpers-script
  (expand-file-name "../agents/agent-helper" (file-truename doom-user-dir))
  "agents/agent-helper, which C-c o h runs.")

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
Its meta.json's fields (:id, :agent, :task, :read_only, :cwd, :started,
:parent, itself a plist, and a Claude's :session), plus :dir, and once it
has finished :status (the exit code) and :finished (when, as a float
time)."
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

(defun my/agent-helpers-session (helper)
  "Return the id of the session HELPER runs in, or nil if it isn't known.
agent-helper chose a Claude's; Codex says its own at the start of its err,
before the task; pi says none."
  (pcase (plist-get helper :agent)
    ("claude" (plist-get helper :session))
    ("codex" (let ((err (or (my/agent-helpers--file (plist-get helper :dir) "err") "")))
               (and (string-match "^session id: \\([0-9a-f-]+\\)$" err)
                    (match-string 1 err))))))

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

(defun my/agent-helpers-cut (text whole)
  "Return TEXT, cut at `my/agent-helpers-max-chars' if it is longer.
It then says that file WHOLE holds all of it."
  (if (<= (length text) my/agent-helpers-max-chars)
      text
    (format "%s\n[Cut at %d characters: the whole report is in %s]"
            (substring text 0 my/agent-helpers-max-chars)
            my/agent-helpers-max-chars whole)))

(defun my/agent-helpers-message (helper report errors)
  "Return the message HELPER's agent gets: REPORT, its output.
A report longer than `my/agent-helpers-max-chars' is cut, saying where
the whole one is.  A helper that failed adds the end of its ERRORS."
  (let* ((status (plist-get helper :status))
         (body (string-trim (or report "")))
         ;; pi prints nothing when its last turn holds no text, as when the
         ;; local model runs out of context: say so rather than send nothing
         (body (if (string-empty-p body)
                   "[No report: the helper printed nothing. Its session in pi or Claude may say why.]"
                 body))
         (whole (expand-file-name
                 "out" (expand-file-name (plist-get helper :id)
                                         (expand-file-name
                                          "delivered" my/agent-helpers-dir))))
         (body (my/agent-helpers-cut body whole))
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

(defun my/agent-helpers--typing-p (buffer)
  "Non-nil if you typed to terminal BUFFER in the last few seconds."
  (when-let* (((local-variable-p 'ghostel--last-send-time buffer))
              (sent (buffer-local-value 'ghostel--last-send-time buffer)))
    (< (float-time (time-since sent)) my/agent-helpers-typing-seconds)))

(defvar-local my/agent-helpers--draft nil
  "Non-nil while you typed something in this terminal and haven't sent it.
`told' once you know that a report waits for it.")

(defconst my/agent-helpers--typing-commands
  '(ghostel--self-insert ghostel-paste ghostel-yank ghostel-yank-pop
    ghostel-xterm-paste ghostel--drop)
  "The commands that put text in a terminal's input.")

(defun my/agent-helpers--draft-after (draft command event state)
  "Return `my/agent-helpers--draft' once COMMAND has run on EVENT.
DRAFT is its value before, STATE the agent's.  Deleting all you typed
still counts as a draft: Emacs doesn't see the agent's input."
  (cond ((memq command my/agent-helpers--typing-commands)
         ;; A digit answers an agent's question, with no return
         (or draft (not (string-prefix-p "waiting" state))))
        ((eq command 'ghostel-send-C-c) nil)
        ((and (eq command 'ghostel--send-event) (memq event '(?\r return))) nil)
        (t draft)))

(defun my/agent-helpers--note-draft ()
  "Note whether the last command left something unsent in this terminal."
  (setq my/agent-helpers--draft
        (my/agent-helpers--draft-after my/agent-helpers--draft this-command
                                       last-command-event
                                       (my/agents--claude-buffer-state))))

(defun my/agent-helpers--watch-drafts-h ()
  "Follow what you type in this terminal."
  (add-hook 'post-command-hook #'my/agent-helpers--note-draft nil t))

(add-hook 'ghostel-mode-hook #'my/agent-helpers--watch-drafts-h)

(defun my/agent-helpers-tell-draft (buffer)
  "Say, once, that a message waits for what you typed in terminal BUFFER."
  (when (and buffer
             (eq (buffer-local-value 'my/agent-helpers--draft buffer) t)
             (not (my/agent-helpers--typing-p buffer)))
    (with-current-buffer buffer
      (setq my/agent-helpers--draft 'told))
    (message "A message waits for %s: send what you typed there, or clear it with C-c C-c"
             (buffer-name buffer))))

(defun my/agent-helpers--buffer-state (buffer)
  "Return (STATE . BUFFER) for the agent in terminal BUFFER, see
`my/agent-helpers-target-state'."
  (cond ((not (buffer-live-p buffer)) (list 'gone))
        ((or (not (member (with-current-buffer buffer
                            (my/agents--claude-buffer-state))
                          '("idle" "done" "error")))
             (buffer-local-value 'my/agent-helpers--draft buffer)
             (my/agent-helpers--typing-p buffer))
         (cons 'busy buffer))
        (t (cons 'ready buffer))))

(defun my/agent-helpers--target-buffer (target)
  "Return the terminal of agent TARGET in Emacs, or nil when it is gone.
TARGET as for `my/agent-helpers-target-state'."
  (pcase (plist-get target :kind)
    ("emacs" (my/agent-helpers--ide-buffer (plist-get target :port)))
    ;; A buffer, or its name from a helper's meta.json
    ("buffer" (let ((buffer (get-buffer (plist-get target :buffer))))
                (and buffer (my/agent-helpers--agent-in-p buffer) buffer)))
    ;; You, from C-c o h: no terminal to paste into
    ("you" nil)
    (kind (error "Unknown kind of agent %S in %S" kind target))))

(defun my/agent-helpers--agent-in-p (buffer)
  "Non-nil while an agent runs in terminal BUFFER: a Claude session, or
a program reporting its state there.  Once the agent quits, its terminal
is a shell, which a report pasted and sent would run as a command."
  (or (local-variable-p 'claude-code-ide--session buffer)
      (and (local-variable-p 'ghostel-program-status buffer)
           (plist-get (cdr (assoc "" (buffer-local-value 'ghostel-program-status
                                                         buffer)))
                      :app))))

(defun my/agent-helpers-target-state (target)
  "Return (STATE . BUFFER) for agent TARGET, a plist by :kind:
\"emacs\", Claude in Emacs by its IDE :port; \"buffer\", any agent in a
ghostel :buffer of its own, the buffer or its name.  STATE is `ready' to
take a message, `busy' (working, asking you something, or holding what
you typed and haven't sent) or `gone'.  BUFFER is its terminal."
  (my/agent-helpers--buffer-state (my/agent-helpers--target-buffer target)))

(defun my/agent-helpers--parent (helper)
  "Return (STATE . BUFFER) for HELPER's agent, see
`my/agent-helpers-target-state'."
  (my/agent-helpers-target-state (plist-get helper :parent)))

(defun my/agent-helpers-paste (_target buffer text)
  "Paste TEXT into agent TARGET, in its terminal BUFFER, and send it.
TARGET as for `my/agent-helpers-target-state'."
  (with-current-buffer buffer
    (ghostel-paste-string text))
  ;; Return a moment later: sent with the paste, it can arrive before the
  ;; agent has taken the paste in
  (run-at-time 0.3 nil (lambda ()
                         (when (buffer-live-p buffer)
                           (with-current-buffer buffer
                             (ghostel-send-key "return"))))))

(defun my/agent-helpers--paste (helper buffer text)
  "Paste TEXT into HELPER's agent, in its terminal BUFFER, and send it."
  (my/agent-helpers-paste (plist-get helper :parent) buffer text))

;;; Delivering

(defun my/agent-helpers--move (helper state)
  "Move finished HELPER's directory to STATE's, \"delivered\"."
  (let ((to (expand-file-name state my/agent-helpers-dir)))
    (make-directory to t)
    (rename-file (directory-file-name (plist-get helper :dir))
                 (expand-file-name (plist-get helper :id) to))))

(defun my/agent-helpers--for-you-p (helper)
  "Non-nil when you started HELPER yourself (C-c o h)."
  (equal (plist-get (plist-get helper :parent) :kind) "you"))

(defun my/agent-helpers--tell (helper)
  "Announce your finished HELPER, once; its report stays for you to read.
Return `kept'."
  (let ((id (plist-get helper :id)))
    (unless (member id my/agent-helpers--told)
      (push id my/agent-helpers--told)
      (alert (format "%s #%s %s: RET on its row in C-c o a opens the report"
                     (plist-get helper :agent) id
                     (if (eql (plist-get helper :status) 0)
                         "finished"
                       (format "failed (exit %s)" (plist-get helper :status))))
             :title "Helper done")))
  'kept)

(defun my/agent-helpers--deliver (helper)
  "Deliver finished HELPER's report if its agent is ready.
Return `delivered', `busy' or `gone', or `kept' for yours.  The first
time its agent is found gone, says so."
  (if (my/agent-helpers--for-you-p helper)
      (my/agent-helpers--tell helper)
    (my/agent-helpers--deliver-to-agent helper)))

(defun my/agent-helpers--deliver-to-agent (helper)
  "Deliver finished HELPER's report to its agent, see `my/agent-helpers--deliver'."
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
      (_ (my/agent-helpers-tell-draft buffer)
         'busy))))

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
  (my/agent-helpers--target-buffer (plist-get helper :parent)))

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
                            (pcase (plist-get p :kind)
                              ("you" "you")
                              ("buffer" (plist-get p :buffer))
                              (_ (format "Claude on port %s" (plist-get p :port)))))))
          :since (or (plist-get helper :finished) (plist-get helper :started))
          :session (lambda () (my/agent-helpers-session helper))
          :visit (lambda () (my/agent-helpers-visit helper))
          :dismiss (lambda () (my/agent-helpers-dismiss helper)))))

(defun my/agent-helpers--rows ()
  "Return the agents list's rows for the helpers: running, then finished.
A running one shows working, or failed once its process is gone: it
stopped with Emacs.  A finished one shows done while its report waits
for its agent, and undelivered once its agent is gone."
  (append
   (mapcar (lambda (helper)
             (my/agent-helpers--row
              helper (if (my/agent-helpers--live-p helper) "working" "error")))
           (my/agent-helpers-list "running"))
   (mapcar (lambda (helper)
             (my/agent-helpers--row
              helper (if (member (plist-get helper :id) my/agent-helpers--gone)
                         "undelivered"
                       "done")))
           (my/agent-helpers-list "done"))))

(defun my/agent-helpers-visit (helper)
  "Show HELPER: its output buffer while it runs, else its report.
Your own helper's report, once shown, is read: it leaves the list."
  (let ((out (expand-file-name "out" (plist-get helper :dir)))
        (buffer (get-buffer (my/agent-helpers--output-buffer (plist-get helper :id)))))
    (cond
     ((and (not (plist-get helper :status)) buffer)
      (pop-to-buffer buffer))
     ((and (plist-get helper :status) (my/agent-helpers--for-you-p helper))
      (let ((id (plist-get helper :id)))
        (my/agent-helpers--move helper "delivered")
        (setq my/agent-helpers--told (delete id my/agent-helpers--told))
        (find-file-read-only (expand-file-name
                              "out" (expand-file-name id (expand-file-name
                                                          "delivered" my/agent-helpers-dir))))
        (when (get-buffer my/agents-buffer-name)
          (my/agents--render))))
     (t
      (unless (file-exists-p out)
        (user-error "Helper #%s's report has moved on: it was delivered"
                    (plist-get helper :id)))
      (find-file-read-only out)))))

(defun my/agent-helpers-dismiss (helper)
  "Drop HELPER's report without delivering it, once you confirm.
Only once it has finished, or stopped with Emacs."
  (when (my/agent-helpers--live-p helper)
    (user-error "Helper #%s is still running: kill its buffer %s to stop it"
                (plist-get helper :id)
                (my/agent-helpers--output-buffer (plist-get helper :id))))
  (when (y-or-n-p (format "Drop the report of helper %s #%s undelivered? "
                          (plist-get helper :agent) (plist-get helper :id)))
    (my/agent-helpers--move helper "delivered")
    (setq my/agent-helpers--gone (delete (plist-get helper :id)
                                         my/agent-helpers--gone))
    (my/agents--render)))

;;; Running

(defun my/agent-helpers--output-buffer (id)
  "Return the name of helper ID's output buffer."
  (format "*agent-helper #%s*" id))

(defun my/agent-helpers--process-name (id)
  "Return the name of helper ID's process."
  (format "agent-helper-%s" id))

(defun my/agent-helpers--live-p (helper)
  "Non-nil while HELPER's process runs in this Emacs."
  (process-live-p (get-process (my/agent-helpers--process-name
                                (plist-get helper :id)))))

(defun my/agent-helpers-run (id script)
  "Run helper ID with SCRIPT, agents/agent-helper, as an Emacs process.
Called by `agent-helper start' through emacsclient.  The output goes to
`my/agent-helpers--output-buffer', which RET on the helper's row in the
agents list shows.  Returns ID."
  (make-process :name (my/agent-helpers--process-name id)
                :buffer (get-buffer-create (my/agent-helpers--output-buffer id))
                :command (list script "run" id)
                :connection-type 'pipe
                ;; It stops with Emacs, as the agents do
                :noquery t)
  id)

;;; Starting one yourself

(declare-function alert "alert")
(declare-function my/available-project-agents "terminals")

(defun my/agent-helpers-start (agent task read-only dir)
  "Start helper AGENT on TASK in DIR, its report for you; return its id.
READ-ONLY as agent-helper's --read-only.  agent-helper records it and
leaves the running to Emacs: it can't ask Emacs, which waits for it."
  (let ((default-directory (file-name-as-directory dir))
        (process-environment (cons "AGENT_HELPER_FOR_YOU=1" process-environment)))
    (with-temp-buffer
      (let ((code (apply #'call-process my/agent-helpers-script nil t nil "start"
                         (append (and read-only '("--read-only")) (list agent task))))
            (out (string-trim (buffer-string))))
        (unless (eql code 0)
          (user-error "%s" out))
        (my/agent-helpers-run out my/agent-helpers-script)
        (when (get-buffer my/agents-buffer-name)
          (my/agents--render))
        out))))

(defun my/agent-helpers-start-for-you (agent task &optional read-only)
  "Hand TASK to a helper AGENT in this project; its report comes to you.
With a prefix argument, READ-ONLY.  A popup says when it's done; RET on
its row in the agents list opens the report."
  (interactive (list (completing-read "Helper: " (my/available-project-agents) nil t)
                     (read-string "Task: ")
                     current-prefix-arg))
  (let* ((project (project-current))
         (id (my/agent-helpers-start agent task read-only
                                     (if project (project-root project) default-directory))))
    (message "Helper %s #%s started%s: C-c o a shows it" agent id
             (if read-only ", read-only" ""))))

(map! :leader
      :desc "Hand a task to a helper" "o h" #'my/agent-helpers-start-for-you)

;;; Ending with their workspace

(declare-function persp-name "persp-mode")

(defun my/agent-helpers-end-with-workspace (persp)
  "Stop the helpers working in PERSP's project, and drop them.
The workspace's agents end with it (lisp/terminals.el), so their reports
would have nowhere to go.  On `persp-before-kill-functions'.  A helper runs
in a process group of its own: the agent under agent-helper stops too.
Reports already finished stay, for the agents list to show."
  (let ((name (persp-name persp)))
    (dolist (helper (my/agent-helpers-list "running"))
      (when (equal (plist-get (my/agent-helpers--row helper "working") :workspace) name)
        (let* ((id (plist-get helper :id))
               (process (get-process (my/agent-helpers--process-name id)))
               (buffer (get-buffer (my/agent-helpers--output-buffer id))))
          (when process (delete-process process))
          (when buffer (kill-buffer buffer))
          (my/agent-helpers--move helper "delivered"))))
    (my/agents--render)))

(after! persp-mode
  (add-hook 'persp-before-kill-functions #'my/agent-helpers-end-with-workspace))

(add-to-list 'my/agents-row-functions #'my/agent-helpers--rows t)

(unless noninteractive
  (my/agent-helpers-watch))
