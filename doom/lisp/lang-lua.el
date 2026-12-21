;;; lisp/lang-lua.el -*- lexical-binding: t; -*-

;;; Lua ────────────────────────────────────────────────────────────────────────

;; The only Lua here is desktop/hypr/hyprland.lua: Hyprland 0.57+ is configured in
;; Lua, against an API whose stubs it ships. The library is a vector, sent as
;; a JSON list of paths, the form lua-language-server 3.x reads: lsp-mode
;; documents an alist, which it sends as the old {"path": true} object.
(after! lsp-lua
  (setq lsp-lua-runtime-version "Lua 5.5"
        lsp-lua-workspace-library ["/usr/share/hypr/stubs"]))
