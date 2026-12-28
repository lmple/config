;;; lisp/ui.el -*- lexical-binding: t; -*-

;; The look around the colours, whatever the palette (theme/palettes): the
;; font, air around and between the lines, and a mode line kept to the
;; readouts an editor needs, an instrument strip.  Window dividers are
;; Doom's own, 1 px, in the theme's border grey.

;; Doom's own
(defvar doom-font)
(defvar doom-big-font)
(defvar doom-theme)

;; JetBrains Mono: a tall x-height and open shapes, easy to read over
;; hours; Iosevka, tried first, was too narrow and small to read.  Ghostty
;; uses it too (terminal/ghostty/config.ghostty).
(setq doom-font (font-spec :family "JetBrainsMono Nerd Font" :size 14)
      doom-big-font (font-spec :family "JetBrainsMono Nerd Font" :size 22))

(defconst my/ui-frame-padding 12
  "Pixels of background between a frame's edge and its windows.")

;; Air around the windows: every new frame, and the daemon's already open
(add-to-list 'default-frame-alist
             (cons 'internal-border-width my/ui-frame-padding))
(dolist (frame (frame-list))
  (set-frame-parameter frame 'internal-border-width my/ui-frame-padding))

(defconst my/ui-line-spacing 0.1
  "Extra space between lines where text is read, as a fraction of a line.")

(defun my/ui-line-spacing-h ()
  "Give the current buffer `my/ui-line-spacing'."
  (setq-local line-spacing my/ui-line-spacing))

;; Where text is read, not everywhere: a terminal sizes its rows from the
;; line height, and ghostel's would no longer fill its window
(dolist (hook '(prog-mode-hook text-mode-hook conf-mode-hook))
  (add-hook hook #'my/ui-line-spacing-h))

;; The mode line as an instrument strip: the accent bar, the mode's icon, the
;; buffer and its state, the position, the branch (config.el), diagnostics
;; and LSP.  No clock or battery, which Waybar shows, no minor modes, and the
;; encoding only when it isn't UTF-8 with LF.
(after! doom-modeline
  (setq doom-modeline-height 26
        doom-modeline-bar-width 4
        doom-modeline-major-mode-icon t
        doom-modeline-buffer-state-icon t
        doom-modeline-buffer-encoding 'nondefault
        doom-modeline-minor-modes nil
        doom-modeline-env-version nil
        doom-modeline-lsp t
        doom-modeline-time nil
        doom-modeline-battery nil))

;; An unsaved buffer is marked in the cursor's colour, amber in orbital,
;; re-read on every theme load
(custom-set-faces!
  `(doom-modeline-buffer-modified :foreground ,(face-background 'cursor nil t)
                                  :weight bold))
