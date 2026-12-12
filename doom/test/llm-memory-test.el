;;; llm-memory-test.el --- tests for doom/lisp/llm-memory.el -*- lexical-binding: t; -*-

;; Run (no Doom, no daemon, no server):
;;   emacs -Q --batch -l doom/test/llm-memory-test.el -f ert-run-tests-batch-and-exit
;; It loads the gptel Doom installed, so the directive shapes are gptel's own.

(require 'ert)

(defconst my/test-dir (file-name-directory (or load-file-name buffer-file-name)))
(dolist (dir (file-expand-wildcards (format "~/.config/emacs/.local/straight/build-%s/*" emacs-version)))
  (add-to-list 'load-path dir t))

;; Doom's macro, reduced to what these files use
(defmacro after! (feature &rest body) `(with-eval-after-load ',feature ,@body))
(defvar org-directory (make-temp-file "memory-test-org" t))
(defvar savehist-save-hook nil)
(load (expand-file-name "../lisp/secrets.el" my/test-dir) nil t)
(load (expand-file-name "../lisp/llm-tools.el" my/test-dir) nil t)
(load (expand-file-name "../lisp/llm-memory.el" my/test-dir) nil t)
(require 'gptel)

(defmacro my/test-with-memory (text &rest body)
  "Run BODY with a fresh memory file holding TEXT (nil: no file)."
  (declare (indent 1))
  `(let ((my/gptel-memory-file (make-temp-file "memory" nil ".org")))
     (unwind-protect
         (progn
           (if ,text
               (with-temp-file my/gptel-memory-file (insert ,text))
             (delete-file my/gptel-memory-file))
           ,@body)
       (when (file-exists-p my/gptel-memory-file)
         (delete-file my/gptel-memory-file)))))

(defun my/test-memory-file ()
  (with-temp-buffer
    (insert-file-contents my/gptel-memory-file)
    (buffer-string)))

;;; remember

(ert-deftest llm-memory-remember-starts-the-file-and-appends ()
  (my/test-with-memory nil
    (with-temp-buffer
      (should (string-match-p "Remembered" (my/gptel-remember "Prefers French\nfor notes")))
      (my/gptel-remember "Works on Lean 4")
      (let ((text (my/test-memory-file)))
        (should (string-prefix-p "#+title: What the models remember" text))
        ;; One line per fact, dated, the newline folded
        (should (string-match-p "^- \\[[0-9-]+\\] Prefers French for notes$" text))
        (should (string-match-p "^- \\[[0-9-]+\\] Works on Lean 4$" text))))))

(ert-deftest llm-memory-remember-refuses-in-a-secret-chat ()
  (my/test-with-memory nil
    (with-temp-buffer
      (setq-local my/gptel-holds-secrets t)
      (should-error (my/gptel-remember "The door code is 1234"))
      (should-not (file-exists-p my/gptel-memory-file)))))

(ert-deftest llm-memory-remember-refuses-when-full ()
  (my/test-with-memory (make-string (1+ my/gptel-memory-max-chars) ?x)
    (with-temp-buffer
      (should-error (my/gptel-remember "One more"))
      (should-not (string-match-p "One more" (my/test-memory-file))))))

(ert-deftest llm-memory-remember-refuses-nothing ()
  (my/test-with-memory nil
    (with-temp-buffer
      (should-error (my/gptel-remember "  \n ")))))

(ert-deftest llm-memory-the-tool-is-registered-and-asks ()
  (let ((tool (seq-find (lambda (tool) (equal (gptel-tool-name tool) "remember"))
                        gptel-tools)))
    (should tool)
    (should (gptel-tool-confirm tool))))

;;; Recall

(ert-deftest llm-memory-added-to-every-directive-shape ()
  (let ((block-re "Facts you remember about the user[^\0]*\n\n- fact one"))
    (let ((new (my/gptel-memory-add "You are helpful." "- fact one")))
      (should (stringp new))
      (should (string-prefix-p "You are helpful.\n\n" new))
      (should (string-match-p block-re new)))
    (let ((new (my/gptel-memory-add (lambda () "From a function.") "- fact one")))
      (should (string-prefix-p "From a function.\n\n" new)))
    (let ((new (my/gptel-memory-add '("System." "user turn" "model turn") "- fact one")))
      (should (string-prefix-p "System.\n\n" (car new)))
      (should (equal (cdr new) '("user turn" "model turn"))))
    (should (string-match-p block-re (my/gptel-memory-add nil "- fact one")))))

(ert-deftest llm-memory-the-transform-sets-the-request-prompt ()
  (my/test-with-memory "- [2026-12-12] Likes dark themes"
    (with-temp-buffer
      (setq-local gptel-system-prompt "Be brief.")
      (my/gptel-memory-transform nil)
      (should (string-match-p "Be brief\\.\n\n[^\0]*Likes dark themes" gptel-system-prompt))))
  ;; No file: the prompt is left as it was
  (my/test-with-memory nil
    (with-temp-buffer
      (setq-local gptel-system-prompt "Be brief.")
      (my/gptel-memory-transform nil)
      (should (equal gptel-system-prompt "Be brief.")))))

(ert-deftest llm-memory-cut-off-at-the-cap-and-says-so ()
  (let ((block (my/gptel-memory-block (make-string (* 2 my/gptel-memory-max-chars) ?x))))
    (should (string-match-p "memory cut off" block))
    (should (< (length block) (+ my/gptel-memory-max-chars 600)))))

(ert-deftest llm-memory-the-transform-is-installed ()
  (should (memq #'my/gptel-memory-transform
                (default-value 'gptel-prompt-transform-functions))))
