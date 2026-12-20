#!/usr/bin/env bash
# Tests for firefox/profile.sh, on made-up profiles.ini files:
#   bash firefox/test/profile-test.sh
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
readonly PROFILE="$HERE/../profile.sh"
WORK="$(mktemp -d)"
readonly WORK
trap 'rm -rf "$WORK"' EXIT

failures=0
pass() { printf 'ok   %s\n' "$1"; }
fail() {
  printf 'FAIL %s\n' "$1"
  failures=$((failures + 1))
}
expect() { # NAME EXPECTED ROOT
  local out
  if out="$("$PROFILE" "$3" 2>&1)" && [[ "$out" == "$2" ]]; then pass "$1"; else fail "$1: got '$out'"; fi
}
refuses() { # NAME ROOT MESSAGE
  local out
  if out="$("$PROFILE" "$2" 2>&1)"; then
    fail "$1: succeeded with '$out'"
  elif grep -q "$3" <<<"$out"; then pass "$1"; else fail "$1: said '$out'"; fi
}
firefox() { # NAME PROFILE-DIR... ; profiles.ini from stdin
  mkdir -p "$WORK/$1"
  local dir
  for dir in "${@:2}"; do mkdir -p "$WORK/$1/$dir"; done
  cat >"$WORK/$1/profiles.ini"
}

# As on this machine: the install opens default-release, while the profile
# manager's default is another profile
firefox install a.default b.default-release <<'EOF'
[Install4F96D1932A9F858E]
Default=b.default-release
Locked=1

[Profile1]
Name=default
IsRelative=1
Path=a.default
Default=1

[Profile0]
Name=default-release
IsRelative=1
Path=b.default-release
EOF
expect "the install's profile wins" "$WORK/install/b.default-release" "$WORK/install"

firefox manager a.default b.other <<'EOF'
[Profile0]
Name=other
IsRelative=1
Path=b.other

[Profile1]
Name=default
IsRelative=1
Path=a.default
Default=1

[General]
StartWithLastProfile=1
EOF
expect "no install: the default profile" "$WORK/manager/a.default" "$WORK/manager"

mkdir -p "$WORK/elsewhere/p"
firefox absolute <<EOF
[Profile0]
Name=p
IsRelative=0
Path=$WORK/elsewhere/p
Default=1
EOF
expect "an absolute path" "$WORK/elsewhere/p" "$WORK/absolute"

mkdir -p "$WORK/none"
expect "never run: nothing" "" "$WORK/none"

firefox two a b <<'EOF'
[InstallAAAA]
Default=a

[InstallBBBB]
Default=b
EOF
refuses "two installs, two profiles" "$WORK/two" "several Firefox installs"

firefox same a <<'EOF'
[InstallAAAA]
Default=a

[InstallBBBB]
Default=a
EOF
expect "two installs, one profile" "$WORK/same/a" "$WORK/same"

firefox gone <<'EOF'
[InstallAAAA]
Default=missing
EOF
refuses "a missing profile" "$WORK/gone" "is missing"

firefox nodefault a <<'EOF'
[Profile0]
Name=a
IsRelative=1
Path=a
EOF
refuses "no default at all" "$WORK/nodefault" "no default profile"

if ((failures)); then
  printf '%d failed\n' "$failures"
  exit 1
fi
echo "all passed"
