#!/usr/bin/env bash
# The coding agents running in zellij panes, and which of them wait for you,
# for Emacs's agents list (doom/lisp/agents.el, C-c o a). An agent in a
# ghostel buffer of its own (Emacs's Claude, pi in plain M-x ghostel)
# reports to ghostel instead: the list reads that one from Emacs itself.
#
# An agent is found by its process: zellij knows a pane only by the command
# it started, the shell the agent was typed into. Each agent inherits its
# pane's ZELLIJ_SESSION_NAME and ZELLIJ_PANE_ID from that shell.
# Its state comes from zellij 0.46, which tracks each pane's
# (`list-panes --json` .attention), set by Claude Code itself: Working while
# it runs, NeedsYou when it asks. pi sets nothing, so it shows as running.
#
#   agents.sh   print the agents as one JSON array, waiting first
set -euo pipefail

# Process names that count as agents, as pgrep matches them
readonly AGENTS='claude|pi'
# The helpers' session (agents/agent-helper): its agents are listed by
# lisp/agent-helpers.el, as helpers
readonly HELPERS_SESSION=agent-helpers
# Where Linux shows each process. macOS has none, and ps stands in; the
# tests point this elsewhere to take that path on Linux too.
readonly PROC="${AGENTS_SH_PROC:-/proc}"

# Every agent in a zellij session, one "SESSION<TAB>PANE<TAB>NAME" line each.
# A process that ends while it is read is skipped.
agent_processes() {
  local pid name env session pane
  while read -r pid; do
    if [[ -d "$PROC" ]]; then
      name="$(<"$PROC/$pid/comm")" 2>/dev/null || continue
      env="$(tr '\0' '\n' <"$PROC/$pid/environ")" 2>/dev/null || continue
    else
      # macOS: comm is the executable's path, and -E appends the environment
      # to the command line, one VAR=value per word (session names and pane
      # ids hold no spaces)
      name="$(ps -p "$pid" -o comm=)" || continue
      name="${name##*/}"
      env="$(ps -wwE -p "$pid" -o command= | tr ' ' '\n')" || continue
    fi
    session="$(sed -n 's/^ZELLIJ_SESSION_NAME=//p' <<<"$env")"
    pane="$(sed -n 's/^ZELLIJ_PANE_ID=//p' <<<"$env")"
    if [[ -n "$session" && -n "$pane" && "$session" != "$HELPERS_SESSION" ]]; then
      printf '%s\t%s\t%s\n' "$session" "$pane" "$name"
    fi
  done < <(pgrep -x "$AGENTS" || true)
}

# Every agent's pane, one JSON object per line. An agent that runs another
# in its pane (pi starting claude, say) counts once. A session that quits
# meanwhile is skipped rather than failing the list.
agent_panes() {
  local found session agents
  found="$(agent_processes | sort -u)"
  [[ -n "$found" ]] || return 0
  while read -r session; do
    # Pane id -> agent name, the first agent of each pane
    agents="$(awk -F '\t' -v s="$session" '$1 == s { print $2 "\t" $3 }' <<<"$found" |
      jq -Rn 'reduce (inputs | split("\t")) as [$pane, $name] ({}; .[$pane] //= $name)')"
    zellij -s "$session" action list-panes --all --json 2>/dev/null |
      jq -c --arg session "$session" --argjson agents "$agents" '
        .[]
        | select(.is_plugin == false and .exited != true)
        | $agents[.id | tostring] as $cmd
        | select($cmd)
        | (.attention // {}) as $a
        | {session: $session, id: .id, pane: .title, cmd: $cmd,
           text: ($a.text // ""),
           state: (if $a.muted == true then "running"
                   elif $a.status == "NeedsYou"
                        or ($a.status // "" | test("^(Waiting|Needs)"))
                        or ($a.status == "Done" and $a.seen != true) then "waiting"
                   elif $a.status == "Working" then "working"
                   else "running" end)}' ||
      true
  done < <(cut -f 1 <<<"$found" | sort -u)
}

# The agents as one JSON array, waiting first, then working
ordered_agents() {
  agent_panes | jq -sc 'sort_by({waiting: 0, working: 1, running: 2}[.state], .session, .pane)'
}

case "${1:-}" in
  "") ordered_agents ;;
  *)
    sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//' >&2
    exit 2
    ;;
esac
