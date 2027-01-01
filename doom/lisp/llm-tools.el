;;; lisp/llm-tools.el -*- lexical-binding: t; -*-

;; Tools let the local model look around on its own. Reading never asks;
;; writing asks before every call (gptel's `:confirm'). Because reading never
;; asks, a prompt injected into any file or note the model reads could ask
;; for credentials, so no tool touches remote files or the paths below.
;; The one exception is `my/secrets-dir' (lisp/secrets.el): the encrypted
;; notes are there for the local model, so the tools decrypt them, read
;; only, and only while the request's backend is the local llama-server.

(defvar org-directory)
(declare-function doom-project-root "lib/projects")
;; gptel loads later
(declare-function gptel-backend-name "gptel-request")
(declare-function gptel-backend-host "gptel-request")
;; lisp/secrets.el and lisp/llm.el, loaded first
(defvar my/secrets-dir)
(defvar my/gptel-llama-host)
(declare-function my/secrets-file-p "secrets")
(declare-function my/secrets-buffer-p "secrets")

(defconst my/gptel-tool-max-chars 32000
  "Cap on text a tool returns, ~8k tokens: half the 16k context window.")

(defconst my/gptel-tool-denied-paths
  '("~/.ssh/" "~/.gnupg/" "~/.password-store/" "~/.aws/"
    "~/.config/llama-server/" "~/.extra_config" "~/.authinfo" "~/.netrc"
    ;; The agents' logins, and the desktop keyring's stored passwords
    "~/.claude/" "~/.codex/auth.json" "~/.pi/agent/auth.json"
    ;; What pi's local model was told, as plain text
    "~/.pi/agent/sessions/"
    "~/.local/share/keyrings/"
    ;; The logins of the tools used at work
    "~/.config/gh/" "~/.npmrc" "~/.docker/config.json" "~/.kube/"
    "~/.git-credentials" "~/.config/git/credentials" "~/.pypirc"
    "~/.cargo/credentials.toml" "~/.azure/" "~/.config/gcloud/"
    ;; Windows' drive under WSL
    "/mnt/c/")
  "Files, and directories (ending in /), that the tools refuse.
They hold keys and credentials.  The same as DENIED_PATHS in
agents/pi/extensions/lib/paths.ts, which gives pi on the local model the
same rules: installer/tests/test_protected_paths.py fails when they differ.")

(defconst my/gptel-tool-denied-regexp
  "\\.\\(gpg\\|age\\)\\'\\|\\(?:\\`\\|/\\)\\.env\\(?:\\.[^/]*\\)?\\'"
  "File names the tools refuse: encrypted files, and .env ones.
Emacs decrypts .gpg files as it reads them when gpg-agent has the
passphrase cached, so the model would get the plaintext.  A .env file
holds a project's keys.  The same names as the agents' guards refuse:
agents/test/secret-paths.json.")

