#!/usr/bin/env bash
# Tests for agents/statusline.sh:
#   agents/test/statusline-test.sh
# The plan-usage reset time is checked twice: as is, then with a date that
# has no -d, as on macOS.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
readonly STATUSLINE="$HERE/../statusline.sh"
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
check() { # NAME EXPECTED ACTUAL
  if [[ "$2" == "$3" ]]; then
    printf 'ok   %s\n' "$1"
  else
    printf 'FAIL %s\n  expected: %s\n  actual:   %s\n' "$1" "$2" "$3"
    failures=$((failures + 1))
  fi
}

# 1700000000 is 22:13 UTC
payload=$(jq --null-input --arg d "$WORK/dir" '{
  model: {display_name: "Opus"}, effort: {level: "high"},
  context_window: {used_percentage: 12},
  workspace: {current_dir: $d},
  rate_limits: {five_hour: {used_percentage: 40.4, resets_at: 1700000000},
                seven_day: {used_percentage: 7}}}')

check "full line" "Opus (high) · ctx 12% · 5h 40% ↻22:13 · 7d 7% · dir" \
  "$(TZ=UTC "$STATUSLINE" <<<"$payload")"
check "reset time without date -d (macOS)" "Opus (high) · ctx 12% · 5h 40% ↻22:13 · 7d 7% · dir" \
  "$(TZ=UTC PATH="$WORK/bsd:$PATH" "$STATUSLINE" <<<"$payload")"
check "no rate limits yet" "Opus (high) · ctx – · dir" \
  "$("$STATUSLINE" <<<"$(jq '.context_window.used_percentage = null | del(.rate_limits)' <<<"$payload")")"

if ((failures == 0)); then echo "all passed"; else exit 1; fi
