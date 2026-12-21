#!/usr/bin/env bash
# Claude Code PreToolUse hook on Bash: asks before any git push, and before
# opening or merging a PR, as Codex does (agents/codex/rules/push.rules), in
# auto mode and Code Mode too. An `ask` rule such as `Bash(git push *)` matches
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
# A line continued with a backslash is one line
command=${command//$'\\\n'/ }

# A word, its quoted parts whole: "/a b/c", user.name='A B'
readonly WORD="(\"[^\"]*\"|'[^']*'|[^[:space:]\"'])+"
# Before a command's name (a path to it too), and after a subcommand's
readonly START='(^|[^[:alnum:]_.-])' END='([^[:alnum:]_-]|$)'
# git, then only options (these take a value), then push: matches
# `rtk git push` and `git -C dir push`, not `git commit -m "push"`
readonly PUSH="${START}git([[:space:]]+(-[Cc]|--(git-dir|work-tree|namespace|config-env))[[:space:]]+$WORD|[[:space:]]+-$WORD)*[[:space:]]+push$END"
# gh's -R takes a value, before or after pr
readonly GH_OPTIONS="([[:space:]]+(-R|--repo)[[:space:]]+$WORD|[[:space:]]+-$WORD)*"
readonly PR="${START}gh${GH_OPTIONS}[[:space:]]+pr${GH_OPTIONS}[[:space:]]+(create|merge)$END"

if grep --extended-regexp --quiet -e "$PUSH" -e "$PR" <<<"$command"; then
  jq --null-input '{hookSpecificOutput: {
    hookEventName: "PreToolUse",
    permissionDecision: "ask",
    permissionDecisionReason: "push-guard: every git push, and opening or merging a PR, needs your approval"
  }}'
fi
exit 0
