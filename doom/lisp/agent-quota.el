;;; lisp/agent-quota.el -*- lexical-binding: t; -*-

;; How much of each plan's usage windows the agents have spent, in the
;; agents list (C-c o a) and, compact, in the mode line: Claude's from
;; agents/statusline.sh, which keeps the latest any session gets from Claude
;; Code, and Codex's from its session files, whose token counts carry them.
;; A window whose reset time has passed counts as empty, however old what
;; was read; crossing `my/agent-quota-alert-percent' gives one popup.

(require 'json)
(require 'seq)
(declare-function alert "alert")

(defvar my/agent-quota-dir
  (expand-file-name "agent-quota" (or (getenv "XDG_STATE_HOME") "~/.local/state"))
  "Where agents/statusline.sh keeps Claude's usage.")

(defvar my/agent-quota-codex-dir (expand-file-name "~/.codex/sessions")
  "Codex's session files, one directory per day.")

(defvar my/agent-quota-codex-tail-bytes (* 512 1024)
  "How much of a Codex session's end is read for its latest limits: a long
session's file runs to megabytes.")

(defvar my/agent-quota-refresh-seconds 30)

(defvar my/agent-quota-alert-percent 90)

(defface my/agent-quota-high '((t :inherit warning))
  "A window more than 80% spent."
  :group 'my/agents)

(defface my/agent-quota-full '((t :inherit error :weight bold))
  "A window more than 95% spent."
  :group 'my/agents)

(defvar my/agent-quota--agents nil
  "The last read: a list of (:name :short :windows), each window a plist
(:name :used :resets), :resets in epoch seconds.")

(defvar my/agent-quota--alerted nil
  "The \"AGENT WINDOW\" keys above the alert threshold, already announced.")

(defvar my/agent-quota--timer nil)

;;; Reading

(defun my/agent-quota--window-name (minutes)
  (cond ((zerop (% minutes 1440)) (format "%dd" (/ minutes 1440)))
        ((zerop (% minutes 60)) (format "%dh" (/ minutes 60)))
        (t (format "%dm" minutes))))

(defun my/agent-quota-claude (file)
  "Claude's windows from FILE, written by agents/statusline.sh, or nil
when no session has written it yet."
  (when (file-exists-p file)
    (let ((data (with-temp-buffer
                  (insert-file-contents file)
                  (json-parse-buffer :object-type 'plist :null-object nil))))
      (delq nil
            (mapcar (pcase-lambda (`(,key . ,name))
                      (when-let* ((w (plist-get data key)))
                        (list :name name
                              :used (plist-get w :used_percentage)
                              :resets (plist-get w :resets_at))))
                    '((:five_hour . "5h") (:seven_day . "7d")))))))

