;;; lisp/documents.el -*- lexical-binding: t; -*-

;;; Org ────────────────────────────────────────────────────────────────────────
;; Doom turns these prompts off, which lets an untrusted .org file run code via
;; an elisp: link, C-c C-c, or export. Re-enable them; this runs after Doom's
;; org-load-hook setup, so it wins.
(after! org
  (setq org-confirm-babel-evaluate t
        org-link-elisp-confirm-function #'yes-or-no-p))

;; Doom picks maim/scrot/gnome-screenshot, which are X11 tools and capture
;; nothing useful on Wayland. Each session's own tool instead: grim and slurp
;; under Hyprland (./bootstrap.py --hyprland installs them), Spectacle under Plasma.
;; Both block until a region is picked, so org-download-screenshot waits for
;; the file; cancelling leaves none, and nothing is inserted. scrot is still
;; installed only to quiet doom doctor, which checks for it.
(defun my/hyprland-p ()
  "Non-nil in a running Hyprland session.
By its socket directory, not by variables alone: Doom's environment
snapshot (doom env) can carry another session's into this one."
  (when-let* ((signature (getenv "HYPRLAND_INSTANCE_SIGNATURE"))
              (runtime (getenv "XDG_RUNTIME_DIR")))
    (file-directory-p (expand-file-name signature (expand-file-name "hypr" runtime)))))

(defun my/org-download-screenshot (file)
  "Save a screenshot of a region the user picks to FILE.
For `org-download-screenshot-method', decided at each call."
  (cond
   ((and (my/hyprland-p) (executable-find "grim") (executable-find "slurp"))
    ;; slurp prints the region, or fails when Escape cancels it
    (let ((region (with-temp-buffer
                    (and (zerop (call-process "slurp" nil t))
                         (string-trim (buffer-string))))))
      (when region
        (call-process "grim" nil nil nil "-g" region file))))
   ((executable-find "spectacle")
    (call-process "spectacle" nil nil nil
                  "--background" "--nonotify" "--region" "--output" file))
   (t (user-error "No screenshot tool: grim and slurp under Hyprland, spectacle under Plasma"))))

(after! org-download
  (setq org-download-screenshot-method #'my/org-download-screenshot))

;;; LaTeX ──────────────────────────────────────────────────────────────────────
;; Doom picks the first installed viewer from this list and evince comes before
;; pdf-tools by default; keep compiled PDFs (with SyncTeX) inside Emacs.
(defvar +latex-viewers)                 ; Doom's :lang latex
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
