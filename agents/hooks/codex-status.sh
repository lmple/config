#!/usr/bin/env bash
# Codex hook on each event that changes what Codex is doing: reports it to
# Codex's terminal with OSC 7501, as Claude Code does itself and
# pi/extensions/status.ts does for pi. zellij reads it (doom/agents.sh, so
# Emacs's agents list), and so does ghostel: Codex shows as working, waiting
# for your approval, or done.
#
# Codex runs each hook in a session of its own, with no terminal, so
# /dev/tty won't do: the sequence goes to the terminal of the nearest
# ancestor that has one, the Codex you see. With none (codex exec without a
# terminal), there is nothing to report to. Codex reads the hook's stdout:
# {} is the one answer every event accepts and none acts on.
set -euo pipefail

payload=$(cat)
printf '{}\n'

# The fields of the sequence for this event, as pi sends them
case "$(jq -r '.hook_event_name // ""' <<<"$payload")" in
  UserPromptSubmit | PostToolUse) fields=state=working:app=codex ;;
  PermissionRequest)
    what=$(jq -r '(.tool_input.description // (.tool_input.command
        | if type == "array" then join(" ") else . end) // .tool_name // "")
      | tostring | .[0:200]' <<<"$payload")
    fields="state=blocked:app=codex:kind=permission:msg=$(printf '%s' "$what" | base64 | tr -d '\n')"
    ;;
  Stop) fields=state=done:app=codex ;;
  Interrupt) fields=state=idle:app=codex ;;
  SessionEnd) fields=state=clear ;;
  *) exit 0 ;;
esac

# The terminal of the nearest ancestor that has one; ps says it on Linux and
# macOS alike ("?" or "??" for none)
terminal() {
  local pid=$PPID ppid tty
  while ((pid > 1)); do
    read -r ppid tty < <(ps -o ppid= -o tty= -p "$pid") || return 1
    if [[ -n "$tty" && "$tty" != "?" && "$tty" != "??" ]]; then
      printf '/dev/%s\n' "$tty"
      return 0
    fi
    pid=$ppid
  done
  return 1
}

# CODEX_STATUS_TTY: where to write instead, for the tests
tty=${CODEX_STATUS_TTY:-$(terminal)} || exit 0
printf '\033]7501;%s\033\134' "$fields" >"$tty"
