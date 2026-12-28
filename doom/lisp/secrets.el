;;; lisp/secrets.el -*- lexical-binding: t; -*-

;;; Secrets ────────────────────────────────────────────────────────────────────
;; Notes in ~/org/secrets are saved as *.org.gpg, encrypted to my GPG key, and
;; only the local model may read them (lisp/llm-tools.el; README, "Secrets").
;; epa already keeps auto-save off for them, Doom's undo-fu-session skips .gpg
;; files, and backups and lockfiles are off. This file closes the other ways
;; their plaintext could end up on disk or with Claude Code:
;; - no plaintext file is ever written into the directory;
;; - text copied from them isn't saved with the kill ring and registers;
;; - claude-code-ide neither sends them nor opens them for Claude.
;; Claude Code's own tools are kept out by agents/hooks/secrets-guard.sh.

(defvar org-directory)
;; epg loads later
(defvar epg-pinentry-mode)
(declare-function epg-list-keys "epg")
(declare-function epg-key-sub-key-list "epg")
(declare-function epg-sub-key-fingerprint "epg")
;; The advice at the end, defined once claude-code-ide loads
(declare-function claude-code-ide-mcp-handle-open-file@my/secrets "secrets")
(declare-function claude-code-ide-mcp-imenu-list-symbols@my/secrets "secrets")
(declare-function claude-code-ide-mcp-treesit-info@my/secrets "secrets")
(declare-function claude-code-ide-mcp-xref-find-references@my/secrets "secrets")
(declare-function claude-code-ide-mcp-xref-find-apropos@my/secrets "secrets")

