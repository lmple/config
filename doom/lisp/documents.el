;;; lisp/documents.el -*- lexical-binding: t; -*-

;;; Org ────────────────────────────────────────────────────────────────────────
;; Doom turns these prompts off, which lets an untrusted .org file run code via
;; an elisp: link, C-c C-c, or export. Re-enable them; this runs after Doom's
;; org-load-hook setup, so it wins.
(after! org
  (setq org-confirm-babel-evaluate t
        org-link-elisp-confirm-function #'yes-or-no-p))

;; Doom picks maim/scrot/gnome-screenshot, which are X11 tools and capture
;; nothing useful on KDE Wayland. Spectacle's background region mode blocks
;; until a region is selected, so org-download-screenshot waits for the file.
;; scrot is still installed only to quiet doom doctor, which checks for it.
(after! org-download
  (when (executable-find "spectacle")
    (setq org-download-screenshot-method "spectacle --background --nonotify --region --output %s")))

;;; LaTeX ──────────────────────────────────────────────────────────────────────
;; Doom picks the first installed viewer from this list and evince comes before
;; pdf-tools by default; keep compiled PDFs (with SyncTeX) inside Emacs.
(setq +latex-viewers '(pdf-tools))

;; Org's default sends .pdf to the system app, bypassing pdf-tools.
(after! org
  (setf (alist-get "\\.pdf\\'" org-file-apps nil nil #'equal) 'emacs))

;;; Markdown ───────────────────────────────────────────────────────────────────
;; Doom's ligatures module covers code modes only, so README.md showed `->'
;; and `!=' as two characters. Markdown gets arrows and comparisons, which
;; are code there; not the rest of Doom's list, since the font would also
;; join Markdown's own syntax (`**', `##', `---' rules and tables).
;; gfm-mode derives from markdown-mode, so it's covered too.
(after! ligature
  (ligature-set-ligatures
   'markdown-mode
   '("->" "<-" "=>" "<=" ">=" "==" "!=" "===" "!==" "::" ":="
     "->>" "<<-" "<->" "<=>" "==>" "<==" "...")))
