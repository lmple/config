#!/usr/bin/env bash
# Tests for agents/agent-helper, with Emacs and the agents stubbed:
#   agents/test/agent-helper-test.sh
# The stub emacsclient runs the helper at once, so `start` returns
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
# Records every call, and runs the helper as Emacs would
# (my/agent-helpers-run "ID" "SCRIPT"); fails when $EMACS_DOWN is set
cat >"$WORK/bin/emacsclient" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$WORK/emacsclient.log"
[[ -z "${EMACS_DOWN:-}" ]] || exit 1
[[ "$1" == --eval ]] || exit 2
read -r id script < <(sed -E 's/^\(my\/agent-helpers-run "([^"]*)" "([^"]*)"\)$/\1 \2/' <<<"$2")
"$script" run "$id" >/dev/null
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
chmod +x "$WORK/bin/emacsclient" "$WORK/bin/agent-stub"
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
# pi or Codex in an Emacs terminal (lisp/terminals.el)
terminal_parent=(INSIDE_EMACS=ghostel "MY_TERMINAL_BUFFER=config :: pi")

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
session="$(jq -r .session "$done_dir/meta.json")"
check "claude: a session of its own" grep -qE '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$' <<<"$session"
check "claude: runs in it" bash -c 'grep -x -A1 -- --session-id "$1" | tail -n 1 | grep -qx -- "$2"' _ "$WORK/args" "$session"
check "claude: task last" test "$(tail -n 1 "$WORK/args")" = "find the bug"
check "claude: not read-only" bash -c '! grep -qx -- plan "$1"' _ "$WORK/args"
check "claude: IDE port dropped" bash -c '! grep -q "^CLAUDE_CODE_SSE_PORT=" "$1"' _ "$WORK/env"
check "claude: TERM_PROGRAM dropped" bash -c '! grep -q "^TERM_PROGRAM=" "$1"' _ "$WORK/env"
check "claude: CLAUDECODE dropped" bash -c '! grep -q "^CLAUDECODE=" "$1"' _ "$WORK/env"
check "claude: marked as a helper" grep -qx "AGENT_HELPER=1" "$WORK/env"
check "claude: not read-only" bash -c '! grep -q "^PI_PLAN_MODE_READ_ONLY=" "$1"' _ "$WORK/env"
check "claude: Emacs runs it" grep -q "^--eval (my/agent-helpers-run \"$id\" \"$(realpath "$HELPER")\")$" "$WORK/emacsclient.log"

# pi in an Emacs terminal starts a read-only pi-local helper that fails
id="$(helper "${terminal_parent[@]}" STUB_EXIT=3 \
  "$HELPER" start --read-only pi-local "list the TODOs")"
done_dir="$WORK/state/done/$id"
check "pi-local: parent is the terminal" \
  test "$(jq -c .parent "$done_dir/meta.json")" = '{"kind":"buffer","buffer":"config :: pi"}'
# Read-only as a plan-mode pi's subagents are: it does the task without
# writing, where --plan would only plan it
check "pi-local: read-only" grep -qx "PI_PLAN_MODE_READ_ONLY=1" "$WORK/env"
check "pi-local: not planning" bash -c '! grep -qx -- --plan "$1"' _ "$WORK/args"
check "pi-local: exit status kept" test "$(<"$done_dir/status")" = 3
check "pi-local: still delivered on failure" test -f "$done_dir/out"

# An agent in a terminal that inherited the IDE port isn't Claude Code: its
# terminal is what it is
id="$(helper "${terminal_parent[@]}" CLAUDE_CODE_SSE_PORT=4242 "$HELPER" start pi "look")"
check "leaked port: parent is the terminal" \
  test "$(jq -r .parent.kind "$WORK/state/done/$id/meta.json")" = buffer

# Codex: its final message is the report; the helper's prompt opens the task,
# exec having no system prompt to add to
id="$(helper "${terminal_parent[@]}" "$HELPER" start codex "fix the test")"
check "codex: report saved" grep -qx "report from codex" "$WORK/state/done/$id/out"
check "codex: says its session itself" \
  test "$(jq 'has("session")' "$WORK/state/done/$id/meta.json")" = false
check "codex: headless" test "$(head -n 1 "$WORK/args")" = exec
check "codex: outside a repository too" grep -qx -- --skip-git-repo-check "$WORK/args"
check "codex: not read-only" bash -c '! grep -qx -- --profile "$1"' _ "$WORK/args"
check "codex: helper prompt first" grep -q "^You are a helper" "$WORK/args"
check "codex: task last" test "$(tail -n 1 "$WORK/args")" = "fix the test"
id="$(helper "${terminal_parent[@]}" "$HELPER" start --read-only codex "review")"
check "codex read-only: its profile" bash -c 'grep -x -A1 -- --profile "$1" | tail -n 1 | grep -qx read-only' _ "$WORK/args"

helper "${terminal_parent[@]}" "$HELPER" start --read-only claude "review" >/dev/null
check "claude read-only: plan mode" grep -qx plan "$WORK/args"

# No Emacs to run it: it says so and leaves nothing behind
if out="$(helper "${terminal_parent[@]}" EMACS_DOWN=1 "$HELPER" start pi "look" 2>&1)"; then
  fail "refuses without Emacs"
else
  check "refuses without Emacs" grep -q "is its daemon running" <<<"$out"
fi
check "nothing left in running/" test -z "$(ls -A "$WORK/state/running")"

# Started by you, from Emacs (C-c o h): the report is yours, and Emacs runs
# the helper itself, so it isn't asked to, even from inside an agent
calls_before="$(wc -l <"$WORK/emacsclient.log")"
id="$(helper "${emacs_parent[@]}" AGENT_HELPER_FOR_YOU=1 "$HELPER" start --read-only pi-local "survey the tests")"
check "for you: the report is yours" \
  test "$(jq -c .parent "$WORK/state/running/$id/meta.json")" = '{"kind":"you"}'
check "for you: read-only" test "$(jq .read_only "$WORK/state/running/$id/meta.json")" = true
check "for you: Emacs isn't asked to run it" test "$(wc -l <"$WORK/emacsclient.log")" -eq "$calls_before"

if ((failures)); then
  printf '%d failed\n' "$failures"
  exit 1
fi
echo "all passed"
