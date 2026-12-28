;;; lisp/emacs-tools.el -*- lexical-binding: t; -*-

;;; Emacs tools for the agents ─────────────────────────────────────────────────
;; The running Emacs, open to the AI as a Lisp machine was to its user: an
;; agent can look up any function or variable, read its source, see
;; *Messages* and the last backtrace, and, once the user approves it here,
;; evaluate Elisp, so it can explain the system and improve it live.
;;
;; The same functions serve every agent: gptel calls them as tools (below),
;; pi and Claude Code over MCP, through mcp-server-lib's emacsclient script
;; (`my/emacs-mcp-script'). The local model can't use them:
;; agents/pi/extensions/local-model.ts refuses every tool but pi's file tools.
;;
;; The secrets rules (lisp/secrets.el) hold here too: no tool reads a secret
;; file or buffer, eval refuses code that names one, and variables are
;; described without their value, since some hold tokens. Reading a value
;; takes an eval, which the user sees and approves.

(require 'seq)
(require 'subr-x)

;; In lisp/alerts.el, loaded before this file
(declare-function my/alerts-attention "alerts")
;; Loaded by `my/emacs-mcp-setup'
(declare-function mcp-server-lib-register-server "mcp-server-lib")
(declare-function mcp-server-lib-start "mcp-server-lib-commands")

(defconst my/emacs-tools-max-chars 32000
  "Cap on text a tool returns, as `my/gptel-tool-max-chars'.")

(defun my/emacs-tools--cap (text)
  "Return TEXT cut to `my/emacs-tools-max-chars', saying so when cut."
  (if (<= (length text) my/emacs-tools-max-chars)
      text
    (concat (substring text 0 my/emacs-tools-max-chars)
            (format "\n[cut off: showing the first %d of %d characters]"
                    my/emacs-tools-max-chars (length text)))))

(defconst my/emacs-tools--secret-regexp
  (rx (or "org/secrets" "pinentry"
          (seq "." (or "gpg" "age") word-boundary)
          (seq word-boundary (or "epa-" "epg-" "gpg"))))
  "Text that names the encrypted notes, an encrypted file, or a way to
decrypt one: the patterns of agents/hooks/secrets-guard.sh, plus epa and
epg, Emacs's own decryption.")

(defun my/emacs-tools--secret-text-p (text)
  "Non-nil if TEXT names the secrets directory or decryption."
  (or (string-match-p my/emacs-tools--secret-regexp text)
      (and (boundp 'my/secrets-dir)
           (string-match-p (regexp-quote (directory-file-name my/secrets-dir)) text))))

(defun my/emacs-tools--symbol (name kind)
  "The symbol NAME names, which must be a function or a variable (KIND)."
  (let ((symbol (intern-soft name)))
    (unless (and symbol (if (eq kind 'function) (fboundp symbol) (boundp symbol)))
      (error "No %s named %s" kind name))
    symbol))

;;; Looking around

(defun my/emacs-describe-function (name)
  "Describe Emacs Lisp function NAME: arguments, keys, documentation, file.

MCP Parameters:
  name - the function's name, e.g. find-file"
  (let* ((symbol (my/emacs-tools--symbol name 'function))
         (keys (mapcar #'key-description (where-is-internal symbol nil nil t)))
         (file (ignore-errors (find-lisp-object-file-name symbol (symbol-function symbol)))))
    (my/emacs-tools--cap
     (format "%s %S%s\n\n%s\n\nDefined in: %s"
             name (help-function-arglist symbol t)
             (if keys (format "\nKeys: %s" (string-join keys ", ")) "")
             (or (ignore-errors (documentation symbol t)) "Not documented.")
             (pcase file ('C-source "C source") ('nil "unknown") (_ file))))))

(defun my/emacs-function-source (name)
  "Return the Elisp source of function NAME, with its file and line.

MCP Parameters:
  name - the function's name, e.g. find-file"
  (let* ((symbol (my/emacs-tools--symbol name 'function))
         (place (condition-case nil
                    (find-function-noselect symbol t)
                  (error (error "No Lisp source for %s: it may be built into Emacs (C)" name))))
         (buffer (car place)))
    (when (and (fboundp 'my/secrets-buffer-p) (my/secrets-buffer-p buffer))
      (error "%s is defined in a secret file" name))
    (with-current-buffer buffer
      (save-excursion
        (goto-char (or (cdr place) (point-min)))
        (let ((start (point)))
          (forward-sexp)
          (my/emacs-tools--cap
           (format "%s, line %d:\n\n%s"
                   (or (buffer-file-name) (buffer-name))
                   (line-number-at-pos start)
                   (buffer-substring-no-properties start (point)))))))))

(defun my/emacs-describe-variable (name)
  "Describe variable NAME without its value: documentation, type, kind.

MCP Parameters:
  name - the variable's name, e.g. fill-column"
  (let ((symbol (my/emacs-tools--symbol name 'variable)))
    (my/emacs-tools--cap
     (format "%s\n\n%s\n\nValue: a %s (not shown: values can hold tokens; \
evaluating it asks the user)\nCustomizable: %s\nBuffer-local: %s%s\nDefined in: %s"
             name
             (or (documentation-property symbol 'variable-documentation t)
                 "Not documented.")
             (type-of (symbol-value symbol))
             (if (custom-variable-p symbol) "yes" "no")
             (cond ((local-variable-if-set-p symbol) "always, when set")
                   ((local-variable-p symbol) "in this buffer")
                   (t "no"))
             (if-let* ((obsolete (get symbol 'byte-obsolete-variable)))
                 (format "\nObsolete: use %s" (car obsolete))
               "")
             (or (ignore-errors (find-lisp-object-file-name symbol 'defvar)) "unknown")))))

(defun my/emacs-apropos (pattern)
  "List functions and variables whose name matches PATTERN, with their
first line of documentation.

MCP Parameters:
  pattern - a regular expression matched against symbol names, e.g. ^my/agents"
  (let* ((symbols (seq-filter (lambda (s) (or (fboundp s) (boundp s)))
                              (apropos-internal pattern)))
         (shown (seq-take symbols 200))
         (line (lambda (s)
                 (let ((doc (if (fboundp s)
                                (ignore-errors (documentation s t))
                              (documentation-property s 'variable-documentation t))))
                   (format "%s (%s): %s" s
                           (cond ((and (fboundp s) (boundp s)) "function, variable")
                                 ((fboundp s) "function")
                                 (t "variable"))
                           (car (split-string (or doc "") "\n")))))))
    (if (null symbols)
        (format "Nothing matches %s" pattern)
      (my/emacs-tools--cap
       (concat (mapconcat line shown "\n")
               (when (> (length symbols) 200)
                 (format "\n[%d more: narrow the pattern]" (- (length symbols) 200))))))))

(defun my/emacs-messages (&optional lines)
  "Return the last LINES lines of *Messages* (50 by default).
Lines naming the secrets directory or an encrypted file are left out.

MCP Parameters:
  lines - how many lines, from the end"
  (let ((n (cond ((numberp lines) lines)
                 ((and (stringp lines) (string-match-p "\\`[0-9]+\\'" lines))
                  (string-to-number lines))
                 (t 50))))
    (with-current-buffer (messages-buffer)
      (let* ((all (split-string (buffer-substring-no-properties (point-min) (point-max)) "\n" t))
             (kept (seq-remove #'my/emacs-tools--secret-text-p all)))
        (my/emacs-tools--cap
         (string-join (last kept n) "\n"))))))

(defun my/emacs-backtrace ()
  "Return the last error the debugger caught and the functions it went
through, without their arguments: those can hold any text, decrypted
notes included."
  (let ((buffer (get-buffer "*Backtrace*")))
    (if (not buffer)
        "No backtrace: Emacs keeps one only once the debugger has run \
(M-x toggle-debug-on-error, then repeat the error)."
      (with-current-buffer buffer
        (let* ((lines (split-string (buffer-substring-no-properties (point-min) (point-max)) "\n" t))
               (error-line (seq-find (lambda (l) (string-match-p "Lisp error\\|error:" l)) lines))
               (frames (delq nil (mapcar (lambda (l)
                                           (when (string-match "\\`\\s-+(?\\([^ ()\n]+\\)" l)
                                             (match-string 1 l)))
                                         lines))))
          (my/emacs-tools--cap
           (format "%s\n\nCalled through:\n%s"
                   (if (and error-line (not (my/emacs-tools--secret-text-p error-line)))
                       error-line
                     "(the error message is not shown: it names the secrets)")
                   (mapconcat (lambda (f) (concat "  " f)) frames "\n"))))))))

;;; Changing it: eval, with the user's approval

(defun my/emacs-eval--log (decision code)
  "Add DECISION about CODE to the *AI eval log* buffer."
  (with-current-buffer (get-buffer-create "*AI eval log*")
    (goto-char (point-max))
    (insert (format-time-string "%F %T ") (symbol-name decision) "\n" code "\n\n")))

(defun my/emacs-eval--frame ()
  "A frame the user can answer in, or nil.
A daemon's initial frame counts as visible but has no screen: a prompt
there would wait forever, and hold every other client's request with it."
  (seq-find (lambda (frame)
              (and (frame-visible-p frame)
                   (not (and (daemonp)
                             (eq (frame-terminal frame) (frame-terminal terminal-frame))))))
            (frame-list)))

(defun my/emacs-eval--ask (code)
  "Show CODE and ask the user whether to evaluate it; non-nil for yes.
In a frame the user can see (`my/emacs-eval--frame'), with a desktop
notification, since the request may come while the user is elsewhere."
  (let ((frame (my/emacs-eval--frame)))
    (unless frame
      (error "No Emacs frame is open to ask the user in"))
    (with-selected-frame frame
      (let ((buffer (get-buffer-create "*AI eval*")))
        (with-current-buffer buffer
          (let ((inhibit-read-only t))
            (erase-buffer)
            (insert code)
            (emacs-lisp-mode)
            (setq buffer-read-only t)))
        (let ((close-alert (my/alerts-attention "Emacs" "An agent wants to evaluate Elisp")))
          (unwind-protect
              (save-window-excursion
                (pop-to-buffer buffer)
                ;; yes-or-no-p, not y-or-n-p: one stray keystroke can't approve it
                (yes-or-no-p "Evaluate this Elisp from an agent? "))
            ;; It stays until answered: once answered, it would stay on
            ;; screen for a request that is gone
            (funcall close-alert)))))))

(defvar my/emacs-eval-ask-function #'my/emacs-eval--ask
  "Function that asks the user about code, non-nil to evaluate it.")

(defun my/emacs-eval (code)
  "Evaluate Emacs Lisp CODE in the running Emacs, once the user approves it.
The user sees the code and answers yes or no each time; code that names
the encrypted notes or decryption is refused without asking.  Returns
the value of the last form, printed.

MCP Parameters:
  code - Emacs Lisp: one or more forms, evaluated in order with lexical binding"
  (let ((forms (condition-case err
                   (with-temp-buffer
                     (insert code)
                     (goto-char (point-min))
                     (let (forms)
                       (while (progn (skip-chars-forward " \t\n") (not (eobp)))
                         (push (read (current-buffer)) forms))
                       (nreverse forms)))
                 (error (error "The code doesn't read: %s" (error-message-string err))))))
    (cond
     ((my/emacs-tools--secret-text-p code)
      (my/emacs-eval--log 'refused code)
      (error "Refused: this code names the encrypted notes or decryption, which are for the local model through Emacs only. Don't try another way; tell the user"))
     ((not (funcall my/emacs-eval-ask-function code))
      (my/emacs-eval--log 'declined code)
      (error "The user declined to evaluate this code. Don't try another way; ask the user what they want"))
     (t
      (my/emacs-eval--log 'approved code)
      (condition-case err
          (my/emacs-tools--cap (format "%S" (eval (cons 'progn forms) t)))
        (error (format "Error: %s" (error-message-string err))))))))

;;; gptel

(defconst my/emacs-tools
  '(("describe_function" my/emacs-describe-function
     "Describe an Emacs Lisp function of the running Emacs: arguments, the keys bound to it, documentation, the file it comes from."
     ((:name "name" :type string :description "The function's name, e.g. find-file")))
    ("function_source" my/emacs-function-source
     "Return the Emacs Lisp source of a function of the running Emacs, with its file and line."
     ((:name "name" :type string :description "The function's name")))
    ("describe_variable" my/emacs-describe-variable
     "Describe a variable of the running Emacs: documentation, type, whether it's customizable or buffer-local, where it's defined. Never its value; use eval_elisp for that, which the user approves."
     ((:name "name" :type string :description "The variable's name")))
    ("apropos" my/emacs-apropos
     "List the functions and variables of the running Emacs whose name matches a regular expression, with their first line of documentation."
     ((:name "pattern" :type string :description "Regular expression matched against names")))
    ("messages" my/emacs-messages
     "Return the last lines of Emacs's *Messages* buffer: what Emacs reported, warnings, errors."
     ((:name "lines" :type integer :optional t :description "How many lines from the end (default 50)")))
    ("backtrace" my/emacs-backtrace
     "Return the last error Emacs's debugger caught and the functions it went through."
     nil)
    ("eval_elisp" my/emacs-eval
     "Evaluate Emacs Lisp in the running Emacs and return the last value. The user sees the code and approves or declines each call; use it to test a change live before proposing it for the config."
     ((:name "code" :type string :description "One or more forms"))))
  "The tools: name, function, description, gptel arguments.")

(defun my/emacs-tools--safely (fn)
  "Wrap FN so an error reaches the model as text it can react to."
  (lambda (&rest args)
    (condition-case err
        (apply fn args)
      (error (format "Error: %s" (error-message-string err))))))

;; After lisp/llm-tools.el's own `after! gptel', which sets the list
(after! gptel
  (setq gptel-tools
        (append gptel-tools
                (mapcar (pcase-lambda (`(,name ,fn ,description ,args))
                          (gptel-make-tool :name name :category "emacs"
                                           :description description :args args
                                           :function (my/emacs-tools--safely fn)))
                        my/emacs-tools))))

;;; MCP, for pi and Claude Code

(defconst my/emacs-mcp-script (expand-file-name "~/.local/share/emacs-mcp/emacs-mcp-stdio.sh")
  "Where the clients find the server's script, agents/emacs-mcp.sh.
A fixed path: bootstrap.py's base set registers it with `pi mcp add' and
`claude mcp add', and agents/codex/config.toml names it.  mcp-server-lib's
own, which it runs, goes beside it: that one's path changes with each Emacs
version.")

(defconst my/emacs-mcp-writing-tools
  '("eval_elisp" "open_worktree" "message_worktree" "merge_worktree" "close_worktree")
  "The tools that change something, which clients are told.")

(defmacro my/emacs-mcp--handler (fn)
  "Define FN--mcp: FN with its own arguments and docstring, whose errors
reach the agent as a tool error it can read, not a protocol error.
mcp-server-lib builds a tool's parameters from its handler's arglist and
docstring, so a generic (&rest args) wrapper wouldn't do."
  (let* ((arglist (help-function-arglist fn t))
         (args (remq '&optional arglist)))
    `(defun ,(intern (format "%s--mcp" fn)) ,arglist
       ,(documentation fn t)
       (condition-case err
           (,fn ,@args)
         (error (mcp-server-lib-tool-throw (error-message-string err)))))))

(defun my/emacs-mcp--tool (name fn description)
  "An mcp-server-lib tool entry for NAME, served by FN's --mcp handler."
  (eval `(my/emacs-mcp--handler ,fn) t)
  (list (intern (format "%s--mcp" fn))
        :id name :description description
        :read-only (not (member name my/emacs-mcp-writing-tools))))

(defun my/emacs-mcp--install (source dest)
  "Copy script SOURCE to DEST unless it is there already, the same."
  (unless (and (file-exists-p dest)
               (equal (with-temp-buffer (insert-file-contents source) (buffer-string))
                      (with-temp-buffer (insert-file-contents dest) (buffer-string))))
    (make-directory (file-name-directory dest) t)
    (copy-file source dest t)
    (set-file-modes dest #o755)))

(defun my/emacs-mcp-setup ()
  "Register the tools as MCP server \"emacs\", start it, and put the
client scripts at `my/emacs-mcp-script' if they're missing or outdated."
  (require 'mcp-server-lib)
  (require 'mcp-server-lib-commands)
  (mcp-server-lib-register-server
   :id "emacs" :name "emacs"
   :instructions (concat "Tools into the user's running Emacs: look up functions and variables, read their source, *Messages* and the last backtrace, and evaluate Elisp once the user approves."
                         (when (bound-and-true-p my/worktrees-mcp-tools)
                           " Also lead other agents, each at work in a git worktree with a workspace of its own: open_worktree and the tools beside it.")
                         (when (bound-and-true-p my/notes-mcp-search)
                           " Also search the user's notes, read only: search_notes by meaning, search_org by regular expression."))
   :tools (mapcar (pcase-lambda (`(,name ,fn ,description . ,_)) (my/emacs-mcp--tool name fn description))
                  (append my/emacs-tools
                          ;; lisp/worktrees.el and lisp/open-file.el. Without
                          ;; them, had they failed to load, which was said
                          ;; then, the rest still works.
                          (bound-and-true-p my/worktrees-mcp-tools)
                          (bound-and-true-p my/open-file-mcp-tools)
                          ;; The notes' search, where the machine allows it
                          ;; (lisp/notes-tools.el). symbol-value: if that
                          ;; file failed to load, this fails loudly.
                          (when (bound-and-true-p my/notes-mcp-search)
                            (symbol-value 'my/notes-mcp-tools)))))
  (unless (bound-and-true-p mcp-server-lib--running)
    (mcp-server-lib-start))
  ;; The library's first: the other runs it
  (my/emacs-mcp--install
   (expand-file-name "emacs-mcp-stdio.sh"
                     (file-name-directory (locate-library "mcp-server-lib")))
   (expand-file-name "emacs-mcp-lib.sh" (file-name-directory my/emacs-mcp-script)))
  (my/emacs-mcp--install
   (expand-file-name "../agents/emacs-mcp.sh" (file-truename doom-user-dir))
   my/emacs-mcp-script))

;; Only the daemon serves: a second Emacs would answer for the same clients
(when (daemonp)
  (add-hook 'after-init-hook #'my/emacs-mcp-setup))
