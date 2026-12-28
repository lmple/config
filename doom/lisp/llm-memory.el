;;; lisp/llm-memory.el -*- lexical-binding: t; -*-

;; What the models remember across chats (README, "Memory and search by
;; meaning"): one org file of facts, one per line, that every gptel request
;; gets with its system prompt, and that pi's local model gets too
;; (agents/pi/extensions/local-model.ts).
;; It's plain text you can read and edit, so it only ever holds what a chat
;; without secrets said: `remember' refuses in one that read a secret note.

(defvar org-directory)
;; gptel loads later
(defvar gptel-system-prompt)
(declare-function gptel--parse-directive "gptel-request")
;; lisp/secrets.el and lisp/llm-tools.el, loaded first
(defvar my/secrets-dir)
(declare-function my/gptel-tool-safely "llm-tools")
(declare-function my/gptel-chat-secret-p "llm-tools")

(defvar my/gptel-memory-file (expand-file-name "memory.org" org-directory)
  "The facts the models remember, one org list item each.
Keep in sync with agents/pi/extensions/local-model.ts, which gives it to
pi's local model.")

(defconst my/gptel-memory-max-chars 6000
  "Cap on the memory file, ~1.5k tokens of the local model's 16k context.
Past it `remember' refuses, and a request gets only the start of the file,
saying so, until it is pruned.")

(defconst my/gptel-memory-header
  "#+title: What the models remember
# Facts gptel and pi-local keep across chats (doom/lisp/llm-memory.el), one
# per line. Edit or delete freely: they read this file at the start of every
# chat.

"
  "What a new memory file starts with.")

(defun my/gptel-memory-text ()
  "Return the memory file's text, or nil when it doesn't exist or is empty."
  (when (file-exists-p my/gptel-memory-file)
    (with-temp-buffer
      ;; No handlers: the file is plain text, whatever its name says
      (let ((file-name-handler-alist nil))
        (insert-file-contents my/gptel-memory-file))
      (let ((text (string-trim (buffer-string))))
        (unless (string-empty-p text) text)))))

(defun my/gptel-memory-block (text)
  "Return the memory TEXT as a system prompt section, cut to the cap."
  (let ((file (abbreviate-file-name my/gptel-memory-file)))
    (concat
     (format "Facts you remember about the user, from %s (the user can edit it;
add to it with the remember tool, and only when the user asks you to
remember something):\n\n" file)
     (if (<= (length text) my/gptel-memory-max-chars)
         text
       (concat (substring text 0 my/gptel-memory-max-chars)
               (format "\n[memory cut off at %d characters: ask the user to prune %s]"
                       my/gptel-memory-max-chars file))))))

(defun my/gptel-memory-add (directive text)
  "Return gptel DIRECTIVE with the memory TEXT appended to its system message.
DIRECTIVE is any form `gptel--parse-directive' takes: nil, a string, a
function, or a list of the system message and a template.  The result has
the same shape, the function already called."
  (let* ((parsed (gptel--parse-directive directive 'raw))
         (system (car parsed))
         (template (cdr parsed))
         (block (my/gptel-memory-block text))
         (new (if (and system (not (string-empty-p system)))
                  (concat system "\n\n" block)
                block)))
    (if template (cons new template) new)))

(defun my/gptel-memory-transform (_fsm)
  "Give the request being built the memory, in its system prompt.
A `gptel-prompt-transform-functions' handler: it runs in the request's own
copy of the chat, so the chat buffer's prompt is left alone."
  (when-let* ((text (my/gptel-memory-text)))
    (setq-local gptel-system-prompt (my/gptel-memory-add gptel-system-prompt text))))

(defun my/gptel-remember (fact)
  "Append FACT, dated, to `my/gptel-memory-file'.
Refused in a chat that holds secret text, and once the file is over
`my/gptel-memory-max-chars'.  Return what was done, for the model."
  (let ((fact (string-trim (replace-regexp-in-string "[\n\r]+" " " fact)))
        (file my/gptel-memory-file))
    (when (string-empty-p fact)
      (error "Nothing to remember"))
    (when (my/gptel-chat-secret-p)
      (error "This chat holds text from %s, and %s is plain text: not remembered"
             (abbreviate-file-name my/secrets-dir) (abbreviate-file-name file)))
    (let ((size (if (file-exists-p file)
                    (file-attribute-size (file-attributes file))
                  0)))
      (when (> size my/gptel-memory-max-chars)
        (error "The memory is full (%d characters, the cap is %d): ask the user to prune %s"
               size my/gptel-memory-max-chars (abbreviate-file-name file))))
    (when-let* ((buffer (get-file-buffer file))
                ((buffer-modified-p buffer)))
      (error "%s has unsaved changes in Emacs: ask the user to save it first"
             (abbreviate-file-name file)))
    (make-directory (file-name-directory file) t)
    (let ((file-name-handler-alist nil))
      (unless (file-exists-p file)
        (write-region my/gptel-memory-header nil file nil 'silent))
      (write-region (format "- [%s] %s\n" (format-time-string "%F") fact)
                    nil file 'append 'silent))
    (when-let* ((buffer (get-file-buffer file)))
      (with-current-buffer buffer
        (revert-buffer t t t)))
    (format "Remembered in %s: %s" (abbreviate-file-name file) fact)))

;; After lisp/llm-tools.el's own `after! gptel', which sets the list
(after! gptel
  (setq gptel-tools
        (append gptel-tools
                (list
                 (gptel-make-tool
                  :name "remember"
                  :category "local"
                  :confirm t
                  :description "Save one fact about the user for future chats,
such as a preference or a decision. Use it only when the user asks you to
remember something. Every chat starts with the facts saved so far. The user
is asked to approve every call."
                  :args '((:name "fact" :type string
                           :description "The fact, one short self-contained sentence"))
                  :function (my/gptel-tool-safely #'my/gptel-remember)))))
  ;; Depth 90: after the preset and the context, so a preset's own system
  ;; prompt gets the memory too
  (add-hook 'gptel-prompt-transform-functions #'my/gptel-memory-transform 90))
