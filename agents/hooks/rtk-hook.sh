#!/usr/bin/env bash
# Claude Code PreToolUse hook on Bash: runs rtk's hook, given as arguments
# (`rtk-hook.sh rtk hook claude`: rtk looks for that command in the settings,
# and warns that its hook is missing without it). rtk's hook rewrites a
# command to its rtk form, so its output reaches Claude condensed.
#
# Except for the commands that Code Mode's code runs (README, "Code Mode"):
# the code reads their output itself, so rtk's summary in place of what
# `git status` or `rg -l` prints would break it, and only what the code
# returns reaches Claude anyway. Those calls have a tool_use_id starting with
# repl_ or toolu_cc_ (code.claude.com/docs/en/code-mode, "Monitor Code Mode
# with OpenTelemetry"); no output and exit 0 lets them run unchanged.
set -euo pipefail

payload=$(cat)
id=$(jq -r '.tool_use_id // ""' <<<"$payload")

case "$id" in
  repl_* | toolu_cc_*) exit 0 ;;
esac
exec "$@" <<<"$payload"