(defconst my/secrets-dir
  (file-name-as-directory (expand-file-name "secrets" org-directory))
  "Where the encrypted notes live.
Keep in sync with SECRETS_DIR in agents/hooks/secrets-guard.sh.")

(defvar my/secrets-recipient nil
  "The GPG key the notes are encrypted to: a fingerprint, key id or email.
Nil means the only secret key in the keyring.  Set it in extra_config.el
on a machine with several.")

;; Ask for the passphrase in the minibuffer, not in a pinentry window.
(setq epg-pinentry-mode 'loopback)

(defun my/secrets-file-p (file)
  "Non-nil if FILE, an absolute or ~ path, is `my/secrets-dir' or inside it.
Symlinks are resolved, so a link into the directory counts too.  A remote
FILE is never one, and isn't resolved, since that opens a connection."
  (and (not (file-remote-p file))
       (string-prefix-p (file-truename my/secrets-dir)
                        (file-name-as-directory (file-truename file)))))

(defun my/secrets-buffer-p (&optional buffer)
  "Non-nil if BUFFER (by default the current one) holds decrypted text.
That is, it visits a file in `my/secrets-dir' or any file epa decrypts."
  (let ((buffer (or buffer (current-buffer))))
    (when-let* ((file (buffer-file-name (or (buffer-base-buffer buffer) buffer))))
      (or (epa-file-name-p file) (my/secrets-file-p file)))))

;;; Encrypt to the key, never with a passphrase

(defun my/secrets--recipient ()
  "Return `my/secrets-recipient', or the only secret key's fingerprint.
Signal an error when there is no secret key, or several and no choice."
  (require 'epg)
  (or my/secrets-recipient
      (pcase (epg-list-keys (epg-make-context) nil t)
        ('nil (user-error "No GPG secret key to encrypt %s to (README, \"Secrets\")"
                          my/secrets-dir))
        (`(,key) (epg-sub-key-fingerprint (car (epg-key-sub-key-list key))))
        (_ (user-error "Several GPG secret keys: set `my/secrets-recipient' in extra_config.el")))))

(defun my/secrets-set-recipient-h ()
  "Encrypt a note in `my/secrets-dir' to the key, without asking.
epa would otherwise pop up its key list, where picking no key means
symmetric encryption.  Set before every save, since a major mode change
or a revert clears buffer-local variables."
  (when (and buffer-file-name
             (my/secrets-file-p buffer-file-name)
             (epa-file-name-p buffer-file-name))
    (setq-local epa-file-encrypt-to (list (my/secrets--recipient)))))
(add-hook 'before-save-hook #'my/secrets-set-recipient-h)

;;; No plaintext in the directory

(defun my/secrets--check-target (file)
  "Signal an error if writing FILE would put plaintext in `my/secrets-dir'.
A name epa encrypts is fine; so is a directory, or a remote FILE."
  (when (and (stringp file)
             (my/secrets-file-p file)
             (not (epa-file-name-p file))
             (not (file-directory-p file)))
    (user-error "%s would be plain text in %s; name it *.gpg so it is encrypted"
                (abbreviate-file-name file) (abbreviate-file-name my/secrets-dir))))

(defun my/secrets--copy-target (file newname)
  "The file `copy-file' or `rename-file' would create for FILE at NEWNAME."
  (if (or (directory-name-p newname) (file-directory-p newname))
      (expand-file-name (file-name-nondirectory (directory-file-name file)) newname)
    newname))

;; Saving, org-attach, org-download and exports all end in write-region; epa's
;; own write uses the .gpg name, so it passes.
(define-advice write-region (:before (_start _end filename &rest _) my/secrets)
  (my/secrets--check-target filename))
(define-advice copy-file (:before (file newname &rest _) my/secrets)
  (my/secrets--check-target (my/secrets--copy-target file newname)))
(define-advice rename-file (:before (file newname &rest _) my/secrets)
  (my/secrets--check-target (my/secrets--copy-target file newname)))

;;; Copies stay out of the history file

;; Doom's savehist writes kill-ring and register-alist to disk. Text copied or
;; cut from a secret buffer is tagged, and the tagged entries are left out
;; when the file is written; the session keeps them.
(define-advice filter-buffer-substring (:filter-return (text) my/secrets)
  (if (and (stringp text) (my/secrets-buffer-p))
      (propertize text 'my/secret t)
    text))
;; Yanked text loses the tag, so other buffers don't carry it around.
(add-to-list 'yank-excluded-properties 'my/secret)

(defun my/secrets--tagged-p (value)
  "Non-nil if VALUE is a string with text copied from a secret buffer."
  (and (stringp value)
       (text-property-not-all 0 (length value) 'my/secret nil value)))

(defun my/secrets-drop-from-savehist-h ()
  "Leave tagged kills and text registers out of the savehist file.
savehist runs its hook in the buffer it writes from, so the local values
change only what is written.  Depth -100 runs it before Doom's hook that
strips text properties, tags included."
  (setq-local kill-ring (seq-remove #'my/secrets--tagged-p kill-ring))
  (setq-local register-alist
              (seq-remove (lambda (entry) (my/secrets--tagged-p (cdr entry)))
                          register-alist)))
(add-hook 'savehist-save-hook #'my/secrets-drop-from-savehist-h -100)

;; File names can say a lot too: keep them out of the recent files and the
;; saved cursor positions.
(after! recentf
  (add-to-list 'recentf-exclude #'my/secrets-file-p))
(after! saveplace
  (setq save-place-ignore-files-regexp
        (concat "\\`" (regexp-quote my/secrets-dir) "\\|"
                save-place-ignore-files-regexp)))

;; No checkers: claude-code-ide's getDiagnostics hands their messages to
;; Claude, and they can quote the text.
(defun my/secrets-no-checker-h (mode)
  "Turn MODE off again if it was just turned on in a secret buffer."
  (when (and (symbol-value mode) (my/secrets-buffer-p))
    (funcall mode -1)))
(add-hook 'flycheck-mode-hook (lambda () (my/secrets-no-checker-h 'flycheck-mode)))
(add-hook 'flymake-mode-hook (lambda () (my/secrets-no-checker-h 'flymake-mode)))

;;; claude-code-ide

(defun my/secrets--refuse-for-agents (file)
  "Signal an error if FILE is encrypted or in `my/secrets-dir'.
The error is the tool's answer to Claude."
  (when (and (stringp file) (not (string-empty-p file))
             (let ((file (expand-file-name file)))
               (or (epa-file-name-p file) (my/secrets-file-p file))))
    (error "%s is for the local model only" file)))

;; Opening a file decrypts it while gpg-agent holds the passphrase, and the
;; tools then answer with its headings or text. Selection and current-file
;; updates would send what is on screen.
(after! claude-code-ide-mcp
  (advice-add 'claude-code-ide-mcp--track-selection :before-until #'my/secrets-buffer-p)
  (advice-add 'claude-code-ide-mcp--track-active-buffer :before-until #'my/secrets-buffer-p))
(after! claude-code-ide-mcp-handlers
  (define-advice claude-code-ide-mcp-handle-open-file (:before (arguments &rest _) my/secrets)
    (my/secrets--refuse-for-agents (alist-get 'filePath arguments))))
(after! claude-code-ide-emacs-tools
  (define-advice claude-code-ide-mcp-imenu-list-symbols (:before (file &rest _) my/secrets)
    (my/secrets--refuse-for-agents file))
  (define-advice claude-code-ide-mcp-treesit-info (:before (file &rest _) my/secrets)
    (my/secrets--refuse-for-agents file))
  (define-advice claude-code-ide-mcp-xref-find-references (:before (_identifier file) my/secrets)
    (my/secrets--refuse-for-agents file))
  (define-advice claude-code-ide-mcp-xref-find-apropos (:before (_pattern file) my/secrets)
    (my/secrets--refuse-for-agents file)))
