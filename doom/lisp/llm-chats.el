;;; lisp/llm-chats.el -*- lexical-binding: t; -*-

;; gptel's chats in the agents list (lisp/agents.el), beside the coding
;; agents.  A chat has no terminal reporting its state, so it is read from
;; gptel's own state machine for the chat's last request.  And C-c o l l, the
;; workspace's chat.

(require 'project)
(require 'seq)

(defvar gptel-mode)
(defvar gptel-model)
(defvar gptel--fsm-last)
(declare-function gptel-fsm-state "gptel-request")
;; From lisp/agents.el
(defvar my/agents-row-functions)
;; From lisp/llm-tools.el, lisp/secrets.el, lisp/terminals.el and Doom
(defvar my/gptel-holds-secrets)
(declare-function my/secrets-buffer-p "secrets")
(declare-function my/workspace-project-root "terminals")
(declare-function +workspace-current-name "workspaces")
(declare-function gptel "gptel")

(defvar-local my/gptel-chats--seen nil
  "The last finished request whose answer you have looked at, in this chat.")

(defvar-local my/gptel-chats--cancelled nil
  "The request whose tool calls you cancelled, in this chat.
gptel keeps it where it was, to be resumed: it would pass for working.")

(defvar-local my/gptel-chats--project nil
  "This chat's (DIRECTORY . PROJECT), kept as the list redraws every 3 s.")

(defun my/gptel-chats--state (state &rest facts)
  "Return the agents list's state for a request in gptel's STATE, or nil.
FACTS is a plist: :asking, a tool call waits for your answer; :cancelled,
you cancelled its tool calls; :seen, you have looked at how it ended."
  (cond ((plist-get facts :asking) "waiting: tool")
        ((memq state '(nil INIT ABRT)) "idle")
        ((memq state '(DONE ERRS))
         (cond ((plist-get facts :seen) "idle")
               ((eq state 'DONE) "done")
               (t "error")))
        ((and (eq state 'TOOL) (plist-get facts :cancelled)) "idle")
        (t "working")))

(defun my/gptel-chats--asking-p ()
  "Non-nil when a tool call in this chat waits for your answer.
gptel marks it with an overlay, gone once you have answered."
  (seq-some (lambda (overlay) (overlay-get overlay 'gptel-tool))
            (overlays-in (point-min) (point-max))))

(defun my/gptel-chats--project-name ()
  "Return the project of this chat's directory, or nil.
Nil for a remote one: asking there on every redraw would freeze Emacs."
  (unless (equal (car my/gptel-chats--project) default-directory)
    (setq my/gptel-chats--project
          (cons default-directory
                (unless (file-remote-p default-directory)
                  (when-let* ((project (project-current)))
                    (project-name project))))))
  (cdr my/gptel-chats--project))

(defun my/gptel-chats--row ()
  "Return this chat's row in the agents list.
It says nothing of the conversation, which may hold secrets.  It has no
:dir: reviews (lisp/agent-review.el) go to the agents working in a
directory, and gptel edits no files."
  (let ((request gptel--fsm-last))
    (list :id (current-buffer)
          :state (my/gptel-chats--state
                  (and request (gptel-fsm-state request))
                  :asking (my/gptel-chats--asking-p)
                  :cancelled (and request (eq request my/gptel-chats--cancelled))
                  :seen (and request (eq request my/gptel-chats--seen)))
          :workspace (my/gptel-chats--project-name)
          :agent "gptel"
          :task (format "%s · %s" gptel-model (buffer-name))
          :buffer (current-buffer))))

(defun my/gptel-chats--rows ()
  "Return a row for every gptel chat, none while gptel isn't loaded."
  (when (featurep 'gptel)
    (seq-keep (lambda (buffer)
                (with-current-buffer buffer
                  (and gptel-mode (my/gptel-chats--row))))
              (buffer-list))))

(defun my/gptel-chats--look (&rest _)
  "Note that you have seen this chat's answer, if it is the selected buffer.
Run when an answer ends and when you come to the chat."
  (when (and (eq (window-buffer (selected-window)) (current-buffer))
             gptel--fsm-last
             (memq (gptel-fsm-state gptel--fsm-last) '(DONE ERRS)))
    (setq my/gptel-chats--seen gptel--fsm-last)))

(defun my/gptel-chats--arrived (window)
  "Note that you have seen the answer of the chat WINDOW shows."
  (with-current-buffer (window-buffer window)
    (my/gptel-chats--look)))

(defun my/gptel-chats--watch ()
  "Notice when you look at this chat, for its state in the agents list."
  (when gptel-mode
    (add-hook 'gptel-post-response-functions #'my/gptel-chats--look nil t)
    (add-hook 'window-selection-change-functions #'my/gptel-chats--arrived nil t)
    (add-hook 'window-buffer-change-functions #'my/gptel-chats--arrived nil t)))

(defun my/gptel-chats--note-cancelled (&optional _calls overlay)
  "Note that the tool calls of OVERLAY's chat, or this one, are cancelled."
  (with-current-buffer (or (and (overlayp overlay) (overlay-buffer overlay))
                           (current-buffer))
    (setq my/gptel-chats--cancelled gptel--fsm-last)))

(after! gptel
  (add-hook 'gptel-mode-hook #'my/gptel-chats--watch)
  ;; Before: gptel deletes the overlay, and with it the way to its chat
  (advice-add 'gptel--reject-tool-calls :before #'my/gptel-chats--note-cancelled))

(add-to-list 'my/agents-row-functions #'my/gptel-chats--rows t)

;;; The workspace's chat

(defun my/gptel-chat-name ()
  "Return the name of the current workspace's chat, \"<workspace> :: gptel\"."
  (format "%s :: gptel" (+workspace-current-name)))

(defun my/gptel-chat--read-name ()
  "Ask for the name of a chat, open or new, and return it."
  (read-buffer "Chat: " nil nil
               (lambda (item)
                 (when-let* ((buffer (get-buffer (or (car-safe item) item))))
                   (buffer-local-value 'gptel-mode buffer)))))

(defun my/gptel-chat (name &optional text)
  "Show the chat NAME, started if needed, and return its buffer.
Interactively the workspace's, or with a prefix argument one you name.
TEXT, the selection, goes at its end.  A new chat works in the workspace's
project, or without one where you are."
  (interactive (progn
                 (require 'gptel)
                 (list (if current-prefix-arg
                           (my/gptel-chat--read-name)
                         (my/gptel-chat-name))
                       (when (use-region-p)
                         (buffer-substring-no-properties
                          (region-beginning) (region-end))))))
  (let* ((secret (and text (my/secrets-buffer-p)))
         (chat (let ((default-directory (or (my/workspace-project-root)
                                            default-directory)))
                 (gptel name nil nil t))))
    (with-current-buffer chat
      (goto-char (point-max))
      (when text (insert text))
      ;; Refused to any model but the local one, as what a tool reads there
      (when secret (setq-local my/gptel-holds-secrets t)))
    chat))

(map! :leader
      :desc "Chat with gptel" "o l l" #'my/gptel-chat)
