;;; cli.el -*- lexical-binding: t; -*-

;; `doom sync --env' snapshots the environment of the shell it runs in, and
;; Emacs loads that snapshot at every start. Run from an Emacs terminal or a
;; Claude Code shell, it would persist that pane's variables into Emacs:
;; - MY_TERMINAL_RUN would make every terminal run that pane's command again,
;;   and MY_TERMINAL_BUFFER would send helpers' reports to that pane.
;; - The CLAUDE* markers are the ones lisp/terminals.el strips, and
;;   CLAUDE_CODE_MESSAGING_TOKEN is a live session token that would be
;;   written to disk.
;; Settings such as CLAUDE_CODE_DISABLE_* are not markers and stay.
(with-eval-after-load "doom-env"
  (dolist (regexp '("^MY_TERMINAL_"
                    "^CLAUDECODE$" "^CLAUDE_PID$" "^CLAUDE_EFFORT$" "^AI_AGENT$"
                    "^CLAUDE_CODE_\\(CHILD_SESSION\\|SESSION_ID\\|SESSION_ATTENDED\\|ENTRYPOINT\\|EXECPATH\\|MESSAGING_SOCKET\\|MESSAGING_TOKEN\\|SSE_PORT\\|CHILD_NOTES_DIR\\|STARTER_READS_FOLDER_SETTINGS\\)$"))
    (add-to-list 'doom-env-deny regexp)))