(defun my/gptel-local-p ()
  "Non-nil if the current buffer's gptel backend is the local llama-server.
Tools run in the buffer that sent the request (`gptel--handle-tool-use'),
so this is where their answer goes."
  (and (bound-and-true-p gptel-backend)
       (equal (gptel-backend-name gptel-backend) "llama-cpp")
       (equal (gptel-backend-host gptel-backend) my/gptel-llama-host)))

(defun my/gptel-tool-denied-p (file)
  "Non-nil if FILE, an absolute local path, is one the tools refuse.
Symlinks are resolved first, so a link into ~/.ssh is refused too.
`my/secrets-dir' is refused unless the backend is the local one."
  (let ((true (file-truename file)))
    (if (my/secrets-file-p true)
        (not (my/gptel-local-p))
      (or (string-match-p my/gptel-tool-denied-regexp true)
          (seq-some (lambda (denied)
                      (let ((target (file-truename (expand-file-name denied))))
                        (if (directory-name-p denied)
                            (string-prefix-p (file-name-as-directory target)
                                             (file-name-as-directory true))
                          (string= target true))))
                    my/gptel-tool-denied-paths)))))

(defun my/gptel-tool-path (path &optional root)
  "Expand PATH against ROOT, by default the project root or `default-directory'.
Signal an error for a remote path, since TRAMP would open a connection,
and for one `my/gptel-tool-denied-p' refuses."
  (let ((root (or root (doom-project-root) default-directory)))
    ;; Check before expanding: TRAMP connects to expand a remote ~.
    (when (or (file-remote-p path) (file-remote-p root))
      (error "Remote paths are off limits: %s" path))
    (let ((file (expand-file-name path root)))
      (when (my/gptel-tool-denied-p file)
        (if (my/secrets-file-p file)
            (error "%s is for the local model only, and this backend isn't it" file)
          (error "%s holds credentials and is off limits" file)))
      ;; The answer lands in this chat, so from now on it holds secret text
      (when (my/secrets-file-p file)
        (setq-local my/gptel-holds-secrets t))
      file)))

(defvar-local my/gptel-holds-secrets nil
  "Non-nil in a chat that a tool gave text from `my/secrets-dir'.
Its later requests must go to the local backend too.  Permanent, so a
major mode change doesn't forget it.")
(put 'my/gptel-holds-secrets 'permanent-local t)

(defun my/gptel-insert-file (file)
  "Insert FILE's text, decrypted if it is in `my/secrets-dir'.
No other file handler runs, so nothing else gets decrypted, decompressed
or fetched over the network, whatever the checks missed."
  (let ((file-name-handler-alist
         (when (my/secrets-file-p file)
           (seq-filter (lambda (handler) (eq (cdr handler) 'epa-file-handler))
                       file-name-handler-alist))))
    (insert-file-contents file)))

(defun my/gptel-search-secrets (pattern)
  "Search the decrypted notes in `my/secrets-dir' for PATTERN with ripgrep.
rg can't read them on disk, so each one is decrypted in Emacs and handed to
rg on stdin; call-process-region passes it through a temporary file at
worst, in /tmp, which is RAM here.  Return path:line:text matches."
  (let* ((dir (my/gptel-tool-path my/secrets-dir))
         (matches
          (seq-keep
           (lambda (file)
             (with-temp-buffer
               (my/gptel-insert-file file)
               (pcase (call-process-region
                       nil nil "rg" t t nil
                       "--no-config" "--line-number" "--color=never"
                       "--max-columns=300" "--smart-case" "-e" pattern "-")
                 ;; rg has no name for stdin, so put the file's in front
                 (0 (mapconcat (lambda (line) (concat file ":" line "\n"))
                               (string-lines (buffer-string) t)))
                 (1 nil)
                 (_ (error "rg failed: %s" (buffer-string))))))
           (directory-files-recursively dir "\\.gpg\\'"))))
    (if matches
        (my/gptel-tool-cap (string-join matches))
      (format "No matches for %s in %s" pattern dir))))

(defun my/gptel-tool-cap (text)
  "Return TEXT cut to `my/gptel-tool-max-chars', saying so when cut."
  (if (<= (length text) my/gptel-tool-max-chars)
      text
    (concat (substring text 0 my/gptel-tool-max-chars)
            (format "\n[cut off: showing the first %d of %d characters]"
                    my/gptel-tool-max-chars (length text)))))

(defun my/gptel-tool-safely (fn)
  "Wrap FN so an error comes back to the model as text it can react to.
Otherwise a missing file would abort the whole request."
  (lambda (&rest args)
    (condition-case err
        (apply fn args)
      (error (format "Error: %s" (error-message-string err))))))

(defun my/gptel-denied-inside (target)
  "Return the denied path that rg would read when searching TARGET, or nil.
`my/gptel-tool-denied-p' only looks at TARGET itself.  One under a hidden
directory of TARGET doesn't count: rg skips those, so ~ can be searched,
but not ~/.config, which holds llama-server's key."
  (let ((root (file-name-as-directory (file-truename target))))
    (seq-find (lambda (denied)
                (let ((path (file-truename (expand-file-name denied))))
                  (and (string-prefix-p root path)
                       (file-exists-p path)
                       (not (string-match-p "\\(?:\\`\\|/\\)\\."
                                            (substring path (length root)))))))
              my/gptel-tool-denied-paths)))

