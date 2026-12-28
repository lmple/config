#!/usr/bin/env bash
# The MCP server "emacs" as agents start it: mcp-server-lib's stdio script
# (emacs-mcp-lib.sh, beside this one), told which agent is calling. The
# worktree tools (doom/lisp/worktrees.el) report back to that agent, and
# open_file (doom/lisp/open-file.el) goes to its workspace. Nothing in an MCP
# request says who sent it: its terminal's environment does. doom/lisp/emacs-tools.el
# installs both in ~/.local/share/emacs-mcp.
set -euo pipefail

# As agents/agent-helper tells them apart: Claude in Emacs (claude-code-ide)
# by its IDE port, any other agent by its terminal's buffer
if [[ -n "${CLAUDE_CODE_SSE_PORT:-}" ]]; then
  caller="claude:$CLAUDE_CODE_SSE_PORT"
elif [[ -n "${MY_TERMINAL_BUFFER:-}" ]]; then
  caller="terminal:$MY_TERMINAL_BUFFER"
else
  caller=""
fi

# Overwritten, not defaulted: an agent can't pass for another
jq --unbuffered --compact-output --arg caller "$caller" '
  if type == "object" and .method == "tools/call"
    and ((.params.name // "") | test("^open_file$|_worktrees?$"))
  then .params.arguments.caller = $caller
  else . end' |
  "$(dirname "${BASH_SOURCE[0]}")/emacs-mcp-lib.sh" "$@"
