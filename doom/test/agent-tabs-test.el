;;; agent-tabs-test.el --- tests for doom/lisp/agent-tabs.el -*- lexical-binding: t; -*-

;; Run (no Doom, no daemon, no agent):
;;   emacs -Q --batch -l doom/test/agent-tabs-test.el -f ert-run-tests-batch-and-exit
;; The windows are real; the terminals, gptel, the popups and centaur-tabs are
;; stand-ins.

(require 'ert)
(require 'cl-lib)

(defconst my/test-dir (file-name-directory (or load-file-name buffer-file-name)))
(defmacro after! (feature &rest body) `(with-eval-after-load ',feature ,@body))
(defmacro map! (&rest _) nil)
(define-derived-mode ghostel-mode fundamental-mode "Terminal")
(define-minor-mode gptel-mode "A chat.")
(defvar gptel-display-buffer-action nil)
(define-minor-mode +popup-buffer-mode "In a popup."
  ;; Doom's hook hides the tabs whether the mode goes on or off
  :after-hook (centaur-tabs-local-mode +1))
(define-minor-mode centaur-tabs-local-mode "Without tabs.")
(defvar my/project-agents '("claude" "pi-local" "pi" "codex"))
(defun my/terminal-role (buffer-name)
  (and (string-match ".* :: \\(.+\\)\\'" buffer-name)
       (match-string 1 buffer-name)))
(defun my/agent-graph-p (buffer)
  (string-prefix-p "*zoe: " (buffer-name buffer)))
(defun centaur-tabs-buffer-groups () '("Theirs"))
(load (expand-file-name "../lisp/agent-tabs.el" my/test-dir) nil t)
(provide 'gptel)

(defmacro my/test-with-buffers (&rest body)
  "Run BODY with buffers claude, codex, shell, chat, graph and code.
One window shows code; the buffers go after."
  `(cl-flet ((terminal (name) (with-current-buffer (get-buffer-create name)
                                (ghostel-mode)
                                (current-buffer))))
     (let ((claude (terminal "proj :: claude-ide"))
           (codex (terminal "proj :: codex"))
           (shell (terminal "proj :: shell"))
           (graph (terminal "*zoe: proj codex*"))
           (chat (with-current-buffer (get-buffer-create "*llama-cpp*")
                   (gptel-mode +1)
                   (current-buffer)))
           (code (get-buffer-create "code.py"))
           (display-buffer-base-action my/agent-tabs-base-action)
           (gptel-display-buffer-action my/agent-tabs-chat-action))
       (unwind-protect
           (progn (switch-to-buffer code)
                  (delete-other-windows)
                  (ignore claude codex shell graph chat)
                  ,@body)
         (delete-other-windows)
         (mapc #'kill-buffer (list claude codex shell graph chat code))))))

(defun my/test-pane (buffer)
  "Show BUFFER in a window right of the code, which stays selected."
  (let ((window (split-window nil nil 'right)))
    (set-window-buffer window buffer)
    window))

(defun my/test-groups (buffer)
  (with-current-buffer buffer (my/agent-tabs-groups)))

;;; The tabs

(ert-deftest my/agent-tabs-group-agents-and-chats ()
  "Together, and the shell elsewhere; the rest is centaur-tabs' to group."
  (my/test-with-buffers
   (dolist (agent (list claude codex chat))
     (should (equal (my/test-groups agent) '("Agents"))))
   (should (equal (my/test-groups shell) '("Terminals")))
   (should (equal (my/test-groups graph) '("Theirs")))
   (should (equal (my/test-groups code) '("Theirs")))))

(ert-deftest my/agent-tabs-know-every-claude ()
  (with-temp-buffer
    (rename-buffer "proj :: claude-ide:two")
    (should (my/agent-buffer-p (current-buffer)))))

(ert-deftest my/agent-tabs-list-the-chats-of-every-workspace ()
  "A chat is in no workspace; one listed already isn't twice."
  (my/test-with-buffers
   (cl-letf (((symbol-function '+tabs-buffer-list) (lambda () (list claude code))))
     (should (equal (my/agent-tabs-buffers) (list claude code chat))))
   (cl-letf (((symbol-function '+tabs-buffer-list) (lambda () (list chat code))))
     (should (equal (my/agent-tabs-buffers) (list chat code))))))

;;; The window

(ert-deftest my/agent-tabs-window-is-the-one-with-an-agent ()
  (my/test-with-buffers
   (should-not (my/agent-tabs-window))
   (let ((pane (my/test-pane shell)))
     (should-not (my/agent-tabs-window))
     (set-window-buffer pane claude)
     (should (eq (my/agent-tabs-window) pane)))))

(ert-deftest my/agent-tabs-window-is-no-popup ()
  "A chat in a popup isn't where the agents go."
  (my/test-with-buffers
   (let ((popup (display-buffer-in-side-window chat '((side . bottom)))))
     (should-not (my/agent-tabs-window))
     (delete-window popup))))

(ert-deftest my/agent-tabs-show-takes-the-agent-s-window ()
  "Over the agent there, not over the code, and selected."
  (my/test-with-buffers
   (let ((pane (my/test-pane claude)))
     (should (eq (my/agent-tabs-show codex) pane))
     (should (eq (selected-window) pane))
     (should (eq (window-buffer pane) codex))
     (should (get-buffer-window code)))))

(ert-deftest my/agent-tabs-show-only-agents-and-with-a-window ()
  (my/test-with-buffers
   (should-not (my/agent-tabs-show codex))
   (my/test-pane claude)
   (should-not (my/agent-tabs-show shell))
   (should (eq (window-buffer) code))))

(ert-deftest my/agent-tabs-a-second-claude-joins ()
  "claude-code-ide shows it with plain `display-buffer'."
  (my/test-with-buffers
   (let ((pane (my/test-pane claude)))
     (should (eq (display-buffer codex) pane))
     (should (get-buffer-window code))
     ;; Another buffer goes where it went
     (should-not (eq (my/agent-tabs-display shell nil) pane)))))

;;; gptel

(ert-deftest my/agent-tabs-chat-joins-the-agents ()
  "And is selected."
  (my/test-with-buffers
   (let ((pane (my/test-pane claude)))
     (display-buffer chat gptel-display-buffer-action)
     (should (eq (selected-window) pane))
     (should (eq (window-buffer) chat)))))

(ert-deftest my/agent-tabs-chat-gets-its-tabs-back ()
  "Doom hides them in a popup, and leaves them so.  However the chat comes to
another window, a click on its tab included: Emacs says so to this hook."
  (my/test-with-buffers
   (let ((popup (display-buffer-in-side-window chat '((side . bottom))))
         (shown (lambda (window)
                  (with-current-buffer chat
                    (run-hook-with-args 'window-buffer-change-functions window))))
         (hidden (lambda () (buffer-local-value 'centaur-tabs-local-mode chat))))
     (with-current-buffer chat
       (+popup-buffer-mode +1)
       (centaur-tabs-local-mode +1))
     (funcall shown popup)
     (should (funcall hidden))
     (let ((pane (my/test-pane claude)))
       (set-window-buffer pane chat)
       (funcall shown pane)
       (should-not (funcall hidden))
       (should-not (buffer-local-value '+popup-buffer-mode chat)))
     (delete-window popup))))

(ert-deftest my/agent-tabs-chat-leaves-its-popup ()
  "Not in two windows: the popup goes when the agents have a window."
  (my/test-with-buffers
   (let ((popup (display-buffer-in-side-window chat '((side . bottom))))
         (pane (my/test-pane claude)))
     (display-buffer chat gptel-display-buffer-action)
     (should-not (window-live-p popup))
     (should (eq (window-buffer pane) chat)))))

(ert-deftest my/agent-tabs-chat-without-agents-is-a-popup ()
  "As Doom's rule for gptel has it, which stands down for any other action."
  (my/test-with-buffers
   (let ((display-buffer-alist
          `(((lambda (_name _action) (null gptel-display-buffer-action))
             (display-buffer-in-side-window) (side . bottom)))))
     (should (eq (window-parameter (display-buffer chat gptel-display-buffer-action)
                                   'window-side)
                 'bottom)))))

;;; agent-tabs-test.el ends here

;;; Moving between tabs

(defvar centaur-tabs-mode)

(ert-deftest my/tab-keys-follow-the-tab-bar ()
  "Along the tabs where there are some, else through the window's buffers."
  (my/test-with-buffers
   (let ((centaur-tabs-mode t) hidden went)
     (cl-letf (((symbol-function 'centaur-tabs-hide-tab-cached) (lambda (_) hidden))
               ((symbol-function 'centaur-tabs-backward-tab) (lambda () (push 'tab-left went)))
               ((symbol-function 'centaur-tabs-forward-tab) (lambda () (push 'tab-right went)))
               ((symbol-function 'previous-buffer) (lambda () (push 'previous went)))
               ((symbol-function 'next-buffer) (lambda () (push 'next went))))
       (cl-flet ((went () (setq went nil) (my/tab-previous) (my/tab-next) (reverse went)))
         (should (equal (went) '(tab-left tab-right)))
         ;; A buffer centaur-tabs never gives tabs
         (setq hidden t)
         (should (equal (went) '(previous next)))
         ;; A popup
         (setq hidden nil)
         (with-current-buffer chat
           (centaur-tabs-local-mode +1)
           (should (equal (went) '(previous next))))
         (setq centaur-tabs-mode nil)
         (should (equal (went) '(previous next))))))))
