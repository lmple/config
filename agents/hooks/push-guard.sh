#!/usr/bin/env bash
# Claude Code PreToolUse hook on Bash: asks before any git push, in auto
# mode and Code Mode too. An `ask` rule such as `Bash(git push *)` matches
# the command's text from its start, so `git -C dir push`, which Claude
# writes for a push in another directory, gets through it; this hook
# allows options between git and push.
#
# It still reads text, so a push hidden behind an alias or a script gets
# through: it stops mistakes, not a determined attempt.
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
