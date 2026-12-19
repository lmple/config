#!/usr/bin/env bash
# Tests for agents/hooks/secrets-guard.sh's paths, in a throwaway HOME:
#   agents/test/secrets-guard-test.sh
# Each runs twice: as is, then with a realpath that has no -m, as on macOS.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
readonly HOOK="$HERE/../hooks/secrets-guard.sh"
WORK="$(mktemp -d)"
readonly WORK
trap 'rm -rf "$WORK"' EXIT

readonly H="$WORK/home"
mkdir -p "$H/org/secrets" "$H/proj" "$H/org/secretsfoo" "$WORK/bsd"
touch "$H/org/secrets/note.org" "$H/proj/file.txt"
ln -s "$H/org/secrets" "$H/link"
ln -s ../org/secrets "$H/proj/rel-link"
ln -s "$H/loop" "$H/loop"
# macOS's realpath: no -m
cat >"$WORK/bsd/realpath" <<'EOF'
#!/bin/sh
for a; do [ "$a" = -m ] && { echo "realpath: illegal option -- m" >&2; exit 1; }; done
exec /usr/bin/realpath "$@"
EOF
chmod +x "$WORK/bsd/realpath"

failures=0
pass() { printf 'ok   %s\n' "$1"; }
fail() {
  printf 'FAIL %s\n' "$1"
  failures=$((failures + 1))
}

# The hook's exit code for a Read of FILE from directory CWD, with PATH_PREFIX
# first on PATH
code() { # PATH_PREFIX CWD FILE
  local status=0
  jq --null-input --arg f "$3" --arg c "$2" '{tool_name: "Read", cwd: $c, tool_input: {file_path: $f}}' |
    HOME="$H" PATH="$1$PATH" "$HOOK" >/dev/null 2>&1 || status=$?
  printf '%s' "$status"
}

for variant in gnu bsd; do
  prefix=""
  [[ "$variant" == gnu ]] || prefix="$WORK/bsd:"
  refused() { # FILE [CWD]
    if [[ "$(code "$prefix" "${2:-$H}" "$1")" == 2 ]]; then pass "$variant refuses $1"; else fail "$variant refuses $1"; fi
  }
  allowed() { # FILE [CWD]
    if [[ "$(code "$prefix" "${2:-$H}" "$1")" == 0 ]]; then pass "$variant allows $1"; else fail "$variant allows $1"; fi
  }
  refused "$H/org/secrets/note.org"
  refused "$H/org/secrets"
  refused "$H/link/note.org"
  refused "$H/link/not-yet.org"
  refused "$H/proj/rel-link/note.org"
  refused "$H/proj/../org/secrets/x"
  refused "$H/proj/./missing/../../org/secrets/x"
  # shellcheck disable=SC2088 # the tool gets ~ as written
  refused "~/org/secrets/x"
  refused "../org/secrets/x" "$H/proj"
  refused "$H/proj/notes.gpg"
  allowed "$H/proj/file.txt"
  allowed "$H/proj/missing/deeper/file"
  allowed "$H/org/secretsfoo/x"
  allowed "file.txt" "$H/proj"
  # A symlink loop must neither hang nor pass
  if [[ "$(code "$prefix" "$H" "$H/loop/x")" != 0 ]]; then pass "$variant stops at a symlink loop"; else fail "$variant stops at a symlink loop"; fi
done

if ((failures == 0)); then echo "all passed"; else exit 1; fi
