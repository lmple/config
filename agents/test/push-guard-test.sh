#!/usr/bin/env bash
# Tests for agents/hooks/push-guard.sh:
#   agents/test/push-guard-test.sh
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
readonly HOOK="$HERE/../hooks/push-guard.sh"

failures=0
pass() { printf 'ok   %s\n' "$1"; }
fail() {
  printf 'FAIL %s\n' "$1"
  failures=$((failures + 1))
}

# The hook's decision for a Bash COMMAND: "ask", or "" when it stays out
decision() {
  jq --null-input --arg c "$1" '{tool_name: "Bash", tool_input: {command: $c}}' |
    "$HOOK" | jq --raw-output '.hookSpecificOutput.permissionDecision // ""'
}

asks() {
  if [[ "$(decision "$1")" == ask ]]; then pass "asks: $1"; else fail "asks: $1"; fi
}
passes() {
  if [[ -z "$(decision "$1")" ]]; then pass "passes: $1"; else fail "passes: $1"; fi
}

asks 'git push'
asks 'git push origin main'
asks 'rtk git push --dry-run'
asks "cd '/home/me/repo' && git push"
asks 'git -C /home/me/repo push'
asks 'git --no-pager push --force-with-lease'
asks 'git commit -F msg.txt; git push'
passes 'git status'
passes 'rtk git log --oneline -3'
passes 'git commit -m "push the fix"'
passes 'git log --grep push'

if [[ -z "$(jq --null-input '{tool_name: "Read", tool_input: {file_path: "/x"}}' | "$HOOK")" ]]; then
  pass "other tools pass"
else
  fail "other tools pass"
fi

if ((failures == 0)); then echo "all passed"; else exit 1; fi
