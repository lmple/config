#!/usr/bin/env bash
# Tests for agents/hooks/codex-status.sh:
#   agents/test/codex-status-test.sh
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
readonly HOOK="$HERE/../hooks/codex-status.sh"
WORK="$(mktemp -d)"
readonly WORK
trap 'rm -rf "$WORK"' EXIT

failures=0
pass() { printf 'ok   %s\n' "$1"; }
fail() {
  printf 'FAIL %s\n' "$1"
  failures=$((failures + 1))
}

ESC=$'\033'
# What the hook writes to the terminal for PAYLOAD, with its stdout checked
sent() {
  : >"$WORK/tty"
  local out
  out=$(CODEX_STATUS_TTY="$WORK/tty" "$HOOK" <<<"$1")
  [[ "$out" == "{}" ]] || printf 'stdout: %s\n' "$out"
  cat "$WORK/tty"
}
event() { jq -cn --arg e "$1" '{hook_event_name: $e}'; }
osc() { printf '%s]7501;%s%s\134' "$ESC" "$1" "$ESC"; }

expect() { # NAME PAYLOAD FIELDS
  if [[ "$(sent "$2")" == "$(osc "$3")" ]]; then pass "$1"; else fail "$1"; fi
}

expect 'a prompt: working' "$(event UserPromptSubmit)" state=working:app=codex
expect 'a tool done: working' "$(event PostToolUse)" state=working:app=codex
expect 'a turn over: done' "$(event Stop)" state=done:app=codex
expect 'interrupted: idle' "$(event Interrupt)" state=idle:app=codex
expect 'session over: cleared' "$(event SessionEnd)" state=clear
msg=$(printf '%s' 'cargo test' | base64 | tr -d '\n')
expect 'a permission: blocked, with the command' \
  "$(jq -cn '{hook_event_name: "PermissionRequest", tool_name: "Bash", tool_input: {command: "cargo test"}}')" \
  "state=blocked:app=codex:kind=permission:msg=$msg"
msg=$(printf '%s' 'Run the tests' | base64 | tr -d '\n')
expect 'a permission: its description first' \
  "$(jq -cn '{hook_event_name: "PermissionRequest", tool_name: "Bash", tool_input: {command: ["cargo", "test"], description: "Run the tests"}}')" \
  "state=blocked:app=codex:kind=permission:msg=$msg"
if [[ -z "$(sent "$(event SessionStart)")" ]]; then pass 'other events: nothing'; else fail 'other events: nothing'; fi

# setsid and util-linux's script are Linux's: skipped on macOS
if command -v setsid >/dev/null; then
  # As Codex runs it: in a session of its own (setsid), under a process that
  # has a terminal (script's): the sequence reaches that terminal
  out=$(script -qec "setsid -w bash -c 'echo \"\$1\" | \"\$2\" >/dev/null' _ '$(event Stop)' '$HOOK'" /dev/null)
  if [[ "$out" == *"$(osc state=done:app=codex)"* ]]; then
    pass "without a terminal: to the ancestor's"
  else
    fail "without a terminal: to the ancestor's"
  fi
  # With no terminal anywhere, nothing to do, and no error
  if setsid -w "$HOOK" <<<"$(event Stop)" >/dev/null 2>&1 </dev/null; then
    pass 'no terminal at all: no error'
  else
    fail 'no terminal at all: no error'
  fi
else
  printf 'skip without a terminal: no setsid here\n'
fi

if ((failures)); then
  printf '%d failed\n' "$failures"
  exit 1
fi
echo "all passed"
