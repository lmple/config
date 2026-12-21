;;; lisp/alerts.el -*- lexical-binding: t; -*-

;; Desktop alerts, alike on every system this config runs on: Linux and
;; macOS, WSL without them.  ghostel alerts through the alert package when
;; an agent gets blocked, done or an error while you look elsewhere
;; (`ghostel-status-notify-states'), but alert's default style only writes
;; in the echo area, where it is easy to miss.

(declare-function alert "alert")
(declare-function notifications-notify "notifications")
(declare-function notifications-close-notification "notifications")
(defvar alert-default-style)
(defvar alert-styles)

(defun my/alerts-style (system osrelease)
  "Return alert's style on SYSTEM (a `system-type') with kernel OSRELEASE.
Linux's desktop notifications, through D-Bus (mako under Hyprland,
Plasma's own); macOS's own; the echo area anywhere else, WSL included:
its Microsoft kernel says so in OSRELEASE, as installer/system.py reads it."
  (cond ((eq system 'darwin) 'osx-notifier)
        ((and (eq system 'gnu/linux)
              (not (and osrelease (string-match-p "microsoft" (downcase osrelease)))))
         'notifications)
        (t 'message)))

(defun my/alerts--osrelease ()
  "The kernel's release, or nil where there is no /proc."
  (let ((file "/proc/sys/kernel/osrelease"))
    (when (file-readable-p file)
      (with-temp-buffer
        (insert-file-contents file)
        (string-trim (buffer-string))))))

(defconst my/alerts-style-here (my/alerts-style system-type (my/alerts--osrelease))
  "Alert's style on this machine (`my/alerts-style').")

;; Ordinary alerts go after a while (desktop/mako/config.in: 5 s): the agents list
;; and the mode line keep what still waits
(after! alert
  (if (assq my/alerts-style-here alert-styles)
      (setq alert-default-style my/alerts-style-here)
    (display-warning 'alerts (format "alert has no %s style: alerts stay in the echo area"
                                     my/alerts-style-here))))

(defun my/alerts-attention (title body &optional style)
  "Alert TITLE and BODY until answered; return a function that takes it down.
For a question Emacs waits on.  STYLE defaults to `my/alerts-style-here'.
On Linux's desktop notifications it is critical, which mako keeps until
clicked, and the function closes it; through alert elsewhere it is
persistent, and the function does nothing.  An alert that fails is said in
the echo area, and the question is asked all the same."
  (condition-case err
      (pcase (or style my/alerts-style-here)
        ('notifications
         (require 'notifications)
         (let ((id (notifications-notify :title title :body body
                                         :app-name "emacs" :urgency 'critical)))
           (lambda ()
             (condition-case err
                 (notifications-close-notification id)
               (error (message "Desktop alert not closed: %s"
                               (error-message-string err)))))))
        (other
         (require 'alert nil t)
         (alert body :title title :severity 'urgent :persistent t :style other)
         #'ignore))
    (error (message "No desktop alert (%s): %s" body (error-message-string err))
           #'ignore)))
