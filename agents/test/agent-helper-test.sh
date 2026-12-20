#!/usr/bin/env bash
# Tests for agents/agent-helper, with zellij and the agents stubbed:
#   agents/test/agent-helper-test.sh
# The stub zellij runs a helper's pane command at once, so `start` returns
# with the helper already done.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
readonly HERE
readonly HELPER="$HERE/../agent-helper"
WORK="$(mktemp -d)"
readonly WORK
trap 'rm -rf "$WORK"' EXIT

failures=0
pass() { printf 'ok   %s\n' "$1"; }
fail() {
  printf 'FAIL %s\n' "$1"
  failures=$((failures + 1))
}
check() { # NAME COMMAND...
  local name="$1"
  shift
  if "$@"; then pass "$name"; else fail "$name"; fi
}

mkdir -p "$WORK/bin" "$WORK/home/.config/pi"
# Records every call; `run` executes the pane's command; list-sessions
# prints $ZELLIJ_SESSIONS
cat >"$WORK/bin/zellij" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$WORK/zellij.log"
case "$1" in
  list-sessions) printf '%s' "${ZELLIJ_SESSIONS:-}" ;;
  -s)
    shift 2
    if [[ "$*" == "action list-panes --json" ]]; then
      echo '[{"id":2,"is_plugin":true},{"id":0,"is_plugin":false}]'
    elif [[ "$1" == run ]]; then
      while [[ "$1" != -- ]]; do shift; done
      shift
      "$@" >/dev/null
    fi
    ;;
esac
EOF
# An agent: records its arguments and environment, prints a report, and
# exits with $STUB_EXIT
cat >"$WORK/bin/agent-stub" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" >"$WORK/args"
env >"$WORK/env"
echo "report from $(basename "$0")"
exit "${STUB_EXIT:-0}"
EOF
chmod +x "$WORK/bin/zellij" "$WORK/bin/agent-stub"
ln -s agent-stub "$WORK/bin/claude"
ln -s agent-stub "$WORK/bin/pi"
ln -s agent-stub "$WORK/bin/codex"
ln -s "$WORK/bin/agent-stub" "$WORK/home/.config/pi/local.sh"

# Run agent-helper in a clean environment: PATH with the stubs, and only the
# variables given
helper() {
  env -i PATH="$WORK/bin:/usr/bin:/bin" HOME="$WORK/home" WORK="$WORK" \
    AGENT_HELPERS_DIR="$WORK/state" "$@"
}
# As claude-code-ide runs Claude in ghostel, which says it is Ghostty
emacs_parent=(TERM_PROGRAM=ghostty INSIDE_EMACS=ghostel CLAUDE_CODE_SSE_PORT=4242 CLAUDECODE=1)
zellij_parent=(ZELLIJ_SESSION_NAME=emacs-config-shell ZELLIJ_PANE_ID=7)

# No parent: nowhere to report to
if out="$(helper "$HELPER" start claude "task" 2>&1)"; then
  fail "refuses without a parent"
else
  check "refuses without a parent" grep -q "no agent to report to" <<<"$out"
fi

# A helper can't start helpers
if out="$(helper "${emacs_parent[@]}" AGENT_HELPER=1 "$HELPER" start claude "task" 2>&1)"; then
  fail "refuses under a helper"
else
  check "refuses under a helper" grep -q "can't start helpers" <<<"$out"
fi

if helper "${emacs_parent[@]}" "$HELPER" start gpt "task" >/dev/null 2>&1; then
  fail "refuses an unknown agent"
else
  pass "refuses an unknown agent"
fi

# Claude in Emacs starts a claude helper
id="$(helper "${emacs_parent[@]}" "$HELPER" start claude "find the bug")"
done_dir="$WORK/state/done/$id"
check "claude: ends in done/" test -f "$done_dir/meta.json"
check "claude: not left in running/" test ! -e "$WORK/state/running/$id"
check "claude: parent is the IDE port" \
  test "$(jq -c .parent "$done_dir/meta.json")" = '{"kind":"emacs","port":4242}'
