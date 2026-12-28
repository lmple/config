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

# The directory by a relative path, from where the command runs or goes
bash_in() { jq -cn --arg d "$1" --arg c "$2" '{tool_name: "Bash", cwd: $d, tool_input: {command: $c}}'; }
mkdir -p "$WORK/org/secrets" "$WORK/proj/secrets"
ln -s "$WORK/org/secrets" "$WORK/proj/notes"
refuses 'Bash after a cd next to them' "$(bash_command 'cd ~/org && cat secrets/a.org')"
# shellcheck disable=SC2016 # the command as written
refuses 'Bash after a cd by $HOME' "$(bash_command 'cd "$HOME/org"; cat ./secrets/a.org')"
refuses 'Bash after two cds' "$(bash_in "$WORK" 'cd org; cd secrets; cat a.org')"
refuses 'Bash next to them' "$(bash_in "$WORK/org" 'cat secrets/a.org')"
refuses 'Bash in them' "$(bash_in "$WORK/org/secrets" 'cat a.org')"
refuses 'Bash with -C' "$(bash_in "$WORK" 'git -C org log -- secrets/a.org')"
refuses 'Bash after a cd through a link' "$(bash_in "$WORK/proj" 'cd notes && cat a.org')"
allows "Bash in a project's own secrets" "$(bash_in "$WORK/proj" 'cat secrets/x.yml')"
allows 'Bash saying the word elsewhere' "$(bash_in "$WORK/proj" 'cd ~/proj && echo "no secrets here"')"
refuses 'Bash naming it bare' "$(bash_in "$WORK/org" 'grep -r token secrets')"

# emacsclient's eval, however it is written: any prefix of --eval, one dash
# or two, quoted, or on a continued line
for option in -e -ne -en --eval --ev --e -eval '"-e"' "'--eval'" '\-e' '--ev"al"' $'\\\n -e'; do
  refuses "emacsclient $option" "$(bash_command "emacsclient $option '(+ 1 1)'")"
done
refuses 'emacsclient with its name quoted' "$(bash_command "emacs'client' -e '(+ 1 1)'")"
refuses 'Bash naming the secrets in quotes' "$(bash_command 'cat ~/org/"secrets"/a.org')"
allows 'emacsclient opening a file' "$(bash_command 'emacsclient -n -r notes-e.org')"
allows 'emacsclient in a new frame' "$(bash_command 'emacsclient --create-frame src/main.py')"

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


# Paths: symlinks, .., ~ and loops. Each runs twice: as is, then with a
# realpath that has no -m, as on macOS.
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

# The files every guard refuses, and those it must not, by each route here
cases() { jq -r --arg list "$1" '.[$list][]' "$HERE/secret-paths.json"; }
while IFS= read -r file; do
  refuses "Read $file" "$(read_file "$file")"
  refuses "Bash cat $file" "$(bash_command "cat $file")"
  refuses "a patch to $file" "$(patch "$WORK" "*** Update File: $WORK/${file#"~/"}")"
done < <(cases refused)
while IFS= read -r file; do
  allows "Read $file" "$(read_file "$file")"
  allows "Bash cat $file" "$(bash_command "cat $file")"
  allows "a patch to $file" "$(patch "$WORK" "*** Update File: $WORK/${file#"~/"}")"
done < <(cases allowed)
refuses 'Bash sourcing a .env file' "$(bash_command 'set -a; . ./.env; env')"
refuses 'Bash reading .env files by a pattern' "$(bash_command 'cat .env*')"
refuses 'Grep in .env files by a glob' "$(jq -cn '{tool_name: "Grep", tool_input: {pattern: "KEY", glob: "**/.env*"}}')"
allows 'Bash with process.env' "$(bash_command 'node -e "console.log(process.env.HOME)"')"
allows 'Bash in a virtualenv named .env' "$(bash_command '.env/bin/python x.py')"

if ((failures)); then
  printf '%d failed\n' "$failures"
  exit 1
fi
printf 'all passed\n'