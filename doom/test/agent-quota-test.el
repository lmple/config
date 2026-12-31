;;; agent-quota-test.el --- tests for doom/lisp/agent-quota.el -*- lexical-binding: t; -*-

;; Run (no Doom, no daemon):
;;   emacs -Q --batch -l doom/test/agent-quota-test.el -f ert-run-tests-batch-and-exit

(require 'ert)
(require 'cl-lib)

(defconst my/test-dir (file-name-directory (or load-file-name buffer-file-name)))
(load (expand-file-name "../lisp/agent-quota.el" my/test-dir) nil t)

(defmacro my/quota-test-with-dir (var &rest body)
  "Run BODY with VAR bound to a new directory, deleted after."
  (declare (indent 1))
  `(let ((,var (make-temp-file "agent-quota-test" t)))
     (unwind-protect (progn ,@body)
       (delete-directory ,var t))))

(defun my/quota-test-write (file text)
  (make-directory (file-name-directory file) t)
  (with-temp-file file (insert text)))

(defun my/quota-test-codex-line (used-5h used-7d &optional limit-id)
  (format "{\"timestamp\":\"2026-12-20T22:00:00Z\",\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"info\":null,\"rate_limits\":{\"limit_id\":\"%s\",\"primary\":{\"used_percent\":%s,\"window_minutes\":300,\"resets_at\":1797810097},\"secondary\":{\"used_percent\":%s,\"window_minutes\":10080,\"resets_at\":1798396897},\"plan_type\":\"plus\"}}}\n"
          (or limit-id "codex") used-5h used-7d))

(defconst my/quota-test-null-line
  "{\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"rate_limits\":null}}\n")

;;; Reading

(ert-deftest my/agent-quota-claude-reads-the-status-line-file ()
  (my/quota-test-with-dir dir
    (let ((file (expand-file-name "claude.json" dir)))
      (my/quota-test-write
       file "{\"updated\":1797800000,\"five_hour\":{\"used_percentage\":34.4,\"resets_at\":1797810097},\"seven_day\":{\"used_percentage\":12,\"resets_at\":1798396897}}")
      (should (equal (my/agent-quota-claude file)
                     '((:name "5h" :used 34.4 :resets 1797810097)
                       (:name "7d" :used 12 :resets 1798396897)))))))

(ert-deftest my/agent-quota-claude-without-a-file ()
  (my/quota-test-with-dir dir
    (should-not (my/agent-quota-claude (expand-file-name "claude.json" dir)))))

(ert-deftest my/agent-quota-codex-takes-the-latest-codex-limits ()
  "The newest session's last line with Codex's limits, past lines without
any and lines of another limit."
  (my/quota-test-with-dir dir
    (let ((old (expand-file-name "2026/12/19/rollout-a.jsonl" dir))
          (new (expand-file-name "2026/12/20/rollout-b.jsonl" dir)))
      (my/quota-test-write old (my/quota-test-codex-line 90 50))
      (my/quota-test-write new (concat (my/quota-test-codex-line 20 10)
                                       (my/quota-test-codex-line 77 12)
                                       my/quota-test-null-line
                                       (my/quota-test-codex-line 1 1 "premium")))
      (set-file-times old (time-subtract nil 600))
      (should (equal (my/agent-quota-codex dir)
                     '((:name "5h" :used 77 :resets 1797810097)
                       (:name "7d" :used 12 :resets 1798396897)))))))

(ert-deftest my/agent-quota-codex-falls-back-to-an-older-session ()
  "A session that hasn't spoken to the model yet has no limits: the one
before it has."
  (my/quota-test-with-dir dir
    (let ((old (expand-file-name "2026/12/20/rollout-a.jsonl" dir))
          (new (expand-file-name "2026/12/20/rollout-b.jsonl" dir)))
      (my/quota-test-write old (my/quota-test-codex-line 40 30))
      (my/quota-test-write new my/quota-test-null-line)
      (set-file-times old (time-subtract nil 600))
      (should (equal (mapcar (lambda (w) (plist-get w :used)) (my/agent-quota-codex dir))
                     '(40 30))))))

(ert-deftest my/agent-quota-codex-reads-only-the-end-of-a-long-session ()
  (my/quota-test-with-dir dir
    (let ((file (expand-file-name "2026/12/20/rollout-a.jsonl" dir))
          (my/agent-quota-codex-tail-bytes 1000))
      (my/quota-test-write file (concat (my/quota-test-codex-line 40 30)
                                        (make-string 2000 ?x) "\n"
                                        (my/quota-test-codex-line 60 30)))
      (should (equal (plist-get (car (my/agent-quota-codex dir)) :used) 60)))))

(ert-deftest my/agent-quota-codex-without-sessions ()
  (my/quota-test-with-dir dir
    (should-not (my/agent-quota-codex dir))
    (should-not (my/agent-quota-codex (expand-file-name "none" dir)))))

(ert-deftest my/agent-quota-window-names ()
  (should (equal (my/agent-quota--window-name 300) "5h"))
  (should (equal (my/agent-quota--window-name 10080) "7d"))
  (should (equal (my/agent-quota--window-name 90) "90m")))

;;; Showing

(defconst my/quota-test-agents
  '((:name "Claude" :short "C"
     :windows ((:name "5h" :used 34.4 :resets 2000) (:name "7d" :used 12 :resets 9000)))
    (:name "Codex" :short "X"
     :windows ((:name "5h" :used 96 :resets 500) (:name "7d" :used 85 :resets 9000)))))

(ert-deftest my/agent-quota-a-window-past-its-reset-is-empty ()
  (should (= (my/agent-quota-effective '(:name "5h" :used 96 :resets 500) 400) 96))
  (should (= (my/agent-quota-effective '(:name "5h" :used 96 :resets 500) 500) 0)))

(ert-deftest my/agent-quota-line-per-agent ()
  "Names padded, so the windows line up."
  (should (equal (substring-no-properties (my/agent-quota-lines my/quota-test-agents 1000))
                 (format "Claude 5h 34%% ↻%s · 7d 12%%\nCodex  5h 0%% · 7d 85%%"
                         (format-time-string "%H:%M" 2000))))
  (should-not (my/agent-quota-lines nil 1000)))

(ert-deftest my/agent-quota-compact-shows-the-worst-window ()
  (let ((s (my/agent-quota-compact my/quota-test-agents 400)))
    (should (equal (substring-no-properties s) "C 34% X 96%"))
    (should-not (get-text-property 0 'face s))
    (should (eq (get-text-property (1- (length s)) 'face s) 'my/agent-quota-full)))
  (should (eq (get-text-property 10 'face (my/agent-quota-compact my/quota-test-agents 1000))
              'my/agent-quota-high))
  (should-not (my/agent-quota-compact nil 1000)))

(ert-deftest my/agent-quota-in-the-mode-line ()
  "Escaped for the mode line's own % sequences.  A batch Emacs draws no
mode line, so this reads what its :eval gives."
  (should (memq 'my/agent-quota--mode-line global-mode-string))
  (should (eq (car my/agent-quota--mode-line) :eval))
  (let ((my/agent-quota--agents my/quota-test-agents))
    (should (string-match-p "\\` C [0-9]+%% X [0-9]+%% \\'"
                            (eval (cadr my/agent-quota--mode-line) t))))
  (let ((my/agent-quota--agents nil))
    (should-not (eval (cadr my/agent-quota--mode-line) t))))

