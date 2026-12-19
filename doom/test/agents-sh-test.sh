#!/usr/bin/env bash
# The jq filters' $s is jq's, not the shell's
# shellcheck disable=SC2016
# Tests for doom/agents.sh, against the real zellij (0.46), in a throwaway
# background session:
#   doom/test/agents-sh-test.sh
# The agent is a stub named pi: a process's name is its file's, so pgrep
# takes it for pi.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
readonly HERE
readonly AGENTS_SH="$HERE/../agents.sh"
WORK="$(mktemp -d)"
readonly WORK
readonly SESSION="agents-sh-test-$$"
# shellcheck disable=SC2329 # run by the trap
cleanup() {
  zellij kill-session "$SESSION" >/dev/null 2>&1 || true
  zellij delete-session --force "$SESSION" >/dev/null 2>&1 || true
  rm -rf "$WORK"
}
trap cleanup EXIT

failures=0
check() { # NAME COMMAND...
  local name="$1"
  shift
  if "$@"; then
    printf 'ok   %s\n' "$name"
  else
    printf 'FAIL %s\n' "$name"
    failures=$((failures + 1))
  fi
}

mkdir -p "$WORK/bin"
# No env in the shebang: it would rename the process to bash
printf '#!/bin/bash\nwhile :; do sleep 1; done\n' >"$WORK/bin/pi"
chmod +x "$WORK/bin/pi"

# A pi typed into a pane's shell, as Emacs's terminals run their agent
zellij attach --create-background "$SESSION"
for _ in $(seq 50); do
  zellij -s "$SESSION" action list-panes --json 2>/dev/null |
    jq -e 'any(.[]; .is_plugin == false)' >/dev/null && break
  sleep 0.1
done
# By id: with no client attached there is no focused pane to write to
zellij -s "$SESSION" action write-chars --pane-id terminal_0 "$WORK/bin/pi
"

# shellcheck disable=SC2329 # run by check
listed() { # JQ-FILTER: true once agents.sh lists agents matching it
  local _
  for _ in $(seq 50); do
    "$AGENTS_SH" | jq -e --arg s "$SESSION" "$1" >/dev/null && return 0
    sleep 0.1
  done
  return 1
}

check "an agent typed into a zellij pane is listed by its process" \
  listed 'any(.[]; .session == $s and .cmd == "pi" and .id == 0 and .state == "running")'
check "it is listed once" \
  listed '[.[] | select(.session == $s)] | length == 1'

# macOS has no /proc: there agents.sh asks ps. This ps answers as macOS's
# does (comm is the full path; -E appends the environment to the command),
# from /proc, and logs each call.
mkdir -p "$WORK/macbin"
cat >"$WORK/macbin/ps" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >>"$WORK/ps.log"
pid=""; env=false; field=""
while ((\$#)); do
  case "\$1" in
    -p) pid=\$2; shift ;;
    -o) field=\$2; shift ;;
    -*E*) env=true ;;
  esac
  shift
done
[[ -r /proc/\$pid/comm ]] || exit 1
if [[ "\$field" == comm= ]]; then
  printf '/opt/bin/%s\n' "\$(</proc/\$pid/comm)"
else
  line=\$(tr '\0' ' ' </proc/\$pid/cmdline)
  \$env && line+=\$(tr '\0' ' ' </proc/\$pid/environ)
  printf '%s\n' "\$line"
fi
EOF
chmod +x "$WORK/macbin/ps"

# shellcheck disable=SC2329 # run by check
listed_via_ps() { # JQ-FILTER
  (
    export AGENTS_SH_PROC="$WORK/no-proc" PATH="$WORK/macbin:$PATH"
    listed "$1"
  )
}
check "without /proc (macOS), the agent is listed through ps" \
  listed_via_ps 'any(.[]; .session == $s and .cmd == "pi" and .id == 0)'
check "ps was asked" test -s "$WORK/ps.log"

exit "$failures"