(defun my/gptel-rg (pattern target &rest flags)
  "Search TARGET for PATTERN with ripgrep, adding FLAGS.
Return matches as path:line:text, capped by `my/gptel-tool-cap'.
Signal an error when that would read a denied path inside TARGET."
  (when-let* ((inside (my/gptel-denied-inside target)))
    (error "Searching %s would read %s, which holds credentials: search a narrower directory"
           target inside))
  (with-temp-buffer
    (pcase (apply #'call-process "rg" nil t nil
                  ;; rg drops the path for a single file unless asked, so
                  ;; force path:line:text. --no-config: searching ~ stays out
                  ;; of ~/.ssh and the other denied dirs only because rg skips
                  ;; hidden ones, which a ripgreprc with --hidden would undo.
                  (append '("--no-config" "--with-filename" "--line-number"
                            "--color=never" "--max-columns=300")
                          flags (list "-e" pattern target)))
      (0 (my/gptel-tool-cap (buffer-string)))
      (1 (format "No matches for %s in %s" pattern target))
      (_ (format "Error: rg failed: %s" (buffer-string))))))

(after! gptel
  (setq gptel-tools
        (list
         (gptel-make-tool
          :name "read_file"
          :category "local"
          :description "Return the text of a file. Relative paths are resolved
against the current project root. Long files are cut off."
          :args '((:name "path" :type string
                   :description "Path of the file to read"))
          :function
          (my/gptel-tool-safely
           (lambda (path)
             (let ((file (my/gptel-tool-path path)))
               (with-temp-buffer
                 (my/gptel-insert-file file)
                 (my/gptel-tool-cap (buffer-string)))))))

         (gptel-make-tool
          :name "list_directory"
          :category "local"
          :description "List the entries of a directory, one per line;
directories end with /. Relative paths are resolved against the project root."
          :args '((:name "path" :type string
                   :description "Directory to list, e.g. \".\" for the project root"))
          :function
          (my/gptel-tool-safely
           (lambda (path)
             (let* ((dir (file-name-as-directory (my/gptel-tool-path path)))
                    (entries (directory-files
                              dir nil directory-files-no-dot-files-regexp)))
               (if (null entries)
                   (format "%s is empty" dir)
                 (mapconcat (lambda (f)
                              (if (file-directory-p (concat dir f))
                                  (concat f "/")
                                f))
                            entries "\n"))))))

         (gptel-make-tool
          :name "search_project"
          :category "local"
          :description "Search files for a regular expression with ripgrep and
return matching lines as path:line:text. Searches the project root unless a
path is given."
          :args '((:name "pattern" :type string
                   :description "Regular expression (ripgrep syntax)")
                  (:name "path" :type string :optional t
                   :description "Directory or file to search instead of the project root"))
          :function
          (my/gptel-tool-safely
           (lambda (pattern &optional path)
             (my/gptel-rg pattern (my/gptel-tool-path (or path "."))))))

         ;; search_project follows the current project, so from a code repo it
         ;; can't reach the notes; this one always searches `org-directory'.
         (gptel-make-tool
          :name "search_org"
          :category "local"
          :description (format "Search the user's org notes in %s for a regular
expression with ripgrep. Only .org and .org_archive files are searched, and the
match ignores case unless the pattern has a capital letter. Returns matching
lines as path:line:text with absolute paths, which read_file accepts as is."
                               (abbreviate-file-name
                                (expand-file-name org-directory)))
          :args '((:name "pattern" :type string
                   :description "Regular expression (ripgrep syntax)")
                  (:name "path" :type string :optional t
                   :description "Subdirectory or file of the notes to search instead of all of them, relative to the notes directory"))
          :function
          (my/gptel-tool-safely
           (lambda (pattern &optional path)
             ;; Notes are prose, so lowercase patterns should match any case;
             ;; the org type keeps attachments and exports out of the results.
             (my/gptel-rg pattern (my/gptel-tool-path (or path ".") org-directory)
                          "--smart-case" "--type=org"))))

         ;; search_org can't see these: rg reads the files encrypted.
         (gptel-make-tool
          :name "search_secrets"
          :category "local"
          :description (format "Search the user's private notes in %s for a
regular expression (ripgrep syntax). search_org doesn't cover them. The match
ignores case unless the pattern has a capital letter. Returns matching lines
as path:line:text with absolute paths, which read_file accepts as is."
                               (abbreviate-file-name my/secrets-dir))
          :args '((:name "pattern" :type string
                   :description "Regular expression (ripgrep syntax)"))
          :function
          (my/gptel-tool-safely #'my/gptel-search-secrets))

         (gptel-make-tool
          :name "list_buffers"
          :category "local"
          :description "List the buffers open in Emacs, one per line, with the
file each one visits, if any."
          :args nil
          :function
          (my/gptel-tool-safely
           (lambda ()
             (mapconcat (lambda (b)
                          (if-let* ((file (buffer-file-name b)))
                              (format "%s\t%s" (buffer-name b) file)
                            (buffer-name b)))
                        ;; A leading space marks Emacs's internal buffers.
                        (seq-remove (lambda (b)
                                      (string-prefix-p " " (buffer-name b)))
                                    (buffer-list))
                        "\n"))))

         (gptel-make-tool
          :name "read_buffer"
          :category "local"
          :description "Return the current text of an Emacs buffer, including
unsaved changes. Use list_buffers to find buffer names."
          :args '((:name "name" :type string :description "Buffer name"))
          :function
          (my/gptel-tool-safely
           (lambda (name)
             (let ((buffer (or (get-buffer name)
                               (error "No buffer named %s" name))))
               ;; A buffer visiting a .gpg file holds its decrypted text.
               (when-let* ((file (buffer-file-name buffer))
                           ((not (file-remote-p file)))
                           ((my/gptel-tool-denied-p file)))
                 (error "Buffer %s visits %s, which is off limits" name file))
               (when (my/secrets-buffer-p buffer)
                 (setq-local my/gptel-holds-secrets t))
               (with-current-buffer buffer
                 (my/gptel-tool-cap
                  (buffer-substring-no-properties (point-min) (point-max))))))))

         (gptel-make-tool
          :name "write_file"
          :category "local"
          :confirm t
          :description "Create or overwrite a file with the given content,
creating parent directories as needed. Relative paths are resolved against the
project root. The user is asked to approve every call."
          :args '((:name "path" :type string :description "Path of the file to write")
                  (:name "content" :type string :description "Full new content of the file"))
          :function
          (my/gptel-tool-safely
           (lambda (path content)
             (let ((file (my/gptel-tool-path path)))
               (when (my/secrets-file-p file)
                 (error "%s is read only for the model" my/secrets-dir))
               (make-directory (file-name-directory file) t)
               (write-region content nil file nil 'silent)
               ;; Refresh an unmodified buffer visiting the file, so Emacs
               ;; doesn't keep showing the old text.
               (when-let* ((buffer (get-file-buffer file)))
                 (with-current-buffer buffer
                   (unless (buffer-modified-p)
                     (revert-buffer t t t))))
               (format "Wrote %d characters to %s" (length content) file))))))))