;;; Alerts

(ert-deftest my/agent-quota-alerts-once-per-crossing ()
  (let ((my/agent-quota--alerted nil)
        (said nil))
    (cl-letf (((symbol-function 'alert)
               (lambda (message &rest _) (push message said))))
      (my/agent-quota--check my/quota-test-agents 400)
      (should (equal said '("Codex has used 96% of its 5h window")))
      (my/agent-quota--check my/quota-test-agents 450)
      (should (= (length said) 1))
      ;; Reset, then crossed again
      (my/agent-quota--check my/quota-test-agents 600)
      (my/agent-quota--check my/quota-test-agents 400)
      (should (= (length said) 2)))))

(ert-deftest my/agent-quota-heads-the-agents-list ()
  (let ((my/agent-quota--agents my/quota-test-agents))
    (should (memq #'my/agent-quota--header my/agents-header-functions))
    (should (string-prefix-p "Claude 5h" (my/agent-quota--header 1000)))))

(ert-deftest my/agent-quota-alerts-once-even-when-reentered ()
  "Sending a popup waits on D-Bus, which runs timers: the refresh's own
included.  A check run then must not announce the same window again."
  (let ((my/agent-quota--alerted nil)
        (said nil))
    (cl-letf (((symbol-function 'alert)
               (lambda (message &rest _)
                 (push message said)
                 (my/agent-quota--check my/quota-test-agents 400))))
      (my/agent-quota--check my/quota-test-agents 400)
      (should (= (length said) 1)))))

(ert-deftest my/agent-quota-alert-goes-away-by-itself ()
  "Not critical: mako keeps those until clicked."
  (let ((my/agent-quota--alerted nil)
        (severity nil))
    (cl-letf (((symbol-function 'alert)
               (lambda (_message &rest args) (setq severity (plist-get args :severity)))))
      (my/agent-quota--check my/quota-test-agents 400)
      (should (memq severity '(moderate normal))))))

;;; agent-quota-test.el ends here
