;;; agent-helpers-test.el --- tests for doom/lisp/agent-helpers.el -*- lexical-binding: t; -*-

;; Run (no Doom, no daemon, no ghostel, zellij or agents):
;;   emacs -Q --batch -l doom/test/agent-helpers-test.el -f ert-run-tests-batch-and-exit
;; Helpers are directories made here, as agents/agent-helper leaves them
;; (its own tests: agents/test/agent-helper-test.sh); pasting and zellij
;; are stubbed.  The real paths are checked live (README, "Helpers that report back").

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
(defvar-local my/zellij-session nil)
;; claude-code-ide's session, reduced to its port
(defvar claude-code-ide--session nil)
(cl-defstruct (my/test-session (:constructor my/test-session-make)) port)
(defalias 'claude-code-ide-mcp-session-port #'my/test-session-port)

(load (expand-file-name "../lisp/agents.el" my/test-dir) nil t)
(load (expand-file-name "../lisp/agent-helpers.el" my/test-dir) nil t)

(defun my/test-helper (state id &rest fields)
  "Make helper ID in STATE's directory; return its directory.
FIELDS: :parent (a JSON string), :task, :out, :err, :status, :cwd,
:started; the meta.json only when :meta isn't `none'."
  (let ((dir (expand-file-name id (expand-file-name state my/agent-helpers-dir))))
    (make-directory dir t)
    (unless (eq (plist-get fields :meta) 'none)
      (with-temp-file (expand-file-name "meta.json" dir)
        (insert (format "{\"id\":%S,\"agent\":\"pi-local\",\"task\":%S,\"read_only\":false,\"cwd\":%S,\"started\":%s,\"parent\":%s}"
                        id (or (plist-get fields :task) "list the TODOs")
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
    (should (string-match-p "exit=\"0\">\n\\[No report: the helper printed nothing.*zellij attach agent-helpers.*\\]\n</agent>\\'"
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

(ert-deftest my/agent-helpers-zellij-pane ()
  (cl-letf (((symbol-function 'my/agent-helpers--zellij)
             (lambda (&rest _)
               "[{\"id\":7,\"is_plugin\":true,\"exited\":false},
                 {\"id\":3,\"is_plugin\":false,\"exited\":true},
                 {\"id\":7,\"is_plugin\":false,\"exited\":false,\"title\":\"pi\"}]")))
    (should (equal (plist-get (my/agent-helpers--zellij-pane "s" "7") :title) "pi"))
    (should-not (my/agent-helpers--zellij-pane "s" "3")))
  ;; A session that is gone
  (cl-letf (((symbol-function 'my/agent-helpers--zellij)
             (lambda (&rest _) (error "zellij failed"))))
    (should-not (my/agent-helpers--zellij-pane "s" "7"))))

(ert-deftest my/agent-helpers-parent-in-zellij ()
  (let ((helper (list :id "aa1111"
                      :parent '(:kind "zellij" :session "s" :pane "7")))
        pane)
    (cl-letf (((symbol-function 'my/agent-helpers--zellij-pane)
               (lambda (session id)
                 (should (equal (list session id) '("s" "7")))
                 pane)))
      (should (equal (my/agent-helpers--parent helper) '(gone)))
      (setq pane '(:id 7))
      (should (equal (my/agent-helpers--parent helper) '(ready)))
      (setq pane '(:id 7 :attention (:status "Working")))
      (should (equal (my/agent-helpers--parent helper) '(busy)))
      (setq pane '(:id 7 :attention (:status "NeedsYou")))
      (should (equal (my/agent-helpers--parent helper) '(busy))))))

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

;;; In the agents list

(ert-deftest my/agent-helpers-rows ()
  (my/test-with-helpers
   (let ((cwd (file-name-as-directory (make-temp-file "myproj" t))))
     (my/test-helper "running" "aa1111" :cwd cwd :started 2000)
     (my/test-helper "done" "bb2222" :cwd cwd :status "0\n"
                     :parent "{\"kind\":\"zellij\",\"session\":\"emacs-x\",\"pane\":\"3\"}")
     (my/test-helper "done" "cc3333" :cwd cwd :status "0\n")
     (setq my/agent-helpers--gone '("cc3333"))
     (my/test-with-ide-buffer "idle"
       (let ((rows (my/agent-helpers--rows)))
         (should (equal (mapcar (lambda (row) (plist-get row :state)) rows)
                        '("working" "done" "undelivered")))
         (should (cl-every (lambda (row) (plist-get row :helper)) rows))
         (let ((running (car rows)))
           (should (equal (plist-get running :id) '(helper "aa1111")))
           (should (equal (plist-get running :agent) "pi-local #aa1111"))
           ;; Its agent's project and name, from its buffer
           (should (equal (plist-get running :workspace) "config"))
           (should (equal (plist-get running :task) "list the TODOs  (for claude-ide)"))
           (should (= (plist-get running :since) 2000)))
         ;; No buffer for the agent in zellij: the helper's directory says
         (let ((done (cadr rows)))
           (should (equal (plist-get done :workspace)
                          (file-name-nondirectory (directory-file-name cwd))))
           (should (string-suffix-p "(for emacs-x)" (plist-get done :task)))
           (should (> (plist-get done :since) 2000)))))
     (delete-directory cwd t))))

(ert-deftest my/agent-helpers-dismiss ()
  (my/test-with-helpers
   (my/test-helper "done" "aa1111" :status "0\n")
   (my/test-helper "running" "bb2222")
   (setq my/agent-helpers--gone '("aa1111"))
   (cl-letf (((symbol-function 'y-or-n-p) (lambda (_) t)))
     (should-error (my/agent-helpers-dismiss (car (my/agent-helpers-list "running")))
                   :type 'user-error)
     (my/agent-helpers-dismiss (car (my/agent-helpers-list "done"))))
   (should-not (my/agent-helpers-list "done"))
   (should-not my/agent-helpers--gone)
   (should (file-directory-p (expand-file-name "delivered/aa1111" my/agent-helpers-dir)))))

(ert-deftest my/agent-helpers-registers-rows ()
  (should (memq #'my/agent-helpers--rows my/agents-row-functions)))

;;; agent-helpers-test.el ends here
