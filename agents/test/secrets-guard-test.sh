#!/usr/bin/env bash
# Tests for agents/hooks/secrets-guard.sh, given payloads as Claude Code and
# Codex send them, with a home of its own:
#   agents/test/secrets-guard-test.sh
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
readonly HOOK="$HERE/../hooks/secrets-guard.sh"
WORK="$(mktemp -d)"
readonly WORK
trap 'rm -rf "$WORK"' EXIT

failures=0
pass() { printf 'ok   %s\n' "$1"; }
fail() {
  printf 'FAIL %s\n' "$1"
  failures=$((failures + 1))
}

# The hook's exit status for PAYLOAD: 2 refuses
status() {
  local code=0
  HOME="$WORK" "$HOOK" <<<"$1" >/dev/null 2>&1 || code=$?
  printf '%s' "$code"
}

refuses() {
  if [[ "$(status "$2")" == 2 ]]; then pass "refuses: $1"; else fail "refuses: $1"; fi
}
allows() {
  if [[ "$(status "$2")" == 0 ]]; then pass "allows: $1"; else fail "allows: $1"; fi
}

read_file() { jq -cn --arg f "$1" '{tool_name: "Read", tool_input: {file_path: $f}}'; }
bash_command() { jq -cn --arg c "$1" '{tool_name: "Bash", tool_input: {command: $c}}'; }
# A Codex patch run from DIR
patch() { jq -cn --arg d "$1" --arg p "$2" '{tool_name: "apply_patch", cwd: $d, tool_input: {command: $p}}'; }

refuses 'Read in the secrets' "$(read_file "$WORK/org/secrets/a.org")"
allows 'Read elsewhere' "$(read_file "$WORK/org/notes.org")"
refuses 'Bash naming the secrets' "$(bash_command 'cat ~/org/secrets/a.org')"
allows 'Bash elsewhere' "$(bash_command 'ls ~/org')"

refuses 'a patch updating a secret' "$(patch "$WORK" "*** Begin Patch
*** Update File: $WORK/org/secrets/a.org
@@
-old
+new
*** End Patch")"
refuses 'a patch adding one by a relative path' "$(patch "$WORK/org" '*** Begin Patch
*** Add File: secrets/b.org
+text
*** End Patch')"
refuses 'a patch adding an encrypted file' "$(patch "$WORK" '*** Begin Patch
*** Add File: notes/c.org.age
+text
*** End Patch')"
refuses 'a patch moving a file into the secrets' "$(patch "$WORK" "*** Begin Patch
*** Update File: notes/d.org
*** Move to: $WORK/org/secrets/d.org
*** End Patch")"
refuses 'a patch deleting a secret, among other files' "$(patch "$WORK" "*** Begin Patch
*** Update File: src/main.py
@@
-a
+b
*** Delete File: $WORK/org/secrets/e.org
*** End Patch")"
allows 'a patch elsewhere' "$(patch "$WORK" '*** Begin Patch
*** Update File: src/main.py
@@
-a
+b
*** Add File: src/new.py
+x
*** End Patch')"

if ((failures)); then
  printf '%d failed\n' "$failures"
  exit 1
fi
printf 'all passed\n'
