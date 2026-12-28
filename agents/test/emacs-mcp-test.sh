#!/usr/bin/env bash
# Tests for agents/emacs-mcp.sh, with a stand-in for mcp-server-lib's script
# that prints what it gets.
#   bash agents/test/emacs-mcp-test.sh
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cp "$HERE/../emacs-mcp.sh" "$work/emacs-mcp-stdio.sh"
cat >"$work/emacs-mcp-lib.sh" <<'EOF'
#!/usr/bin/env bash
printf 'args: %s\n' "$*"
cat
EOF
chmod +x "$work"/*.sh

failures=0
check() { # NAME EXPECTED ACTUAL
  if [[ "$2" == "$3" ]]; then
    printf 'ok   %s\n' "$1"
  else
    printf 'FAIL %s\nexpected: %s\nactual:   %s\n' "$1" "$2" "$3"
    failures=$((failures + 1))
  fi
}
# The request as the library gets it, from an agent with ENV...
sent() { # REQUEST [ENV...]
  local request="$1"
  shift
  env -u CLAUDE_CODE_SSE_PORT -u MY_TERMINAL_BUFFER "$@" \
    "$work/emacs-mcp-stdio.sh" --server-id=emacs <<<"$request" | tail -n +2
}
call() { # TOOL ARGUMENTS
  printf '{"id":1,"method":"tools/call","params":{"name":"%s","arguments":%s}}' "$1" "$2"
}

check "the arguments are passed on" "args: --server-id=emacs" \
  "$("$work/emacs-mcp-stdio.sh" --server-id=emacs </dev/null)"
check "Claude in Emacs, by its port" \
  "$(call open_worktree '{"name":"a","caller":"claude:123"}')" \
  "$(sent "$(call open_worktree '{"name":"a"}')" CLAUDE_CODE_SSE_PORT=123 MY_TERMINAL_BUFFER=x)"
check "any other agent, by its terminal" \
  "$(call list_worktrees '{"caller":"terminal:app :: codex"}')" \
  "$(sent "$(call list_worktrees '{}')" "MY_TERMINAL_BUFFER=app :: codex")"
check "a file to open, for the workspace it goes to" \
  "$(call open_file '{"path":"a.md","caller":"terminal:b"}')" \
  "$(sent "$(call open_file '{"path":"a.md"}')" MY_TERMINAL_BUFFER=b)"
check "no passing for another" \
  "$(call merge_worktree '{"name":"a","caller":"terminal:b"}')" \
  "$(sent "$(call merge_worktree '{"name":"a","caller":"claude:123"}')" MY_TERMINAL_BUFFER=b)"
check "outside Emacs: nobody" "$(call open_worktree '{"caller":""}')" \
  "$(sent "$(call open_worktree '{}')")"
for request in "$(call messages '{"lines":5}')" '{"id":2,"method":"tools/list"}' \
  '[{"id":3,"method":"ping"}]'; do
  check "untouched: $request" "$request" "$(sent "$request" MY_TERMINAL_BUFFER=b)"
done

# One at a time, answered as they come: a client waits for each
coproc SERVER { MY_TERMINAL_BUFFER=b "$work/emacs-mcp-stdio.sh"; }
read -r -t 5 _ <&"${SERVER[0]}" # args:
printf '{"id":1,"method":"ping"}\n' >&"${SERVER[1]}"
answer=""
read -r -t 5 answer <&"${SERVER[0]}" || true
check "not held back" '{"id":1,"method":"ping"}' "$answer"
eval "exec ${SERVER[1]}>&-"
wait "$SERVER_PID" || true

exit "$((failures > 0))"