;; The tools above are one way in; a chat sent from a secret buffer, with one
;; in its context, or holding what a tool read from one, is the other.
;; Another backend picked in the menu would get the decrypted text, so the
;; request is refused instead.
(defun my/gptel-context-secret-p (entry)
  "Non-nil if ENTRY of `gptel-context' is a secret buffer or file.
An entry is a buffer, a file name, or either one consed to a spec."
  (let ((source (if (consp entry) (car entry) entry)))
    (cond ((bufferp source) (my/secrets-buffer-p source))
          ((stringp source)
           (let ((file (expand-file-name source)))
             (or (epa-file-name-p file) (my/secrets-file-p file)))))))

(defun my/gptel-chat-secret-p ()
  "Non-nil if the current chat holds text from `my/secrets-dir'.
That is, a tool gave it some, it is a secret buffer, or a secret buffer or
file is in its context."
  (or my/gptel-holds-secrets
      (my/secrets-buffer-p)
      (seq-some #'my/gptel-context-secret-p (bound-and-true-p gptel-context))))

(define-advice gptel-request (:before (&optional _prompt &rest keys) my/secrets)
  (let ((buffer (or (plist-get keys :buffer) (current-buffer))))
    (with-current-buffer buffer
      (when (and (not (my/gptel-local-p)) (my/gptel-chat-secret-p))
        (user-error "This chat holds text from %s, which is for the local model only; pick llama-cpp in gptel's menu"
                    (abbreviate-file-name my/secrets-dir))))))
