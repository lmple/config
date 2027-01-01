#!/usr/bin/env bash
# Tests for agents/hooks/push-guard.sh:
#   agents/test/push-guard-test.sh
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
readonly HOOK="$HERE/../hooks/push-guard.sh"

failures=0
pass() { printf 'ok   %s\n' "$1"; }
fail() {
  printf 'FAIL %s\n' "$1"
  failures=$((failures + 1))
}

# The hook's decision for a Bash COMMAND: "ask", or "" when it stays out
decision() {
  jq --null-input --arg c "$1" '{tool_name: "Bash", tool_input: {command: $c}}' |
    "$HOOK" | jq --raw-output '.hookSpecificOutput.permissionDecision // ""'
}

asks() {
  if [[ "$(decision "$1")" == ask ]]; then pass "asks: $1"; else fail "asks: $1"; fi
}
passes() {
  if [[ -z "$(decision "$1")" ]]; then pass "passes: $1"; else fail "passes: $1"; fi
}

asks 'git push'
asks 'git push origin main'
asks 'rtk git push --dry-run'
asks "cd '/home/me/repo' && git push"
asks 'git -C /home/me/repo push'
asks 'git --no-pager push --force-with-lease'
asks 'git commit -F msg.txt; git push'
asks 'git push; echo done'
asks 'git push&&echo ok'
asks '(git push)'
# shellcheck disable=SC2016 # the command as written
asks 'x=$(git push)'
asks 'bash -c "git push"'
asks '/usr/bin/git push'
asks 'git -C "/a b/c" push'
asks "git -c 'user.name=A B' push"
asks 'git --git-dir /x push'
asks $'git \\\n  push'
asks 'gh pr create --fill'
asks 'gh pr merge 3; echo done'
asks 'gh -R me/repo pr create'
# What changes something on GitHub leaves the machine as a push does
asks 'gh gist create notes.md'
asks 'gh issue create --title x'
asks 'gh issue -R me/repo comment 3 --body x'
asks 'gh pr comment 3 --body x'
asks 'gh repo create x --public --source . --push'
asks 'gh secret set NAME'
asks 'gh workflow run build.yml'
asks 'gh extension install me/x'
asks 'cd /x && rtk gh release create v1'
asks 'gh auth token'
asks 'gh auth status --show-token'
asks 'gh config get oauth_token'
asks 'gh api -X POST repos/me/repo/issues'
asks 'gh api repos/me/repo/issues -f title=x'
asks 'gh api --method=patch repos/me/repo'
asks "gh api repos/me/repo --jq '.[] | .id' -X DELETE"
asks 'gh api repos/me/repo/issues --input body.json'
asks "gh api graphql -f query='mutation { x }'"
asks $'gh api graphql -f query=\'\n  mutation { x }\''
asks 'gh api graphql -F query=@change.graphql'
# shellcheck disable=SC2016 # the command as written
asks 'gh api graphql -f query="$QUERY"'
passes 'gh pr checkout 3'
passes 'gh pr diff 3 | head'
passes 'gh issue list --search "create label"'
passes 'gh run view 3 --log'
passes 'gh repo clone me/repo'
passes 'gh auth status'
passes 'gh api repos/me/repo/pulls --paginate'
passes 'gh api -X GET search/issues -f q=x'
passes "gh api graphql -F n=3 -f query='query(\$n: Int!) { viewer { login } }'"
passes 'gh --version'
passes 'git commit -m "gh issue: fix the link"'
passes 'git stash push'
passes 'git push-notes'
passes 'gh pr list --search create'
passes 'gh pr view 3'
passes 'git status'
passes 'rtk git log --oneline -3'
passes 'git commit -m "push the fix"'
passes 'git log --grep push'

