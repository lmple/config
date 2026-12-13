;;; project-map-test.el --- tests for doom/lisp/project-map.el -*- lexical-binding: t; -*-

;; Run (no Doom, no daemon; Graphviz and git for the drawing and staleness):
;;   emacs -Q --batch -l doom/test/project-map-test.el -f ert-run-tests-batch-and-exit

(require 'ert)
(require 'cl-lib)

(defconst my/test-dir (file-name-directory (or load-file-name buffer-file-name)))

;; Doom's macro and variable, reduced to what project-map.el uses
(defmacro map! (&rest _) nil)
(defvar doom-user-dir (expand-file-name "../" my/test-dir))
(load (expand-file-name "../lisp/project-map.el" my/test-dir) nil t)

(defconst my/test-cmapx "<map id=\"%3\" name=\"%3\">
<area shape=\"rect\" id=\"node1\" href=\"component:cli\" title=\"Parses &amp; runs\" alt=\"\" coords=\"5,5,77,53\"/>
<area shape=\"poly\" id=\"edge1\" href=\"evidence:src/cli.py:3\" title=\"calls\" alt=\"\" coords=\"78,27,112,29,107,30\"/>
</map>")

(ert-deftest my/project-map-parse-cmapx ()
  (should (equal (my/project-map--parse-cmapx my/test-cmapx)
                 '((:shape "rect" :coords (5 5 77 53) :href "component:cli"
                    :title "Parses & runs")
                   (:shape "poly" :coords (78 27 112 29 107 30)
                    :href "evidence:src/cli.py:3" :title "calls")))))

(ert-deftest my/project-map-scale ()
  "Areas at 96 dpi land on the image as shown, whatever its size."
  (should (= (my/project-map--svg-width "<svg width=\"152pt\" height=\"44pt\"") 152))
  (should-error (my/project-map--svg-width "<svg width=\"100%\""))
  ;; 152 pt are 202.67 px at 96 dpi: shown 405.33 px wide is twice that
  (should (< (abs (- (my/project-map--scale 152 (* 2 (/ 152 0.75))) 2.0)) 1e-9))
  (should (equal (my/project-map--area '(:shape "rect" :coords (5 5 77 53)) 2.0)
                 '(rect (10 . 10) . (154 . 106))))
  (should (equal (my/project-map--area '(:shape "poly" :coords (1 2 3 4)) 0.5)
                 '(poly . [0 1 2 2])))
  (should (equal (my/project-map--area '(:shape "circle" :coords (10 10 4)) 1.0)
                 '(circle (10 . 10) . 4)))
  (should-error (my/project-map--area '(:shape "star" :coords (1)) 1.0)))

(ert-deftest my/project-map-zoom ()
  "+ and - zoom by steps from the window's fit, within bounds; 0 goes back."
  (should (= (my/project-map--zoomed 1.0 1) 1.25))
  (should (= (my/project-map--zoomed 1.25 -1) 1.0))
  (should (= (my/project-map--zoomed 2.0 0) 1.0))
  (should (= (my/project-map--zoomed my/project-map-max-zoom 1) my/project-map-max-zoom))
  (should (= (my/project-map--zoomed my/project-map-min-zoom -1) my/project-map-min-zoom)))

(ert-deftest my/project-map-zoom-commands ()
  "The zoom keys redraw at the new zoom; another view starts fitted again."
  (with-temp-buffer
    (my/project-map-mode)
    (should truncate-lines)             ; a zoomed map scrolls sideways
    (let ((drawn nil))
      (cl-letf (((symbol-function 'my/project-map-redraw)
                 (lambda () (push my/project-map--zoom drawn))))
        (my/project-map-zoom-in)
        (my/project-map-zoom-in)
        (my/project-map-zoom-out)
        (my/project-map-zoom-reset)
        (should (equal (reverse drawn) '(1.25 1.5625 1.25 1.0)))
        (my/project-map-zoom-in)
        (my/project-map--go "core")
        (should (= my/project-map--zoom 1.0))))))

(ert-deftest my/project-map-fit ()
  "The map grows to fill the window, at most twice its size, and shrinks to fit."
  (should (= (my/project-map--fit '(681 . 90) 940 1000) (/ 940.0 681)))
  (should (= (my/project-map--fit '(300 . 90) 940 1000) 2.0))
  (should (= (my/project-map--fit '(1200 . 300) 940 1000) (/ 940.0 1200)))
  (should (= (my/project-map--fit '(400 . 800) 940 400) 0.5)))

(ert-deftest my/project-map-href ()
  (should (equal (my/project-map--href "component:core") '(component . "core")))
  (should (equal (my/project-map--href "evidence:src/a.py:3")
                 '(evidence . "src/a.py:3")))
  (should-error (my/project-map--href "https://example.com")))

(ert-deftest my/project-map-color-args ()
  "Only real colours go to the renderer; its own stand for the rest."
  (should (equal (my/project-map--color-args
                  '(("bg" . "#07080a") ("fg" . "unspecified-fg") ("dim" . nil)
                    ("accent" . "#f74543")))
                 '("--color" "bg=#07080a" "--color" "accent=#f74543"))))

(ert-deftest my/project-map-header ()
  (should (string-prefix-p " demo  ·  the map is up to date"
                           (substring-no-properties (my/project-map--header "demo" nil 0))))
  (should (string-prefix-p " demo › Core  ·  1 file changed since the map"
                           (substring-no-properties (my/project-map--header "demo" "Core" 1))))
  (should (string-match-p "3 files changed" (my/project-map--header "demo" nil 3)))
  (should (string-match-p "isn't in this repo"
                          (my/project-map--header
                           "demo" nil "the map's commit x isn't in this repo"))))

;;; A small project on disk

(defconst my/test-files
  '(("src/cli.py" . "import core\n\ncore.run()\n")
    ("src/core.py" . "def run():\n    save()\n\ndef save():\n    db.write()\n")))

(defconst my/test-model
  "{\"project\": \"demo\", \"commit\": \"COMMIT\", \"summary\": \"A demo.\",
    \"components\": [
      {\"id\": \"cli\", \"name\": \"CLI\", \"role\": \"Parses the command line\",
       \"entry\": true,
       \"modules\": [{\"id\": \"main\", \"path\": \"src/cli.py\", \"role\": \"Entry\"}]},
      {\"id\": \"core\", \"name\": \"Core\", \"role\": \"Does the work\",
       \"modules\": [{\"id\": \"run\", \"path\": \"src/core.py\", \"role\": \"The work\"}]},
      {\"id\": \"db\", \"name\": \"Database\", \"role\": \"Postgres\", \"external\": true}],
    \"links\": [
      {\"from\": \"cli/main\", \"to\": \"core/run\", \"kind\": \"calls\",
       \"evidence\": \"src/cli.py:3\"},
      {\"from\": \"core\", \"to\": \"db\", \"kind\": \"data\", \"evidence\": \"src/core.py:5\"}]}")

(defmacro my/test-with-project (&rest body)
  "Run BODY with `root' a fresh git project holding the files and the model,
committed, the model's commit that one."
  (declare (indent 0))
  `(let* ((root (file-name-as-directory (make-temp-file "project-map" t)))
          (default-directory root))
     (unwind-protect
         (progn
           (dolist (f my/test-files)
             (make-directory (file-name-directory (expand-file-name (car f) root)) t)
             (with-temp-file (expand-file-name (car f) root) (insert (cdr f))))
           (dolist (args '(("init" "-q") ("add" ".")
                           ("-c" "user.name=t" "-c" "user.email=t@t"
                            "commit" "-q" "-m" "init")))
             (apply #'process-lines "git" args))
           (make-directory (expand-file-name "docs" root))
           (with-temp-file (expand-file-name my/project-map-model root)
             (insert (string-replace "COMMIT" (car (process-lines "git" "rev-parse" "HEAD"))
                                     my/test-model)))
           ,@body)
       (delete-directory root t))))

(ert-deftest my/project-map-read-model ()
  (my/test-with-project
    (should (equal (plist-get (my/project-map--read-model root) :project) "demo")))
  (let ((empty (make-temp-file "project-map" t)))
    (unwind-protect
        (should-error (my/project-map--read-model empty) :type 'user-error)
      (delete-directory empty t))))

(ert-deftest my/project-map-changed ()
  "Files changed since the model's commit, committed or not, new ones too."
  (my/test-with-project
    (let ((commit (car (process-lines "git" "rev-parse" "HEAD"))))
      ;; docs/ itself is new since the commit
      (should (= (my/project-map--changed root commit) 1))
      (with-temp-file (expand-file-name "src/cli.py" root) (insert "changed\n"))
      (should (= (my/project-map--changed root commit) 2))
      (should (string-match-p "isn't in this repo"
                              (my/project-map--changed root "0000000"))))))

(ert-deftest my/project-map-draw ()
  "The real renderer draws the view asked for, links laid over it."
  (skip-unless (executable-find "dot"))
  (my/test-with-project
    (let ((drawn (my/project-map--draw root nil '(("bg" . "#000000")) "Mono")))
      (should (string-match-p "<svg width=\"[0-9.]+pt\"" (car drawn)))
      (should (string-match-p "#000000" (car drawn)))
      (should (equal (seq-filter (lambda (h) (string-prefix-p "component:" h))
                                 (mapcar (lambda (a) (plist-get a :href)) (cdr drawn)))
                     '("component:cli" "component:core" "component:db"))))
    (let ((hrefs (mapcar (lambda (a) (plist-get a :href))
                         (cdr (my/project-map--draw root "core" nil nil)))))
      (should (member "file:src/core.py" hrefs))
      (should (member "evidence:src/cli.py:3" hrefs)))
    ;; A model render.py refuses is an error, with its reasons
    (with-temp-file (expand-file-name "src/cli.py" root) (insert ""))
    (should (string-match-p "past the end"
                            (cadr (should-error (my/project-map--draw root nil nil nil)))))))

(ert-deftest my/project-map-follow ()
  (my/test-with-project
    (with-temp-buffer
      (setq my/project-map--root root)
      (let (went docs)
        (cl-letf (((symbol-function 'my/project-map--go) (lambda (id) (setq went id)))
                  ((symbol-function 'my/project-map-docs) (lambda (id) (setq docs id))))
          (my/project-map--follow "component:core")
          (should (equal went "core"))
          ;; The external database says what it is, and goes nowhere
          (setq went nil)
          (my/project-map--follow "component:db")
          (should-not went)
          ;; The component shown opens its docs
          (setq my/project-map--component "core")
          (my/project-map--follow "component:core")
          (should (equal docs "core"))))
      (save-window-excursion
        (my/project-map--follow "evidence:src/core.py:5")
        (should (equal (buffer-file-name) (expand-file-name "src/core.py" root)))
        (should (= (line-number-at-pos) 5))
        (kill-buffer)))))

(ert-deftest my/project-map-docs-position ()
  (with-temp-buffer
    (insert "#+title: Demo\n\n* CLI\n:PROPERTIES:\n:CUSTOM_ID: cli\n:END:\n"
            "* Core\n:PROPERTIES:\n:CUSTOM_ID: core\n:END:\ntext\n")
    (goto-char (my/project-map--docs-position "core"))
    (should (looking-at "\\* Core"))
    (should-not (my/project-map--docs-position "nope"))))

(ert-deftest my/project-map-select ()
  "TAB walks the boxes, not the arrows, and wraps."
  (with-temp-buffer
    (setq my/project-map--areas
          (list (list :id 'a :href "component:cli" :title "CLI")
                (list :id 'b :href "evidence:x:1" :title "calls")
                (list :id 'c :href "file:src/core.py" :title "run")))
    (my/project-map-next)
    (should (= my/project-map--selected 0))
    (my/project-map-next)
    (should (= my/project-map--selected 2))
    (my/project-map-next)
    (should (= my/project-map--selected 0))
    (my/project-map-previous)
    (should (= my/project-map--selected 2))))

;;; project-map-test.el ends here
