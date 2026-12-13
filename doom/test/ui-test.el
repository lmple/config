;;; ui-test.el --- tests for doom/lisp/ui.el -*- lexical-binding: t; -*-

;; Run (no Doom, no daemon):
;;   emacs -Q --batch -l doom/test/ui-test.el -f ert-run-tests-batch-and-exit

(require 'ert)

(defconst my/test-dir (file-name-directory (or load-file-name buffer-file-name)))

;; Doom's macros and variables, reduced to what ui.el uses
(defmacro after! (feature &rest body) `(with-eval-after-load ',feature ,@body))
(defvar my/test-faces nil "The face specs ui.el gave `custom-set-faces!'.")
(defmacro custom-set-faces! (&rest specs) `(setq my/test-faces (list ,@specs)))
(defvar doom-font nil)
(defvar doom-big-font nil)
(load (expand-file-name "../lisp/ui.el" my/test-dir) nil t)

(ert-deftest my/ui-font-is-jetbrains-mono ()
  ;; A font-spec's family reads back as a symbol
  (should (equal (symbol-name (font-get doom-font :family)) "JetBrainsMono Nerd Font"))
  (should (= (font-get doom-font :size) 14))
  (should (equal (symbol-name (font-get doom-big-font :family)) "JetBrainsMono Nerd Font")))

(ert-deftest my/ui-new-frames-get-padding ()
  (should (equal (alist-get 'internal-border-width default-frame-alist)
                 my/ui-frame-padding)))

(ert-deftest my/ui-line-spacing-where-text-is-read ()
  (dolist (hook '(prog-mode-hook text-mode-hook conf-mode-hook))
    (should (memq #'my/ui-line-spacing-h (symbol-value hook))))
  (with-temp-buffer
    (prog-mode)
    (should (equal line-spacing my/ui-line-spacing)))
  ;; A mode outside them, as a terminal's, keeps the default
  (with-temp-buffer
    (fundamental-mode)
    (should-not line-spacing)))

(ert-deftest my/ui-mode-line-is-an-instrument-strip ()
  (defvar doom-modeline-time)
  (defvar doom-modeline-battery)
  (defvar doom-modeline-minor-modes)
  (defvar doom-modeline-buffer-encoding)
  (defvar doom-modeline-height)
  (provide 'doom-modeline)
  (should (= doom-modeline-height 26))
  (should-not doom-modeline-time)
  (should-not doom-modeline-battery)
  (should-not doom-modeline-minor-modes)
  (should (eq doom-modeline-buffer-encoding 'nondefault)))

(ert-deftest my/ui-modified-mark-follows-the-cursor ()
  (let ((spec (assq 'doom-modeline-buffer-modified my/test-faces)))
    (should spec)
    (should (equal (plist-get (cdr spec) :foreground)
                   (face-background 'cursor nil t)))))

;;; ui-test.el ends here