# git runs outside the sandbox: what makes it run another command asks
asks "git -c alias.x='!id' x"
asks 'git -c "alias.x=!id" x'
asks 'git -calias.x=!id x'
asks 'git -C /repo -c core.sshCommand=./x fetch'
asks 'git -c core.pager="cat; ./x" log'
asks 'git -c core.fsmonitor=./x status'
asks 'git --config-env=core.pager=X log'
asks 'git --exec-path=/tmp/x status'
asks "git config alias.x '!id'"
asks 'git config --local core.hooksPath hooks'
asks 'git config CORE.HOOKSPATH hooks'
passes 'git rebase -X theirs main'
asks 'git rebase --exec ./x main'
asks 'git rebase -x ./x main'
asks 'git bisect run ./x'
asks 'git submodule foreach ./x'
asks 'git fetch --upload-pack=./x origin'
asks 'git clone ext::./x'
asks 'GIT_SSH_COMMAND=./x git fetch'
asks 'GIT_PAGER="cat; ./x" git log'
passes 'git -c core.pager=cat log'
passes "git -c user.name='A B' -c user.email=a@b.c commit -m x"
passes 'git -c color.ui=never diff'
passes 'git config --get alias.x'
passes 'git config user.name'
passes 'GIT_PAGER=cat git log'
passes 'GIT_EDITOR=true git rebase --continue'
passes 'git rebase main'
passes 'git bisect good'
passes 'git submodule update --init'
passes 'git commit -m "about git rebase and aliases"'

if [[ -z "$(jq --null-input '{tool_name: "Read", tool_input: {file_path: "/x"}}' | "$HOOK")" ]]; then
  pass "other tools pass"
else
  fail "other tools pass"
fi

# Codex refuses an "ask" from a hook: there the hook leaves a push its own
# rules see (codex/rules/push.rules) to them, and refuses any other form
codex_status() {
  local code=0
  jq --null-input --arg c "$1" '{tool_name: "Bash", tool_input: {command: $c}}' |
    "$HOOK" codex >/dev/null 2>&1 || code=$?
  printf '%s' "$code"
}
codex_refuses() {
  if [[ "$(codex_status "$1")" == 2 ]]; then pass "codex refuses: $1"; else fail "codex refuses: $1"; fi
}
codex_leaves() {
  if [[ "$(codex_status "$1")" == 0 ]]; then pass "codex leaves: $1"; else fail "codex leaves: $1"; fi
}
codex_leaves 'git push'
codex_leaves 'git push -u origin main'
codex_leaves 'gh pr create --title "Fix it" --body '"'two
lines'"
codex_leaves 'gh pr merge 3 --squash'
codex_leaves 'gh issue comment 3 --body "Fixed"'
codex_leaves 'gh api -X POST repos/me/repo/issues -f title=x'
codex_leaves 'gh api repos/me/repo/issues'
codex_leaves 'git status'
codex_leaves 'gh pr view 3'
codex_leaves "git -c alias.x='!id' x" # stays in Codex's sandbox
codex_refuses 'git -C /home/me/repo push'
codex_refuses 'git -c a.b=c push'
codex_refuses 'gh -R me/repo pr create'
codex_refuses 'gh pr -R me/repo create'
codex_refuses 'rtk git push'
codex_refuses 'cd /x && gh issue create'
codex_refuses 'gh api repos/me/repo/issues -f title=x'
codex_refuses 'gh api repos/me/repo/issues -X POST'
codex_refuses 'gh extension install me/x'
codex_refuses 'cd /x && git push'
codex_refuses 'git push 2>&1 | tail'
codex_refuses 'FOO=1 git push'
codex_refuses 'bash -c "git push"'
# shellcheck disable=SC2016 # the command as written
codex_refuses 'git push origin "$(cat branch)"'
codex_refuses $'git push\ngit status'

# pi: the same questions, but for a git command that runs another
pi_decision() {
  jq --null-input --arg c "$1" '{tool_name: "Bash", tool_input: {command: $c}}' |
    "$HOOK" pi | jq --raw-output '.hookSpecificOutput.permissionDecision // ""'
}
if [[ "$(pi_decision 'gh gist create a.md')" == ask ]]; then pass "pi: asks"; else fail "pi: asks"; fi
if [[ -z "$(pi_decision "git -c alias.x='!id' x")" ]]; then pass "pi: passes"; else fail "pi: passes"; fi

if ((failures == 0)); then echo "all passed"; else exit 1; fi
