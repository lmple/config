#!/usr/bin/env bash
# Tests for firefox/policies.json: each capture bookmark opens a protocol
# doom/lisp/notes.el handles, with the parameter its handler reads.
#   bash firefox/test/policies-test.sh
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
readonly POLICIES="$HERE/../policies.json"
readonly NOTES="$HERE/../../doom/lisp/notes.el"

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

has_policies() { jq --exit-status .policies "$POLICIES" >/dev/null; }
check "valid JSON, with policies" has_policies
bookmark() { jq --raw-output --arg title "$1" '.policies.Bookmarks[] | select(.Title == $title) | .URL' "$POLICIES"; }
note="$(bookmark "Note this page")"
clip="$(bookmark "Clip to today")"
check "note: a bookmarklet" grep -q "^javascript:location.href='org-protocol://roam-note?'" <<<"$note"
check "note: sends the page as ref" grep -q "ref:location.href" <<<"$note"
check "clip: a bookmarklet" grep -q "^javascript:location.href='org-protocol://roam-today?'" <<<"$clip"
check "clip: sends the page as url" grep -q "url:location.href" <<<"$clip"
check "notes.el handles roam-note" grep -q '("roam-note" :protocol "roam-note"' "$NOTES"
check "notes.el handles roam-today" grep -q '("roam-today" :protocol "roam-today"' "$NOTES"
check "the note handler reads ref" grep -q "(plist-get info :ref)" "$NOTES"
check "the clip handler reads url" grep -q "(plist-get info :url)" "$NOTES"
check "org-protocol goes to the system handler, unasked" \
  test "$(jq --compact-output '.policies.Handlers.schemes["org-protocol"]' "$POLICIES")" = '{"action":"useSystemDefault","ask":false}'

if ((failures)); then
  printf '%d failed\n' "$failures"
  exit 1
fi
echo "all passed"
