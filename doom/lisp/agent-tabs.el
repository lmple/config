;;; lisp/agent-tabs.el -*- lexical-binding: t; -*-

;; The agents share one window, a tab each: Claude, Codex, pi and gptel's
;; chats.  The shell has a tab bar of its own, as the files do.
;;
;; That window is the one that already shows an agent; whatever opens another
;; one, a jump from the agents list, C-c o l l, a second Claude, puts it there
;; rather than over the code.

(require 'seq)

;; Loaded before this file
(defvar my/project-agents)
(declare-function my/terminal-role "terminals")
;; After it, before any tab shows
(declare-function my/agent-graph-p "agent-graph")
(defvar gptel-display-buffer-action)
;; Doom's :ui tabs and popup
(defvar centaur-tabs-buffer-groups-function)
(defvar centaur-tabs-buffer-list-function)
(declare-function centaur-tabs-buffer-groups "centaur-tabs-functions")
(declare-function centaur-tabs-local-mode "centaur-tabs")
(declare-function centaur-tabs-hide-tab-cached "centaur-tabs-functions")
(declare-function centaur-tabs-backward-tab "centaur-tabs-functions")
(declare-function centaur-tabs-forward-tab "centaur-tabs-functions")
(declare-function +tabs-buffer-list "config")
(declare-function +popup-buffer-mode "config")

;;; What is an agent

(defun my/agent-chat-p (buffer)
  "Non-nil if BUFFER is a gptel chat."
  (with-current-buffer buffer (bound-and-true-p gptel-mode)))

(defun my/agent-terminal-p (buffer)
  "Non-nil if BUFFER is the terminal of a coding agent, by its name."
  (when-let* ((role (my/terminal-role (buffer-name buffer))))
    (or (member role my/project-agents)
        (string-prefix-p "claude-ide" role))))

(defun my/agent-buffer-p (buffer)
  "Non-nil if BUFFER holds an agent: a coding agent's terminal or a chat."
  (or (my/agent-terminal-p buffer) (my/agent-chat-p buffer)))

;;; The tabs

(defun my/agent-tabs-groups ()
  "Return the tab groups of the current buffer, as centaur-tabs wants them.
Asked before its own rules, which put a chat with the Org files."
  (cond ((my/agent-buffer-p (current-buffer)) '("Agents"))
        ((and (derived-mode-p 'ghostel-mode)
              (not (my/agent-graph-p (current-buffer))))
         '("Terminals"))
        (t (centaur-tabs-buffer-groups))))

(defun my/agent-tabs-buffers ()
  "Return the buffers that can be tabs: this workspace's, and every chat.
A chat belongs to no workspace, and isn't added to one: Doom would kill it,
saved or not, with the workspace."
  (seq-uniq (append (+tabs-buffer-list)
                    (seq-filter #'my/agent-chat-p (buffer-list)))
            #'eq))

(after! centaur-tabs
  (setq centaur-tabs-buffer-groups-function #'my/agent-tabs-groups
        centaur-tabs-buffer-list-function #'my/agent-tabs-buffers))

;;; The window

(defun my/agent-tabs-window ()
  "Return the window of the selected frame the agents share, or nil.
One that shows a coding agent, else a chat; never a popup."
  (let ((windows (seq-remove (lambda (window)
                               (or (window-parameter window 'window-side)
                                   (window-dedicated-p window)))
                             (window-list nil 'never))))
    (seq-some (lambda (agent-p)
                (seq-find (lambda (window) (funcall agent-p (window-buffer window)))
                          windows))
              (list #'my/agent-terminal-p #'my/agent-chat-p))))

(defun my/agent-tabs--close-popup (buffer)
  "Close the popup BUFFER is in, if it is in one."
  (when-let* ((window (get-buffer-window buffer))
              ((window-parameter window 'window-side)))
    (delete-window window)))

(defun my/agent-tabs-display (buffer _alist)
  "Show BUFFER in the agents' window, and return that window.
Nil, and nothing shown, unless BUFFER is an agent and they have a window.
A `display-buffer' action."
  (when-let* (((my/agent-buffer-p buffer))
              (window (my/agent-tabs-window)))
    (my/agent-tabs--close-popup buffer)
    (unless (eq (window-buffer window) buffer)
      (set-window-buffer window buffer))
    window))

(defun my/agent-tabs-show (buffer)
  "Show BUFFER in the agents' window, select it and return it.
Nil when it can't go there (`my/agent-tabs-display')."
  (when-let* ((window (my/agent-tabs-display buffer nil)))
    (select-window window)))

(defconst my/agent-tabs-base-action '(my/agent-tabs-display)
  "Where a buffer goes that nothing else has a place for.")

;; claude-code-ide shows a second Claude with plain `display-buffer'
(setq display-buffer-base-action my/agent-tabs-base-action)

;;; gptel

(defun my/agent-tabs--display-chat (buffer _alist)
  "Show gptel's BUFFER in the agents' window, or as Doom does, and select it.
Doom's popup rule only applies while gptel has no action of its own."
  (or (my/agent-tabs-show buffer)
      (let ((gptel-display-buffer-action nil))
        (display-buffer buffer))))

(defconst my/agent-tabs-chat-action '(my/agent-tabs--display-chat)
  "Where gptel shows a chat.")

(defun my/agent-tabs--shown-h (window)
  "Give the chat WINDOW shows its tabs back, unless WINDOW is a popup.
Doom hides them in a popup, and leaves them hidden after it."
  (unless (window-parameter window 'window-side)
    (with-current-buffer (window-buffer window)
      ;; In this order: turning the first off hides the tabs again
      (when (bound-and-true-p +popup-buffer-mode) (+popup-buffer-mode -1))
      (when (bound-and-true-p centaur-tabs-local-mode)
        (centaur-tabs-local-mode -1)))))

(defun my/agent-tabs--watch-h ()
  "Notice when a window comes to show this chat, by its tab or otherwise."
  (add-hook 'window-buffer-change-functions #'my/agent-tabs--shown-h nil t))

(after! gptel
  (setq gptel-display-buffer-action my/agent-tabs-chat-action)
  (add-hook 'gptel-mode-hook #'my/agent-tabs--watch-h))

;;; Moving between tabs

(defun my/tabs-shown-p ()
  "Non-nil if the current buffer has a tab bar: no popup, no treemacs."
  (and (bound-and-true-p centaur-tabs-mode)
       (not (bound-and-true-p centaur-tabs-local-mode))
       (not (centaur-tabs-hide-tab-cached (current-buffer)))))

(defun my/tab-previous ()
  "Go to the tab on the left, from the first to the last.
Without a tab bar, to the window's previous buffer."
  (interactive)
  (if (my/tabs-shown-p) (centaur-tabs-backward-tab) (previous-buffer)))

(defun my/tab-next ()
  "Go to the tab on the right, from the last to the first.
Without a tab bar, to the window's next buffer."
  (interactive)
  (if (my/tabs-shown-p) (centaur-tabs-forward-tab) (next-buffer)))

;; C-x left and right go by what the window showed before, a shell included
(map! [remap previous-buffer] #'my/tab-previous
      [remap next-buffer] #'my/tab-next)
