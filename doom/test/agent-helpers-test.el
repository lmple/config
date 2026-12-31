;;; agent-helpers-test.el --- tests for doom/lisp/agent-helpers.el -*- lexical-binding: t; -*-

;; Run (no Doom, no daemon, no ghostel or agents):
;;   emacs -Q --batch -l doom/test/agent-helpers-test.el -f ert-run-tests-batch-and-exit
;; Helpers are directories made here, as agents/agent-helper leaves them
;; (its own tests: agents/test/agent-helper-test.sh); pasting is stubbed.  The real paths are checked live (README, "Helpers that report back").

(require 'ert)
(require 'cl-lib)

(defconst my/test-dir (file-name-directory (or load-file-name buffer-file-name)))
(dolist (dir (file-expand-wildcards
              (format "~/.config/emacs/.local/straight/build-%s/nerd-icons" emacs-version)))
  (add-to-list 'load-path dir t))

(defmacro after! (feature &rest body) `(with-eval-after-load ',feature ,@body))
(defmacro map! (&rest _) nil)
(defvar doom-user-dir (expand-file-name "../" my/test-dir))
(defun my/terminal-role (buffer-name)
  (and (string-match ".* :: \\(.+\\)\\'" buffer-name)
       (match-string 1 buffer-name)))
;; claude-code-ide's session, reduced to its port
(defvar claude-code-ide--session nil)
(cl-defstruct (my/test-session (:constructor my/test-session-make)) port)
(defalias 'claude-code-ide-mcp-session-port #'my/test-session-port)

(load (expand-file-name "../lisp/agents.el" my/test-dir) nil t)
(load (expand-file-name "../lisp/agent-helpers.el" my/test-dir) nil t)

(defun my/test-helper (state id &rest fields)
  "Make helper ID in STATE's directory; return its directory.
FIELDS: :parent (a JSON string), :agent, :session, :task, :out, :err,
:status, :cwd, :started; the meta.json only when :meta isn't `none'."
  (let ((dir (expand-file-name id (expand-file-name state my/agent-helpers-dir))))
    (make-directory dir t)
    (unless (eq (plist-get fields :meta) 'none)
      (with-temp-file (expand-file-name "meta.json" dir)
        (insert (format "{\"id\":%S,\"agent\":%S,\"session\":%S,\"task\":%S,\"read_only\":false,\"cwd\":%S,\"started\":%s,\"parent\":%s}"
                        id (or (plist-get fields :agent) "pi-local")
                        (or (plist-get fields :session) "")
                        (or (plist-get fields :task) "list the TODOs")
                        (or (plist-get fields :cwd) temporary-file-directory)
                        (or (plist-get fields :started) 1000)
                        (or (plist-get fields :parent)
                            "{\"kind\":\"emacs\",\"port\":4242}")))))
    (dolist (name '("out" "err" "status"))
      (when-let* ((text (plist-get fields (intern (concat ":" name)))))
        (with-temp-file (expand-file-name name dir) (insert text))))
    dir))

(defmacro my/test-with-helpers (&rest body)
  "Run BODY with an empty helpers directory and nothing told yet."
  `(let ((my/agent-helpers-dir (make-temp-file "helpers" t))
         (my/agent-helpers--gone nil)
         (my/agent-helpers--told nil)
         (my/agent-helpers--timer nil))
     (unwind-protect (progn ,@body)
       (when (timerp my/agent-helpers--timer)
         (cancel-timer my/agent-helpers--timer))
       (delete-directory my/agent-helpers-dir t))))

(defmacro my/test-with-ide-buffer (state &rest body)
  "Run BODY with `buffer', a claude-code-ide buffer on port 4242 in STATE."
  (declare (indent 1))
  `(let ((buffer (generate-new-buffer "config :: claude-ide")))
     (unwind-protect
         (cl-letf (((symbol-function 'my/agents--claude-buffer-state)
                    (lambda () ,state)))
           (with-current-buffer buffer
             (setq-local claude-code-ide--session (my/test-session-make :port 4242)))
           ,@body)
       (when (buffer-live-p buffer) (kill-buffer buffer)))))

;;; Reading

(ert-deftest my/agent-helpers-read ()
  (my/test-with-helpers
   (my/test-helper "done" "aa1111" :out "report" :status "3\n")
   (my/test-helper "done" "bb2222" :started 500)
   ;; Being created: no meta.json yet
   (my/test-helper "done" "cc3333" :meta 'none)
   (let ((helpers (my/agent-helpers-list "done")))
     (should (equal (mapcar (lambda (h) (plist-get h :id)) helpers)
                    '("bb2222" "aa1111")))
     (let ((a (cadr helpers)))
       (should (equal (plist-get a :status) 3))
       (should (numberp (plist-get a :finished)))
       (should (equal (plist-get a :parent) '(:kind "emacs" :port 4242)))
       (should-not (plist-get a :read_only)))
     (should-not (plist-get (car helpers) :status)))
   (should-not (my/agent-helpers-list "running"))))

;;; The message

(ert-deftest my/agent-helpers-message ()
  (my/test-with-helpers
   (let ((helper (list :id "aa1111" :agent "pi" :status 0
                       :task "say \"hi\" <now>\n& go")))
     (should (equal (my/agent-helpers-message helper "  found 2 TODOs\n" "noise")
                    (concat "<agent from=\"pi #aa1111\" task=\"say &quot;hi&quot; &lt;now&gt; &amp; go\" exit=\"0\">\n"
                            "found 2 TODOs\n</agent>"))))))

(ert-deftest my/agent-helpers-message-cut ()
  (my/test-with-helpers
   (let* ((my/agent-helpers-max-chars 10)
          (text (my/agent-helpers-message
                 (list :id "aa1111" :agent "pi" :status 0 :task "t")
                 (make-string 50 ?x) nil)))
     (should (string-match-p "\nxxxxxxxxxx\n\\[Cut at 10 characters: the whole report is in .*/delivered/aa1111/out\\]\n</agent>\\'"
                             text)))))

(ert-deftest my/agent-helpers-message-failed ()
  (let ((text (my/agent-helpers-message
               (list :id "aa1111" :agent "claude" :status 1 :task "t")
               "" "boom: no model\n")))
    (should (string-match-p "exit=\"1\"" text))
    (should (string-match-p "It failed; the end of its errors:\\]\nboom: no model\n</agent>" text))))

(ert-deftest my/agent-helpers-message-empty ()
  "pi prints nothing when its last turn has no text, out of context say."
  (let ((text (my/agent-helpers-message
               (list :id "aa1111" :agent "pi-local" :status 0 :task "t")
               "\n" "")))
    (should (string-match-p "exit=\"0\">\n\\[No report: the helper printed nothing\\. Its session in pi or Claude may say why\\.\\]\n</agent>\\'"
                            text))))

;;; Its agent

(ert-deftest my/agent-helpers-parent-in-emacs ()
  (let ((helper (list :id "aa1111" :parent '(:kind "emacs" :port 4242))))
    (my/test-with-ide-buffer "idle"
      (should (equal (my/agent-helpers--parent helper) (cons 'ready buffer)))
      ;; You're typing to it
      (with-current-buffer buffer
        (setq-local ghostel--last-send-time (current-time)))
      (should (eq (car (my/agent-helpers--parent helper)) 'busy)))
    (dolist (state '("working" "waiting: permission" "waiting"))
      (my/test-with-ide-buffer state
        (should (eq (car (my/agent-helpers--parent helper)) 'busy))))
    (my/test-with-ide-buffer "done"
      (should (eq (car (my/agent-helpers--parent
                        (list :parent '(:kind "emacs" :port 9999))))
                  'gone))
      (kill-buffer buffer)
      (should (eq (car (my/agent-helpers--parent helper)) 'gone)))))

(ert-deftest my/agent-helpers-target-in-a-buffer ()
  "Any agent in a ghostel buffer of its own, by the buffer: what reviews
are sent to (lisp/agent-review.el)."
  (my/test-with-ide-buffer "idle"
    (let ((target (list :kind "buffer" :buffer buffer)))
      (should (equal (my/agent-helpers-target-state target) (cons 'ready buffer)))
      (with-current-buffer buffer
        (setq-local ghostel--last-send-time (current-time)))
      (should (eq (car (my/agent-helpers-target-state target)) 'busy))
      (kill-buffer buffer)
      (should (eq (car (my/agent-helpers-target-state target)) 'gone))))
  (should-error (my/agent-helpers-target-state '(:kind "carrier-pigeon"))))

(ert-deftest my/agent-helpers-draft-after ()
  "What the last command leaves in the agent's input."
  (pcase-dolist (`(,draft ,command ,event ,state ,after)
                 '((nil ghostel--self-insert ?a "idle" t)
                   (nil ghostel--self-insert ?a "working" t)
                   (nil ghostel-yank ?\C-y "done" t)
                   (nil ghostel-paste nil "idle" t)
                   ;; An answer to its question, taken without a return
                   (nil ghostel--self-insert ?1 "waiting: permission" nil)
                   (t ghostel--self-insert ?1 "waiting" t)
                   ;; Sent, or cleared
                   (t ghostel--send-event ?\r "idle" nil)
                   (t ghostel--send-event return "idle" nil)
                   (t ghostel-send-C-c ?\C-c "idle" nil)
                   ;; A new line in it, moving in it, looking elsewhere
                   (t ghostel--send-event S-return "idle" t)
                   (t ghostel--send-event left "idle" t)
                   (nil ghostel--send-event left "idle" nil)
                   (t other-window ?o "idle" t)))
    (should (eq (my/agent-helpers--draft-after draft command event state) after))))

(ert-deftest my/agent-helpers-waits-for-what-you-typed ()
  "Minutes later too, until you send it; and it says so once."
  (my/test-with-helpers
   (my/test-helper "done" "aa1111" :out "found 2\n" :status "0\n")
   (my/test-with-ide-buffer "idle"
     (let (pasted said)
       (cl-letf (((symbol-function 'my/agent-helpers--paste)
                  (lambda (&rest args) (push args pasted)))
                 ((symbol-function 'message)
                  (lambda (format &rest args) (push (apply #'format format args) said))))
         (with-current-buffer buffer
           (setq-local ghostel--last-send-time (time-subtract nil 600))
           (let ((this-command 'ghostel--self-insert) (last-command-event ?a))
             (my/agent-helpers--note-draft)))
         (dotimes (_ 2)
           (my/agent-helpers-deliver)
           (cancel-timer my/agent-helpers--timer)
           (setq my/agent-helpers--timer nil))
         (should-not pasted)
         (should (= (length said) 1))
         (should (string-match-p "config :: claude-ide" (car said)))
         (with-current-buffer buffer
           (let ((this-command 'ghostel--send-event) (last-command-event ?\r))
             (my/agent-helpers--note-draft)))
         (my/agent-helpers-deliver)
         (should (= (length pasted) 1)))))))

(ert-deftest my/agent-helpers-says-nothing-while-you-type ()
  "What you typed is on its way: you hear of the message only if you stop."
  (my/test-with-helpers
   (my/test-with-ide-buffer "idle"
     (let (said)
       (cl-letf (((symbol-function 'message)
                  (lambda (format &rest args) (push (apply #'format format args) said))))
         (with-current-buffer buffer
           (setq-local my/agent-helpers--draft t)
           (setq-local ghostel--last-send-time (current-time)))
         (my/agent-helpers-tell-draft buffer)
         (should-not said)
         (with-current-buffer buffer
           (setq-local ghostel--last-send-time
                       (time-subtract nil (1+ my/agent-helpers-typing-seconds))))
         (my/agent-helpers-tell-draft buffer)
         (should (= (length said) 1))
         ;; Nothing typed, or no terminal: nothing to say
         (with-current-buffer buffer
           (setq-local my/agent-helpers--draft nil))
         (my/agent-helpers-tell-draft buffer)
         (my/agent-helpers-tell-draft nil)
         (should (= (length said) 1)))))))

(defmacro my/test-with-terminal (name app &rest body)
  "Run BODY with `buffer', terminal NAME where APP reports, nil for none."
  (declare (indent 2))
  `(let ((buffer (generate-new-buffer ,name)))
     (unwind-protect
         (progn
           (with-current-buffer buffer
             (setq-local ghostel-program-status
                         (and ,app (list (cons "" (list :state 'idle :app ,app))))))
           ,@body)
       (kill-buffer buffer))))

(ert-deftest my/agent-helpers-parent-in-a-terminal ()
  "pi or Codex in a terminal, by its buffer's name: there while the agent
reports in it, gone once it quits and leaves a shell."
  (my/test-with-terminal "proj :: pi" "pi"
    (let ((helper (list :id "aa1111" :parent '(:kind "buffer" :buffer "proj :: pi"))))
      (should (equal (my/agent-helpers--parent helper) (cons 'ready buffer)))
      (with-current-buffer buffer
        (setq-local ghostel-program-status (list (cons "" (list :state 'working :app "pi")))))
      (should (eq (car (my/agent-helpers--parent helper)) 'busy))
      ;; pi quit: its status was cleared, the shell is left
      (with-current-buffer buffer
        (setq-local ghostel-program-status nil))
      (should (equal (my/agent-helpers--parent helper) '(gone)))
      (kill-buffer buffer)
      (should (equal (my/agent-helpers--parent helper) '(gone))))))

(ert-deftest my/agent-helpers-run-starts-the-helper ()
  "Emacs runs SCRIPT run ID, its output in the helper's buffer."
  ;; It waits for its input to end, so it can't be gone before it's checked
  (let ((script (make-temp-file "agent-helper" nil ".sh"
                                "#!/bin/sh\necho \"$1 $2\"\ncat >/dev/null\n")))
    (unwind-protect
        (progn
          (set-file-modes script #o755)
          (should (equal (my/agent-helpers-run "aa1111" script) "aa1111"))
          (let ((process (get-process "agent-helper-aa1111")))
            (should (my/agent-helpers--live-p '(:id "aa1111")))
            (process-send-eof process)
            (while (process-live-p process)
              (accept-process-output process 1))
            ;; Reaped before its last output was read, it can be: read it
            (while (accept-process-output process 0.1))
            (with-current-buffer "*agent-helper #aa1111*"
              (should (string-prefix-p "run aa1111\n" (buffer-string))))
            (should-not (my/agent-helpers--live-p '(:id "aa1111")))))
      (when (get-buffer "*agent-helper #aa1111*")
        (kill-buffer "*agent-helper #aa1111*"))
      (delete-file script))))

;;; Helpers you start yourself

(defconst my/test-for-you "{\"kind\":\"you\"}")

(ert-deftest my/agent-helpers-start-for-you ()
  "C-c o h: agent-helper records the helper as yours, and Emacs runs it."
  (my/test-with-helpers
   (let ((process-environment (cons (concat "AGENT_HELPERS_DIR=" my/agent-helpers-dir)
                                    process-environment))
         (ran nil))
     (cl-letf (((symbol-function 'my/agent-helpers-run)
                (lambda (id script) (push (list id script) ran) id)))
       (let* ((id (my/agent-helpers-start "pi-local" "survey the tests" t
                                          temporary-file-directory))
              (helper (car (my/agent-helpers-list "running"))))
         (should (equal ran (list (list id my/agent-helpers-script))))
         (should (equal (plist-get helper :id) id))
         (should (equal (plist-get helper :parent) '(:kind "you")))
         (should (equal (plist-get helper :task) "survey the tests"))
         (should (eq (plist-get helper :read_only) t))
         (should (equal (file-truename (file-name-as-directory (plist-get helper :cwd)))
                        (file-truename temporary-file-directory)))))
       ;; agent-helper's refusal reaches you
       (should-error (my/agent-helpers-start "gpt" "task" nil temporary-file-directory)
                     :type 'user-error))))

(ert-deftest my/agent-helpers-your-report-stays-and-tells-once ()
  "Nothing to paste it into: it stays in done/, and a popup says so once."
  (my/test-with-helpers
   (my/test-helper "done" "aa1111" :out "found 2\n" :status "0\n" :parent my/test-for-you)
   (let (said pasted)
     (cl-letf (((symbol-function 'alert) (lambda (message &rest _) (push message said)))
               ((symbol-function 'my/agent-helpers--paste)
                (lambda (&rest args) (push args pasted))))
       (my/agent-helpers-deliver)
       (my/agent-helpers-deliver)
       (should-not pasted)
       (should (equal said '("pi-local #aa1111 finished: RET on its row in C-c o a opens the report")))
       (should (= (length (my/agent-helpers-list "done")) 1))))))

(ert-deftest my/agent-helpers-your-row ()
  (my/test-with-helpers
   (my/test-helper "done" "aa1111" :status "0\n" :parent my/test-for-you :task "survey")
   (let ((row (car (my/agent-helpers--rows))))
     (should (equal (plist-get row :state) "done"))
     (should (equal (plist-get row :task) "survey  (for you)")))))

(ert-deftest my/agent-helpers-reading-your-report-marks-it-read ()
  (my/test-with-helpers
   (my/test-helper "done" "aa1111" :out "found 2\n" :status "0\n" :parent my/test-for-you)
   (let ((helper (car (my/agent-helpers-list "done"))))
     (save-window-excursion
       (my/agent-helpers-visit helper)
       (unwind-protect
           (progn
             (should (equal (buffer-string) "found 2\n"))
             (should-not (my/agent-helpers-list "done"))
             (should (file-exists-p (expand-file-name "delivered/aa1111/out"
                                                      my/agent-helpers-dir))))
         (kill-buffer))))))

;;; Delivering

(ert-deftest my/agent-helpers-deliver ()
  (my/test-with-helpers
   (my/test-helper "done" "aa1111" :out "found 2\n" :status "0\n")
   (let (pasted)
     (cl-letf (((symbol-function 'my/agent-helpers--paste)
                (lambda (helper buffer text) (push (list helper buffer text) pasted))))
       ;; Busy: it waits, and a retry is scheduled
       (my/test-with-ide-buffer "working"
         (my/agent-helpers-deliver)
         (should-not pasted)
         (should (timerp my/agent-helpers--timer))
         (should (my/agent-helpers-list "done")))
       (cancel-timer my/agent-helpers--timer)
       (setq my/agent-helpers--timer nil)
       ;; Ready: pasted into its buffer, then moved to delivered/
       (my/test-with-ide-buffer "idle"
         (my/agent-helpers-deliver)
         (should (= (length pasted) 1))
         (pcase-let ((`(,helper ,to ,text) (car pasted)))
           (should (equal (plist-get helper :id) "aa1111"))
           (should (eq to buffer))
           (should (string-match-p "\\`<agent from=\"pi-local #aa1111\".*\nfound 2\n</agent>\\'" text))))
       (should-not (my/agent-helpers-list "done"))
       (should (file-exists-p (expand-file-name "delivered/aa1111/out"
                                                my/agent-helpers-dir)))
       (should-not my/agent-helpers--timer)))))

(ert-deftest my/agent-helpers-deliver-one-per-agent ()
  "Two reports for one agent go one at a time: sent together, the second
would land in the input before the first's return."
  (my/test-with-helpers
   (my/test-helper "done" "aa1111" :out "first\n" :status "0\n" :started 1)
   (my/test-helper "done" "bb2222" :out "second\n" :status "0\n" :started 2)
   (let (pasted)
     (cl-letf (((symbol-function 'my/agent-helpers--paste)
                (lambda (helper _buffer _text) (push (plist-get helper :id) pasted))))
       (my/test-with-ide-buffer "idle"
         (my/agent-helpers-deliver)
         (should (equal pasted '("aa1111")))
         ;; The other waits for the next try
         (should (timerp my/agent-helpers--timer))
         (cancel-timer my/agent-helpers--timer)
         (setq my/agent-helpers--timer nil)
         (my/agent-helpers-deliver)
         (should (equal pasted '("bb2222" "aa1111"))))))))

(ert-deftest my/agent-helpers-deliver-gone ()
  (my/test-with-helpers
   (my/test-helper "done" "aa1111" :out "found 2\n" :status "0\n")
   (let ((messages nil))
     (cl-letf (((symbol-function 'message)
                (lambda (format &rest args) (push (apply #'format format args) messages)))
               ((symbol-function 'my/agent-helpers--paste)
                (lambda (&rest _) (error "Must not paste"))))
       (my/agent-helpers-deliver)
       (my/agent-helpers-deliver)
       ;; Told once, kept, and no retry: a gone agent doesn't come back
       (should (= (length messages) 1))
       (should (string-match-p "its agent is gone" (car messages)))
       (should (equal my/agent-helpers--gone '("aa1111")))
       (should (my/agent-helpers-list "done"))
       (should-not my/agent-helpers--timer)))))

;;; Its session

(ert-deftest my/agent-helpers-session-of-each-agent ()
  "Codex says it as it starts, before the task, which may say another;
agent-helper chose Claude's; pi's isn't known."
  (my/test-with-helpers
   (my/test-helper "running" "aa1111" :agent "codex" :started 1
                   :err "OpenAI Codex\n--------\nsession id: 01a2-c3\n--------\nuser\nsession id: 99\n")
   (my/test-helper "running" "bb2222" :agent "claude" :started 2 :session "77-ab")
   (my/test-helper "running" "cc3333" :agent "pi" :started 3)
   (my/test-helper "running" "dd4444" :agent "codex" :started 4 :err "OpenAI Codex\n")
   (should (equal (mapcar #'my/agent-helpers-session (my/agent-helpers-list "running"))
                  '("01a2-c3" "77-ab" nil nil)))))

(ert-deftest my/agent-helpers-row-gives-its-session ()
  (my/test-with-helpers
   (my/test-helper "done" "aa1111" :agent "codex" :status "0\n" :err "session id: 01a2\n")
   (should (equal (funcall (plist-get (car (my/agent-helpers--rows)) :session))
                  "01a2"))))

;;; In the agents list

(ert-deftest my/agent-helpers-rows ()
  (my/test-with-helpers
   (let ((cwd (file-name-as-directory (make-temp-file "myproj" t))))
     ;; A repository of its own: a stray /tmp/.git (Codex's sandbox makes
     ;; one) would otherwise make /tmp its project
     (make-directory (expand-file-name ".git" cwd))
     (my/test-helper "running" "aa1111" :cwd cwd :started 2000)
     (my/test-helper "running" "dd4444" :cwd cwd :started 3000)
     (my/test-helper "done" "bb2222" :cwd cwd :status "0\n"
                     :parent "{\"kind\":\"buffer\",\"buffer\":\"other :: pi\"}")
     (my/test-helper "done" "cc3333" :cwd cwd :status "0\n")
     (setq my/agent-helpers--gone '("cc3333"))
     (my/test-with-ide-buffer "idle"
       (let ((rows (cl-letf (((symbol-function 'my/agent-helpers--live-p)
                              ;; dd4444 stopped with Emacs
                              (lambda (helper) (equal (plist-get helper :id) "aa1111"))))
                     (my/agent-helpers--rows))))
         (should (equal (mapcar (lambda (row) (plist-get row :state)) rows)
                        '("working" "error" "done" "undelivered")))
         (should (cl-every (lambda (row) (plist-get row :helper)) rows))
         (let ((running (car rows)))
           (should (equal (plist-get running :id) '(helper "aa1111")))
           (should (equal (plist-get running :agent) "pi-local #aa1111"))
           ;; Its agent's project and name, from its buffer
           (should (equal (plist-get running :workspace) "config"))
           (should (equal (plist-get running :task) "list the TODOs  (for claude-ide)"))
           (should (= (plist-get running :since) 2000)))
         ;; Its agent's terminal is gone: the helper's directory says
         (let ((done (nth 2 rows)))
           (should (equal (plist-get done :workspace)
                          (file-name-nondirectory (directory-file-name cwd))))
           (should (string-suffix-p "(for other :: pi)" (plist-get done :task)))
           (should (> (plist-get done :since) 2000)))))
     (delete-directory cwd t))))

(ert-deftest my/agent-helpers-dismiss ()
  (my/test-with-helpers
   (my/test-helper "done" "aa1111" :status "0\n")
   (my/test-helper "running" "bb2222")
   (setq my/agent-helpers--gone '("aa1111"))
   (cl-letf (((symbol-function 'y-or-n-p) (lambda (_) t)))
     ;; Still running
     (cl-letf (((symbol-function 'my/agent-helpers--live-p) (lambda (_) t)))
       (should-error (my/agent-helpers-dismiss (car (my/agent-helpers-list "running")))
                     :type 'user-error))
     (my/agent-helpers-dismiss (car (my/agent-helpers-list "done")))
     ;; Stopped with Emacs: it can go too
     (my/agent-helpers-dismiss (car (my/agent-helpers-list "running"))))
   (should-not (my/agent-helpers-list "done"))
   (should-not (my/agent-helpers-list "running"))
   (should-not my/agent-helpers--gone)
   (should (file-directory-p (expand-file-name "delivered/aa1111" my/agent-helpers-dir)))
   (should (file-directory-p (expand-file-name "delivered/bb2222" my/agent-helpers-dir)))))

(ert-deftest my/agent-helpers-registers-rows ()
  (should (memq #'my/agent-helpers--rows my/agents-row-functions)))

(ert-deftest my/agent-helpers-end-with-workspace ()
  "Its workspace killed, a helper stops, the agent under it too, and goes;
another project's runs on."
  (my/test-with-helpers
   (let* ((root (make-temp-file "projects" t))
          (a (expand-file-name "proj-a" root))
          (b (expand-file-name "proj-b" root))
          (script (make-temp-file "agent-helper" nil ".sh" "#!/bin/sh\nsleep 30\n")))
     (unwind-protect
         (progn
           ;; Repositories, as in `my/agent-helpers-rows'
           (dolist (dir (list a b))
             (make-directory (expand-file-name ".git" dir) t))
           (set-file-modes script #o755)
           (my/test-helper "running" "aa1111" :cwd a)
           (my/test-helper "running" "bb2222" :cwd b)
           ;; One stopped with an earlier Emacs, in the same project
           (my/test-helper "running" "cc3333" :cwd a)
           (my/agent-helpers-run "aa1111" script)
           (my/agent-helpers-run "bb2222" script)
           (cl-letf (((symbol-function 'persp-name) (lambda (_) "proj-a")))
             (my/agent-helpers-end-with-workspace 'a-persp))
           (should-not (my/agent-helpers--live-p '(:id "aa1111")))
           (should-not (get-buffer "*agent-helper #aa1111*"))
           (should (my/agent-helpers--live-p '(:id "bb2222")))
           (should (equal (mapcar (lambda (h) (plist-get h :id))
                                  (my/agent-helpers-list "running"))
                          '("bb2222")))
           (should (file-directory-p (expand-file-name "delivered/aa1111" my/agent-helpers-dir)))
           (should (file-directory-p (expand-file-name "delivered/cc3333" my/agent-helpers-dir))))
       (dolist (id '("aa1111" "bb2222"))
         (when-let* ((process (get-process (format "agent-helper-%s" id))))
           (delete-process process))
         (when (get-buffer (format "*agent-helper #%s*" id))
           (kill-buffer (format "*agent-helper #%s*" id))))
       (delete-file script)
       (delete-directory root t)))))

(ert-deftest my/agent-helpers-end-with-workspace-on-kill ()
  "Hooked into workspace kills once persp-mode is there."
  (defvar persp-before-kill-functions nil)
  (provide 'persp-mode)
  (should (memq #'my/agent-helpers-end-with-workspace persp-before-kill-functions)))

;;; agent-helpers-test.el ends here
