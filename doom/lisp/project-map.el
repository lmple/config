;;; lisp/project-map.el -*- lexical-binding: t; -*-

;; C-c o m: the project's architecture as a map you click through, in the
;; spirit of Light Table.  The document-project skill
;; (agents/skills/document-project) has an agent write the project's model,
;; docs/architecture.json; its render.py draws it, here in the theme's
;; colours, with Graphviz's clickable areas (cmapx) laid over the picture as
;; an image map.  A component opens its modules, a module its file, an arrow
;; the line that proves the link; the header says how far the code has
;; moved since the map was made.

(require 'cl-lib)
(require 'json)
(require 'project)
(require 'seq)
(require 'xml)

(defvar my/project-map-renderer
  (expand-file-name "../agents/skills/document-project/render.py"
                    (file-truename doom-user-dir))
  "The skill's renderer, in the repo this config directory links into.")

(defconst my/project-map-model "docs/architecture.json"
  "Where a project keeps its model, from its root.")

(defconst my/project-map-docs "docs/architecture.org"
  "Where a project keeps its architecture docs, from its root.")

;; Buffer-local state of a map buffer
(defvar-local my/project-map--root nil "The project's root directory.")
(defvar-local my/project-map--component nil
  "The component whose modules are shown, or nil for the overview.")
(defvar-local my/project-map--areas nil
  "The drawn areas, as plists: :id (the image map's), :href, :title.")
(defvar-local my/project-map--selected nil
  "Index in `my/project-map--areas' of the box TAB selected, or nil.")
(defvar-local my/project-map--zoom 1.0
  "How much bigger than its fit in the window the map is drawn.")

;;; Pure parts

(defun my/project-map--parse-cmapx (text)
  "Return the areas of Graphviz cmapx TEXT, as plists in its order.
Each has :shape (\"rect\", \"poly\" or \"circle\"), :coords (numbers),
:href and :title."
  (let ((areas nil) (start 0))
    (while (string-match "<area \\([^>]*\\)/>" text start)
      (let ((attrs (match-string 1 text)))
        (setq start (match-end 0))
        (cl-flet ((attr (name)
                    (and (string-match (format "%s=\"\\([^\"]*\\)\"" name) attrs)
                         (xml-substitute-special (match-string 1 attrs)))))
          (push (list :shape (attr "shape")
                      :coords (mapcar #'string-to-number
                                      (split-string (attr "coords") ","))
                      :href (attr "href")
                      :title (or (attr "title") ""))
                areas))))
    (nreverse areas)))

(defun my/project-map--svg-width (svg)
  "Return the width of SVG, Graphviz's text, in points."
  (if (string-match "<svg width=\"\\([0-9.]+\\)pt\"" svg)
      (string-to-number (match-string 1 svg))
    (error "No width in points in the SVG")))

(defun my/project-map--scale (svg-width shown-width)
  "Return the factor from cmapx coordinates to the shown image's pixels.
Graphviz writes the areas at 96 dpi and the SVG's size in points, at 72:
SVG-WIDTH points shown SHOWN-WIDTH pixels wide."
  (/ (float shown-width) (* svg-width (/ 96.0 72))))

(defconst my/project-map-max-scale 2.0
  "The most a map grows to fill its window; past that its text gets coarse.")

(defun my/project-map--fit (size width height)
  "Return the scale at which an image of SIZE, (W . H) pixels, fits in
WIDTH by HEIGHT pixels, growing at most `my/project-map-max-scale'."
  (min my/project-map-max-scale
       (/ (float width) (car size))
       (/ (float height) (cdr size))))

(defconst my/project-map-zoom-step 1.25
  "The factor one press of + or - zooms by.")

(defconst my/project-map-min-zoom 0.25
  "The least zoom: a quarter of the window's fit.")

(defconst my/project-map-max-zoom 8.0
  "The most zoom; past it Emacs refuses an image that large.")

(defun my/project-map--zoomed (zoom step)
  "Return ZOOM after STEP: 1 zooms in, -1 out, 0 back to the fit.
It stays between `my/project-map-min-zoom' and `my/project-map-max-zoom'."
  (if (zerop step)
      1.0
    (min my/project-map-max-zoom
         (max my/project-map-min-zoom
              (* zoom (expt my/project-map-zoom-step step))))))

(defun my/project-map--area (area factor)
  "Return cmapx AREA, a plist, as an image map's area at FACTOR."
  (let ((c (mapcar (lambda (n) (round (* n factor))) (plist-get area :coords))))
    (pcase (plist-get area :shape)
      ("rect" (cons 'rect (cons (cons (nth 0 c) (nth 1 c))
                                (cons (nth 2 c) (nth 3 c)))))
      ("circle" (cons 'circle (cons (cons (nth 0 c) (nth 1 c)) (nth 2 c))))
      ("poly" (cons 'poly (vconcat c)))
      (shape (error "Unknown area shape %s" shape)))))

(defun my/project-map--href (href)
  "Return HREF as (KIND . VALUE): component, file or evidence."
  (if (string-match "\\`\\(component\\|file\\|evidence\\):\\(.+\\)\\'" href)
      (cons (intern (match-string 1 href)) (match-string 2 href))
    (error "Unknown map link %s" href)))

(defun my/project-map--color-args (colors)
  "Return render.py's --color arguments for COLORS, (KEY . COLOR) pairs.
A colour the theme leaves unspecified (in a terminal frame, say) is left to
the renderer's own."
  (seq-mapcat (lambda (pair)
                (and (stringp (cdr pair)) (string-prefix-p "#" (cdr pair))
                     (list "--color" (format "%s=%s" (car pair) (cdr pair)))))
              colors))

(defun my/project-map--theme-colors ()
  "Return the theme's colours for a map, as render.py's (KEY . COLOR)."
  (list (cons "bg" (face-background 'default nil t))
        (cons "fg" (face-foreground 'default nil t))
        (cons "dim" (face-foreground 'font-lock-comment-face nil t))
        (cons "line" (face-foreground 'shadow nil t))
        (cons "border" (face-foreground 'vertical-border nil t))
        (cons "surface" (face-background 'hl-line nil t))
        ;; The palette's accent, as on the mode line's bar
        (cons "accent" (face-background
                        (if (facep 'doom-modeline-bar) 'doom-modeline-bar 'cursor)
                        nil t))))

(defun my/project-map--header (project component changed)
  "Return the header line: PROJECT, COMPONENT's name or nil, and CHANGED,
the number of files changed since the map, or a string saying why it's
unknown."
  (concat " " (propertize project 'face 'bold)
          (if component (concat " › " component) "")
          "  ·  "
          (cond ((stringp changed) (propertize changed 'face 'warning))
                ((zerop changed) "the map is up to date")
                (t (propertize (format "%d file%s changed since the map" changed
                                       (if (= changed 1) "" "s"))
                               'face 'warning)))
          "   "
          (propertize "TAB box  RET open  ^ up  d docs  +/-/0 zoom  g redraw" 'face 'shadow)))

;;; The project

(defun my/project-map--read-model (root)
  "Return the model of the project at ROOT, a plist, or signal why not."
  (let ((file (expand-file-name my/project-map-model root)))
    (unless (file-exists-p file)
      (user-error "No %s here: run /document-project to make one"
                  my/project-map-model))
    (with-temp-buffer
      (insert-file-contents file)
      (json-parse-buffer :object-type 'plist :array-type 'list))))

(defun my/project-map--changed (root commit)
  "Return how many files changed in ROOT since COMMIT, committed or not,
or a string saying why that's unknown."
  (let ((default-directory root))
    (condition-case nil
        (length (seq-uniq
                 (append (process-lines "git" "diff" "--name-only" commit)
                         (process-lines "git" "ls-files" "--others"
                                        "--exclude-standard"))))
      (error (format "the map's commit %s isn't in this repo" commit)))))

(defun my/project-map--draw (root component colors font)
  "Draw ROOT's map, of COMPONENT or the overview, in COLORS and FONT.
Return (SVG . AREAS): the SVG's text and the cmapx areas, from
`my/project-map--parse-cmapx'.  A model render.py refuses is an error
with its reasons."
  (let ((svg (make-temp-file "project-map" nil ".svg"))
        (cmapx (make-temp-file "project-map" nil ".cmapx")))
    (unwind-protect
        (with-temp-buffer
          (let ((code (apply #'call-process my/project-map-renderer nil t nil
                             "draw" (expand-file-name my/project-map-model root)
                             "--svg" svg "--cmapx" cmapx
                             (append (and component (list "--component" component))
                                     (and font (list "--font" font))
                                     (my/project-map--color-args colors)))))
            (unless (eq code 0)
              (error "render.py failed:\n%s" (string-trim (buffer-string)))))
          (cons (with-temp-buffer (insert-file-contents svg) (buffer-string))
                (my/project-map--parse-cmapx
                 (with-temp-buffer (insert-file-contents cmapx) (buffer-string)))))
      (delete-file svg)
      (delete-file cmapx))))

;;; The map buffer

(defvar-keymap my/project-map-mode-map
  :parent special-mode-map
  "TAB" #'my/project-map-next
  "<backtab>" #'my/project-map-previous
  "RET" #'my/project-map-open
  "^" #'my/project-map-up
  "l" #'my/project-map-up
  "d" #'my/project-map-docs
  "+" #'my/project-map-zoom-in
  "=" #'my/project-map-zoom-in
  "-" #'my/project-map-zoom-out
  "0" #'my/project-map-zoom-reset
  "g" #'my/project-map-redraw)

(define-derived-mode my/project-map-mode special-mode "Map"
  "A project's architecture map, from its docs/architecture.json.
\\<my/project-map-mode-map>Click a component to open its modules, a module to open its file, an
arrow to see the line that proves it.  \\[my/project-map-next] selects the next box,
\\[my/project-map-open] opens it, \\[my/project-map-up] goes back to the overview, \\[my/project-map-docs] opens the docs at
this component, \\[my/project-map-redraw] redraws.  \\[my/project-map-zoom-in] and \\[my/project-map-zoom-out] zoom, \\[my/project-map-zoom-reset] fits the
window again; a map wider than the window scrolls sideways (S-wheel)."
  (setq-local cursor-type nil)
  ;; A zoomed map wider than the window scrolls instead of wrapping
  (setq-local truncate-lines t)
  ;; The drawing's background is the theme's: a darker or highlighted line
  ;; behind it would frame it
  (when (bound-and-true-p hl-line-mode) (hl-line-mode -1))
  (setq-local global-hl-line-mode nil)
  (when (fboundp 'solaire-mode) (solaire-mode -1)))

(defun my/project-map--component-name (model id)
  "Return the name of component ID in MODEL."
  (plist-get (seq-find (lambda (c) (equal (plist-get c :id) id))
                       (plist-get model :components))
             :name))

(defun my/project-map-redraw ()
  "Draw the map again: the model, the theme or the window may have changed."
  (interactive)
  (let* ((root my/project-map--root)
         (model (my/project-map--read-model root))
         (window (or (get-buffer-window) (selected-window)))
         (drawn (my/project-map--draw root my/project-map--component
                                      (my/project-map--theme-colors)
                                      (face-attribute 'default :family)))
         (image (create-image (car drawn) 'svg t))
         (_ (setf (image-property image :scale)
                  (* my/project-map--zoom
                     (my/project-map--fit (image-size image t)
                                          ;; A margin, so it never touches the edge
                                          (- (window-body-width window t) 16)
                                          (window-body-height window t)))))
         (factor (my/project-map--scale (my/project-map--svg-width (car drawn))
                                        (car (image-size image t))))
         (keys (make-sparse-keymap))
         (inhibit-read-only t))
    (setq my/project-map--areas
          (seq-map-indexed (lambda (area i)
                             (list :id (intern (format "my/project-map-%d" i))
                                   :href (plist-get area :href)
                                   :title (plist-get area :title)
                                   :area (my/project-map--area area factor)))
                           (cdr drawn))
          my/project-map--selected nil)
    (setf (image-property image :map)
          (mapcar (lambda (a)
                    (define-key keys (vector (plist-get a :id) 'mouse-1)
                                #'my/project-map-click)
                    (list (plist-get a :area) (plist-get a :id)
                          (list 'pointer 'hand 'help-echo (plist-get a :title))))
                  my/project-map--areas))
    (set-keymap-parent keys my/project-map-mode-map)
    (use-local-map keys)
    (setq header-line-format
          (my/project-map--header
           (plist-get model :project)
           (and my/project-map--component
                (my/project-map--component-name model my/project-map--component))
           (my/project-map--changed root (plist-get model :commit))))
    (erase-buffer)
    (insert "\n")
    (insert-image image)
    (goto-char (point-min))))

(defun my/project-map--go (component)
  "Show COMPONENT's modules, or the overview when nil, fitted to the window."
  (setq my/project-map--component component
        my/project-map--zoom 1.0)
  (my/project-map-redraw))

(defun my/project-map--zoom-by (step)
  "Zoom the map by STEP, as `my/project-map--zoomed', and say how much."
  (setq my/project-map--zoom (my/project-map--zoomed my/project-map--zoom step))
  (my/project-map-redraw)
  (message "Zoom %d%%" (round (* 100 my/project-map--zoom))))

(defun my/project-map-zoom-in ()
  "Draw the map bigger."
  (interactive)
  (my/project-map--zoom-by 1))

(defun my/project-map-zoom-out ()
  "Draw the map smaller."
  (interactive)
  (my/project-map--zoom-by -1))

(defun my/project-map-zoom-reset ()
  "Fit the map to the window again."
  (interactive)
  (my/project-map--zoom-by 0))

(defun my/project-map--follow (href)
  "Go where HREF, a map link, leads.
A component opens its modules; the one already shown opens its docs, an
external one says what it is.  A file opens beside the map, and so does a
link's evidence, at its line."
  (pcase (my/project-map--href href)
    (`(component . ,id)
     (let ((model (my/project-map--read-model my/project-map--root)))
       (cond ((equal id my/project-map--component) (my/project-map-docs id))
             ((plist-get (seq-find (lambda (c) (equal (plist-get c :id) id))
                                   (plist-get model :components))
                         :external)
              (message "%s is outside the project"
                       (my/project-map--component-name model id)))
             (t (my/project-map--go id)))))
    (`(file . ,path)
     (find-file-other-window (expand-file-name path my/project-map--root)))
    (`(evidence . ,place)
     (string-match "\\`\\(.*\\):\\([0-9]+\\)\\'" place)
     (let ((line (string-to-number (match-string 2 place))))
       (find-file-other-window (expand-file-name (match-string 1 place)
                                                 my/project-map--root))
       (goto-char (point-min))
       (forward-line (1- line))
       (recenter)
       (when (fboundp 'pulse-momentary-highlight-one-line)
         (pulse-momentary-highlight-one-line (point)))))))

(defun my/project-map-click ()
  "Follow the map's link that was clicked."
  (interactive)
  (let ((id (aref (this-command-keys-vector) 0)))
    (my/project-map--follow
     (plist-get (seq-find (lambda (a) (eq (plist-get a :id) id))
                          my/project-map--areas)
                :href))))

(defun my/project-map--boxes ()
  "Return the areas that are boxes, not arrows, in drawing order."
  (seq-remove (lambda (a) (string-prefix-p "evidence:" (plist-get a :href)))
              my/project-map--areas))

(defun my/project-map--select (step)
  "Select the box STEP boxes away from the selected one, and say what it is."
  (let* ((boxes (or (my/project-map--boxes) (user-error "Nothing on the map")))
         (current (and my/project-map--selected
                       (seq-position boxes (nth my/project-map--selected
                                                my/project-map--areas))))
         (next (mod (if current (+ current step) (if (> step 0) 0 -1))
                    (length boxes)))
         (box (nth next boxes)))
    (setq my/project-map--selected (seq-position my/project-map--areas box))
    (message "%s  (RET opens)" (plist-get box :title))))

(defun my/project-map-next ()
  "Select the next box on the map."
  (interactive)
  (my/project-map--select 1))

(defun my/project-map-previous ()
  "Select the previous box on the map."
  (interactive)
  (my/project-map--select -1))

(defun my/project-map-open ()
  "Open the box TAB selected."
  (interactive)
  (my/project-map--follow
   (plist-get (nth (or my/project-map--selected
                       (user-error "Select a box first, with TAB"))
                   my/project-map--areas)
              :href)))

(defun my/project-map-up ()
  "Go back to the overview."
  (interactive)
  (if my/project-map--component
      (my/project-map--go nil)
    (message "This is the overview")))

(defun my/project-map--docs-position (id)
  "Return where the heading of component ID starts in this Org buffer.
It's the heading whose CUSTOM_ID is ID; nil when there's none."
  (save-excursion
    (goto-char (point-min))
    (and (re-search-forward (format "^[ \t]*:CUSTOM_ID:[ \t]+%s[ \t]*$"
                                    (regexp-quote id))
                            nil t)
         (re-search-backward "^\\*+ " nil t)
         (point))))

(defun my/project-map-docs (&optional id)
  "Open the docs at component ID: the selected box's, the one shown, or the top."
  (interactive)
  (let* ((selected (and my/project-map--selected
                        (plist-get (nth my/project-map--selected
                                        my/project-map--areas)
                                   :href)))
         (id (or id
                 (and selected (string-prefix-p "component:" selected)
                      (cdr (my/project-map--href selected)))
                 my/project-map--component))
         (file (expand-file-name my/project-map-docs my/project-map--root)))
    (unless (file-exists-p file)
      (user-error "No %s here: run /document-project" my/project-map-docs))
    (find-file-other-window file)
    (goto-char (or (and id (my/project-map--docs-position id)) (point-min)))
    (recenter 0)))

(defun my/project-map ()
  "Show the current project's architecture map beside the code.
Its model is docs/architecture.json, written by the document-project
skill; see `my/project-map-mode' for the keys."
  (interactive)
  (let* ((root (project-root (or (project-current) (user-error "Not in a project"))))
         (model (my/project-map--read-model root))
         (buffer (get-buffer-create (format "*map: %s*" (plist-get model :project)))))
    (with-current-buffer buffer
      (unless (derived-mode-p 'my/project-map-mode)
        (my/project-map-mode))
      (setq my/project-map--root root))
    (select-window (display-buffer buffer '((display-buffer-in-side-window)
                                            (side . right)
                                            (window-width . 0.5))))
    (my/project-map-redraw)))

(map! :leader
      :desc "Project map" "o m" #'my/project-map)
