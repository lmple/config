#!/usr/bin/env bash
# Tests for agents/statusline.sh:
#   agents/test/statusline-test.sh
# The reset time is also checked with a date that has no -d, as on macOS's.
# Short options throughout: macOS's mktemp, rm and grep have no long ones.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
readonly SCRIPT="$HERE/../statusline.sh"
WORK="$(mktemp -d)"
readonly WORK
trap 'rm -rf "$WORK"' EXIT

mkdir -p "$WORK/bsd" "$WORK/dir"
cat >"$WORK/bsd/date" <<'EOF'
#!/bin/sh
for a; do [ "$a" = -d ] && { echo "date: illegal option -- d" >&2; exit 1; }; done
exec /usr/bin/date "$@"
EOF
chmod +x "$WORK/bsd/date"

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

# The status line for PAYLOAD, its plan usage kept in $WORK/quota
line() { AGENT_QUOTA_DIR="$WORK/quota" "$SCRIPT" <<<"$1"; }

base='{"model":{"display_name":"Opus"},"workspace":{"current_dir":"/tmp"},"context_window":{"used_percentage":12}}'
with_limits="$(jq -c '. + {rate_limits: {five_hour: {used_percentage: 34.4, resets_at: 1797810097}, seven_day: {used_percentage: 12, resets_at: 1798396897}}}' <<<"$base")"

out="$(line "$base")"
check 'no plan usage: no file' test ! -e "$WORK/quota/claude.json"
check 'no plan usage: the line as before' test "$out" = 'Opus · ctx 12% · tmp'

out="$(line "$with_limits")"
check 'plan usage: shown' grep -q -- '5h 34%' <<<"$out"
kept="$(jq -c 'del(.updated)' "$WORK/quota/claude.json" 2>/dev/null || true)"
check 'plan usage: kept for Emacs' test "$kept" = '{"five_hour":{"used_percentage":34.4,"resets_at":1797810097},"seven_day":{"used_percentage":12,"resets_at":1798396897}}'
now="$(date +%s)"
updated="$(jq .updated "$WORK/quota/claude.json" 2>/dev/null || echo 0)"
check 'plan usage: with the time it was read' test $((now - updated)) -le 5
check 'plan usage: nothing left beside it' test "$(ls "$WORK/quota")" = claude.json

# The whole line; 1700000000 is 22:13 UTC
full=$(jq --null-input --arg d "$WORK/dir" '{
  model: {display_name: "Opus"}, effort: {level: "high"},
  context_window: {used_percentage: 12},
  workspace: {current_dir: $d},
  rate_limits: {five_hour: {used_percentage: 40.4, resets_at: 1700000000},
                seven_day: {used_percentage: 7}}}')
check 'the whole line' test "$(TZ=UTC line "$full")" = 'Opus (high) · ctx 12% · 5h 40% ↻22:13 · 7d 7% · dir'
check 'the reset time without date -d (macOS)' \
  test "$(TZ=UTC PATH="$WORK/bsd:$PATH" line "$full")" = 'Opus (high) · ctx 12% · 5h 40% ↻22:13 · 7d 7% · dir'
check 'no context measured yet' \
  test "$(line "$(jq '.context_window.used_percentage = null | del(.rate_limits)' <<<"$full")")" = 'Opus (high) · ctx – · dir'

if ((failures)); then
  printf '%d failed\n' "$failures"
  exit 1
fi
printf 'all passed\n'