check "claude: report saved" grep -qx "report from claude" "$done_dir/out"
check "claude: exit status 0" test "$(<"$done_dir/status")" = 0
check "claude: headless" grep -qx -- "-p" "$WORK/args"
check "claude: task last" test "$(tail -n 1 "$WORK/args")" = "find the bug"
check "claude: not read-only" bash -c '! grep -qx -- plan "$1"' _ "$WORK/args"
check "claude: IDE port dropped" bash -c '! grep -q "^CLAUDE_CODE_SSE_PORT=" "$1"' _ "$WORK/env"
check "claude: TERM_PROGRAM dropped" bash -c '! grep -q "^TERM_PROGRAM=" "$1"' _ "$WORK/env"
check "claude: CLAUDECODE dropped" bash -c '! grep -q "^CLAUDECODE=" "$1"' _ "$WORK/env"
check "claude: marked as a helper" grep -qx "AGENT_HELPER=1" "$WORK/env"
check "claude: not read-only" bash -c '! grep -q "^PI_PLAN_MODE_READ_ONLY=" "$1"' _ "$WORK/env"
check "claude: session created" grep -q "^attach --create-background agent-helpers" "$WORK/zellij.log"
# A pane opened before a new session's first tab is lost, though zellij
# says it worked
check "claude: waits for the new session" \
  bash -c 'grep -A1 "^attach --create-background" "$1" | tail -n 1 | grep -q "action list-panes"' _ "$WORK/zellij.log"

# An agent in zellij starts a read-only pi-local helper that fails; the
# helpers' session is live already
: >"$WORK/zellij.log"
id="$(helper "${zellij_parent[@]}" STUB_EXIT=3 \
  ZELLIJ_SESSIONS=$'agent-helpers [Created 1m ago]\n' \
  "$HELPER" start --read-only pi-local "list the TODOs")"
done_dir="$WORK/state/done/$id"
check "pi-local: parent is the pane" \
  test "$(jq -c .parent "$done_dir/meta.json")" = '{"kind":"zellij","session":"emacs-config-shell","pane":"7"}'
# Read-only as a plan-mode pi's subagents are: it does the task without
# writing, where --plan would only plan it
check "pi-local: read-only" grep -qx "PI_PLAN_MODE_READ_ONLY=1" "$WORK/env"
check "pi-local: not planning" bash -c '! grep -qx -- --plan "$1"' _ "$WORK/args"
check "pi-local: exit status kept" test "$(<"$done_dir/status")" = 3
check "pi-local: still delivered on failure" test -f "$done_dir/out"
check "pi-local: live session reused" bash -c '! grep -q "^attach" "$1"' _ "$WORK/zellij.log"

# An agent in a zellij session that an agent's shell created: it inherits
# the IDE port, but isn't Claude Code, so its pane is what it is
id="$(helper "${zellij_parent[@]}" CLAUDE_CODE_SSE_PORT=4242 \
  ZELLIJ_SESSIONS=$'agent-helpers [Created 1m ago]\n' \
  "$HELPER" start pi "look")"
check "leaked port: parent is the pane" \
  test "$(jq -r .parent.kind "$WORK/state/done/$id/meta.json")" = zellij

# Codex: its final message is the report; the helper's prompt opens the task,
# exec having no system prompt to add to
id="$(helper "${zellij_parent[@]}" ZELLIJ_SESSIONS=$'agent-helpers [Created 1m ago]\n' \
  "$HELPER" start codex "fix the test")"
check "codex: report saved" grep -qx "report from codex" "$WORK/state/done/$id/out"
check "codex: headless" test "$(head -n 1 "$WORK/args")" = exec
check "codex: outside a repository too" grep -qx -- --skip-git-repo-check "$WORK/args"
check "codex: not read-only" bash -c '! grep -qx -- --profile "$1"' _ "$WORK/args"
check "codex: helper prompt first" grep -q "^You are a helper" "$WORK/args"
check "codex: task last" test "$(tail -n 1 "$WORK/args")" = "fix the test"
id="$(helper "${zellij_parent[@]}" ZELLIJ_SESSIONS=$'agent-helpers [Created 1m ago]\n' \
  "$HELPER" start --read-only codex "review")"
check "codex read-only: its profile" bash -c 'grep -x -A1 -- --profile "$1" | tail -n 1 | grep -qx read-only' _ "$WORK/args"

# A session lost to a reboot is deleted, not resurrected
: >"$WORK/zellij.log"
helper "${zellij_parent[@]}" \
  ZELLIJ_SESSIONS=$'agent-helpers [Created 2days ago] (EXITED - attach to resurrect)\n' \
  "$HELPER" start --read-only claude "review" >/dev/null
check "claude read-only: plan mode" grep -qx plan "$WORK/args"
check "exited session deleted" grep -q "^delete-session agent-helpers" "$WORK/zellij.log"
check "then created again" grep -q "^attach --create-background agent-helpers" "$WORK/zellij.log"

if ((failures)); then
  printf '%d failed\n' "$failures"
  exit 1
fi
echo "all passed"