(defun my/agent-quota--codex-files (dir)
  "The session files of DIR's last week of days, newest first."
  (let ((days (last (sort (file-expand-wildcards (expand-file-name "*/*/*" dir))
                          #'string<)
                    7)))
    (sort (mapcan (lambda (day) (directory-files day t "\\`rollout-.*\\.jsonl\\'"))
                  days)
          (lambda (a b)
            (time-less-p (file-attribute-modification-time (file-attributes b))
                         (file-attribute-modification-time (file-attributes a)))))))

(defun my/agent-quota--codex-limits (file)
  "The windows in FILE's last line with Codex's limits, or nil."
  (with-temp-buffer
    (let* ((size (file-attribute-size (file-attributes file)))
           (beg (max 0 (- size my/agent-quota-codex-tail-bytes))))
      (insert-file-contents file nil beg size)
      (when (> beg 0)
        ;; Cut mid-line: that line can't be parsed
        (goto-char (point-min))
        (delete-region (point-min) (line-beginning-position 2)))
      (goto-char (point-max))
      ;; Codex also writes other limits (\"premium\"): only its own count
      (when (search-backward "\"rate_limits\":{\"limit_id\":\"codex\"" nil t)
        (let* ((line (json-parse-string
                      (buffer-substring (line-beginning-position) (line-end-position))
                      :object-type 'plist :null-object nil))
               (limits (plist-get (plist-get line :payload) :rate_limits)))
          (delq nil
                (mapcar (lambda (key)
                          (when-let* ((w (plist-get limits key)))
                            (list :name (my/agent-quota--window-name
                                         (plist-get w :window_minutes))
                                  :used (plist-get w :used_percent)
                                  :resets (plist-get w :resets_at))))
                        '(:primary :secondary))))))))

(defun my/agent-quota-codex (dir)
  "Codex's windows from the newest session in DIR that has them, or nil."
  (when (file-directory-p dir)
    (seq-some #'my/agent-quota--codex-limits
              (seq-take (my/agent-quota--codex-files dir) 5))))

(defun my/agent-quota-read ()
  "Every agent's windows, those with none left out."
  (seq-filter
   (lambda (agent) (plist-get agent :windows))
   (list (list :name "Claude" :short "C"
               :windows (my/agent-quota-claude
                         (expand-file-name "claude.json" my/agent-quota-dir)))
         (list :name "Codex" :short "X"
               :windows (my/agent-quota-codex my/agent-quota-codex-dir)))))

;;; Showing

(defun my/agent-quota-effective (window now)
  "WINDOW's spent percent at NOW: none once it has reset."
  (if (<= (plist-get window :resets) now) 0 (plist-get window :used)))

(defun my/agent-quota--face (used)
  (cond ((> used 95) 'my/agent-quota-full)
        ((> used 80) 'my/agent-quota-high)))

(defun my/agent-quota--shown (text used)
  (if-let* ((face (my/agent-quota--face used)))
      (propertize text 'face face)
    text))

(defun my/agent-quota--name-width (agents)
  "The columns the longest of AGENTS' names takes."
  (apply #'max (mapcar (lambda (agent) (string-width (plist-get agent :name)))
                       agents)))

(defun my/agent-quota-lines (agents now)
  "AGENTS' windows at NOW, a line each, with when the first resets, or nil."
  (when agents
    (mapconcat
     (lambda (agent)
       (let ((first t))
         (concat
          (string-pad (plist-get agent :name) (my/agent-quota--name-width agents)) " "
          (mapconcat
           (lambda (w)
             (let* ((used (my/agent-quota-effective w now))
                    (text (format "%s %d%%" (plist-get w :name) (round used))))
               (when (and first (> (plist-get w :resets) now))
                 (setq text (concat text " ↻"
                                    (format-time-string "%H:%M" (plist-get w :resets)))))
               (setq first nil)
               (my/agent-quota--shown text used)))
           (plist-get agent :windows) " · "))))
     agents "\n")))

(defun my/agent-quota-compact (agents now)
  "Each of AGENTS' most spent window at NOW, as \"C 34% X 77%\", or nil."
  (when agents
    (mapconcat
     (lambda (agent)
       (let ((used (apply #'max (mapcar (lambda (w) (my/agent-quota-effective w now))
                                        (plist-get agent :windows)))))
         (my/agent-quota--shown
          (format "%s %d%%" (plist-get agent :short) (round used)) used)))
     agents " ")))

(defun my/agent-quota--check (agents now)
  "Announce each of AGENTS' windows that has crossed the threshold by NOW."
  (let (above new)
    (dolist (agent agents)
      (dolist (w (plist-get agent :windows))
        (let ((used (my/agent-quota-effective w now))
              (key (concat (plist-get agent :name) " " (plist-get w :name))))
          (when (>= used my/agent-quota-alert-percent)
            (push key above)
            (unless (member key my/agent-quota--alerted)
              (push (format "%s has used %d%% of its %s window"
                            (plist-get agent :name) (round used) (plist-get w :name))
                    new))))))
    ;; Recorded before any popup: sending one waits on D-Bus, which runs
    ;; timers, this check's included
    (setq my/agent-quota--alerted above)
    ;; Moderate, a normal notification: mako keeps critical ones until clicked
    (dolist (message (nreverse new))
      (alert message :title "Agent quota" :severity 'moderate))))

(defun my/agent-quota-refresh ()
  "Read every agent's usage again, alert, and redraw the mode lines."
  (setq my/agent-quota--agents (my/agent-quota-read))
  (my/agent-quota--check my/agent-quota--agents (float-time))
  (force-mode-line-update t))

;; The agents list and the mode line redraw often: both show the last read
(defun my/agent-quota--header (now)
  (my/agent-quota-lines my/agent-quota--agents now))

(add-hook 'my/agents-header-functions #'my/agent-quota--header)

(defvar my/agent-quota--mode-line
  '(:eval (when-let* ((s (my/agent-quota-compact my/agent-quota--agents (float-time))))
            ;; Escaped: what :eval returns is read for % sequences too
            (concat " " (string-replace "%" "%%" s) " "))))
(put 'my/agent-quota--mode-line 'risky-local-variable t)
(add-to-list 'global-mode-string 'my/agent-quota--mode-line t)

(unless noninteractive
  (when (timerp my/agent-quota--timer)
    (cancel-timer my/agent-quota--timer))
  (setq my/agent-quota--timer
        (run-with-timer 0 my/agent-quota-refresh-seconds #'my/agent-quota-refresh)))
