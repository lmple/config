#!/usr/bin/env bash
# Tests for agents/statusline.sh:
#   agents/test/statusline-test.sh
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
readonly SCRIPT="$HERE/../statusline.sh"
WORK="$(mktemp --directory)"
readonly WORK
trap 'rm --recursive --force "$WORK"' EXIT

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
check 'plan usage: shown' grep --quiet -- '5h 34%' <<<"$out"
kept="$(jq -c 'del(.updated)' "$WORK/quota/claude.json" 2>/dev/null || true)"
check 'plan usage: kept for Emacs' test "$kept" = '{"five_hour":{"used_percentage":34.4,"resets_at":1797810097},"seven_day":{"used_percentage":12,"resets_at":1798396897}}'
now="$(date +%s)"
updated="$(jq .updated "$WORK/quota/claude.json" 2>/dev/null || echo 0)"
check 'plan usage: with the time it was read' test $((now - updated)) -le 5
check 'plan usage: nothing left beside it' test "$(ls "$WORK/quota")" = claude.json

if ((failures)); then
  printf '%d failed\n' "$failures"
  exit 1
fi
printf 'all passed\n'
