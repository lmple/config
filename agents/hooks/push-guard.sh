#!/usr/bin/env bash
# Claude Code PreToolUse hook on Bash: asks before any git push. The
# `ask` rules in ~/.claude/settings.json do the same for the Bash tool, but
# Code Mode in auto mode ignores them (tested on 2026-12-19): a push from
# code ran without a prompt. A hook's decision still applies there.
#
# It reads the command's text, so a push hidden behind an alias or a
# script gets through: it stops mistakes, not a determined attempt.
set -euo pipefail

payload=$(cat)
[[ "$(jq --raw-output '.tool_name // ""' <<<"$payload")" == Bash ]] || exit 0
command=$(jq --raw-output '.tool_input.command // ""' <<<"$payload")

# git, then only options (-C and -c take a value), then push: matches
# `rtk git push` and `git -C dir push`, not `git commit -m "push"`
readonly PUSH='(^|[^[:alnum:]_./-])git([[:space:]]+-[Cc][[:space:]]+[^[:space:]]+|[[:space:]]+-[^[:space:]]+)*[[:space:]]+push([[:space:]]|$)'

if grep --extended-regexp --quiet -- "$PUSH" <<<"$command"; then
  jq --null-input '{hookSpecificOutput: {
    hookEventName: "PreToolUse",
    permissionDecision: "ask",
    permissionDecisionReason: "push-guard: every git push needs your approval"
  }}'
fi
exit 0
