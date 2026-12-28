;;; byte-compile.el --- compile one Elisp file, any warning an error -*- lexical-binding: t; -*-

;; Run (needs Doom installed: its macros must expand as they do for real):
;;   emacs -Q --batch -l doom/test/byte-compile.el OUTPUT-DIR FILE
;; The .elc goes to OUTPUT-DIR, never beside FILE, where Emacs would load it
;; instead of the source. One file per Emacs, so that nothing one file loads
;; hides what another forgot to declare.

(require 'bytecomp)

(defconst my/doom-dir (expand-file-name "~/.config/emacs/")
  "Where Doom is installed.")

(defun my/load-doom-macros ()
  "Load what defines the macros doom/lisp/ uses, and nothing of Doom's config.
Signal an error when a file is missing: without its macros, Doom's calls
would compile as unknown functions."
  (setq user-emacs-directory my/doom-dir)
  (dolist (dir (file-expand-wildcards
                (format "%s.local/straight/build-%s/*" my/doom-dir emacs-version)))
    (add-to-list 'load-path dir))
  (add-to-list 'load-path (concat my/doom-dir "lisp"))
  (require 'doom)
  (require 'use-package)
  (dolist (file '("lisp/doom-modules" "lisp/doom-packages" "lisp/lib/themes"
                  "modules/doom/compat/+use-package" "modules/doom/compat/+keybinds"))
    (load (concat my/doom-dir file) nil t)))

(defun my/byte-compile-strictly (file output-dir)
  "Compile FILE into OUTPUT-DIR and return non-nil when it has no warning."
  (let ((byte-compile-error-on-warn t)
        (byte-compile-dest-file-function
         (lambda (source)
           (expand-file-name (concat (file-name-base source) ".elc") output-dir))))
    (eq t (byte-compile-file file))))

(pcase-let ((`(,output-dir ,file) command-line-args-left))
  (setq command-line-args-left nil)
  (my/load-doom-macros)
  (kill-emacs (if (my/byte-compile-strictly file output-dir) 0 1)))
