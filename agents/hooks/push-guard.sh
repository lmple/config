#!/usr/bin/env bash
# Claude Code PreToolUse hook on Bash: asks before any git push, and before
# opening or merging a PR, as Codex does (agents/codex/rules/push.rules), in
# auto mode and Code Mode too. An `ask` rule such as `Bash(git push *)` matches
# the command's text from its start, so `git -C dir push`, which Claude
# writes for a push in another directory, gets through it; this hook
# allows options between git and push.
#
# It asks as well before a git command that names another command to run (an
# alias, a pager, `rebase --exec`...): git runs outside Claude's sandbox
# (excludedCommands in agents/claude-settings.json), and so would that one.
#
# Codex refuses an "ask" from a hook. There, as `push-guard.sh codex`, it
# leaves asking to Codex's own rules, which match a command by its first words
# only, and refuses a push or PR in any form they wouldn't see.
#
# It still reads text, so a push hidden behind a script gets through, and so
# does a command named in the config of a repository git is sent to with -C:
# it stops mistakes, not a determined attempt.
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
readonly GIT="${START}git([[:space:]]+(-[Cc]|--(git-dir|work-tree|namespace|config-env))[[:space:]]+$WORD|[[:space:]]+-$WORD)*"
readonly PUSH="${GIT}[[:space:]]+push$END"
# gh's -R takes a value, before or after pr
readonly GH_OPTIONS="([[:space:]]+(-R|--repo)[[:space:]]+$WORD|[[:space:]]+-$WORD)*"
readonly PR="${START}gh${GH_OPTIONS}[[:space:]]+pr${GH_OPTIONS}[[:space:]]+(create|merge)$END"

# Settings given for one command (-c) that can't run anything. Any other asks:
# too many of git's name a command for a list of those to stay complete.
readonly HARMLESS='^(user\.(name|email)=.*|(color|advice)\.[a-z.]+=[a-z]*|core\.pager=(cat)?|core\.(quotepath|abbrev|autocrlf)=[a-z0-9]*|(commit|tag)\.gpgsign=[a-z]*|init\.defaultbranch=.*)$'
# git config writing a setting that names a command, or a file of settings
readonly RUNS='(alias|pager|diff|merge|filter|difftool|mergetool|credential|gpg|browser|man|include|includeif|protocol|sequence|uploadpack)\.|core\.(pager|editor|sshcommand|fsmonitor|hookspath|askpass|gitproxy|attributesfile)|remote\.[^[:space:]]*\.(uploadpack|receivepack|vcs)'
readonly REST='[^;|&]*[[:space:]]'
readonly CONFIG="${GIT}[[:space:]]+config[[:space:]]($REST)?[\"']?($RUNS)[^[:space:]]*[[:space:]]+[^;|&[:space:]]"
readonly SUBCOMMANDS="${GIT}[[:space:]]+(rebase[[:space:]]($REST)?(-x|--ex)|bisect[[:space:]]+run$END|submodule[[:space:]]($REST)?foreach$END|filter-branch$END|difftool$END|mergetool$END|grep[[:space:]]($REST)?(-O|--open)|[a-z-]+[[:space:]]($REST)?(--upload-pack|--receive-pack|[\"']?ext::))"
# Variables git takes a command, or settings, from
readonly VARIABLES='(GIT_(SSH|SSH_COMMAND|PAGER|EDITOR|SEQUENCE_EDITOR|EXTERNAL_DIFF|ASKPASS|PROXY_COMMAND|EXEC_PATH|CONFIG[A-Z0-9_]*)|PAGER|EDITOR|VISUAL)'

# Every match of regexp $1 in the text on stdin; none is not an error
matches() { grep --extended-regexp --only-matching -e "$1" || [[ $? == 1 ]]; }

# Whether COMMAND has git run another command
git_runs_p() {
  local text=$1 prefix setting
  # Keys ignore case, options don't: -X is a merge option, -x runs a command
  grep --extended-regexp --ignore-case --quiet -e "$CONFIG" <<<"$text" && return 0
  grep --extended-regexp --quiet -e "$SUBCOMMANDS" <<<"$text" && return 0
  while IFS= read -r prefix; do
    [[ "$prefix" != *--exec-path=* ]] || return 0
    while IFS= read -r setting; do
      setting=${setting//[\"\'\\]/}
      setting=${setting#"${setting%%[![:space:]]*}"}
      [[ "$setting" == -c* ]] || return 0 # --config-env
      setting=${setting#-c}
      setting=${setting#"${setting%%[![:space:]]*}"}
      grep --extended-regexp --ignore-case --quiet -e "$HARMLESS" <<<"$setting" || return 0
    done < <(matches "[[:space:]](-c[[:space:]]*|--config-env[=[:space:]]+)$WORD" <<<"$prefix")
  done < <(matches "$GIT" <<<"$text")
  grep --extended-regexp --quiet -e "${START}git$END" <<<"$text" || return 1
  while IFS= read -r setting; do
    setting=${setting//[\"\'\\]/}
    [[ "${setting#*=}" =~ ^(cat|true|:|)$ ]] || return 0
  done < <(matches "(^|[[:space:];&|(])$VARIABLES=($WORD)?" <<<"$text")
  return 1
}

# Whether COMMAND is a push or PR and nothing else, its arguments plain words
# or plainly quoted: what Codex's rules see as such
bare_push_p() {
  local argument="([[:alnum:]_./:@%+,=~^#-]|'[^']*'|\"[^\"\$\`\\]*\")+"
  local bare="^(git push|gh pr (create|merge))( +$argument)*[[:space:]]*$"
  [[ "$1" =~ $bare ]]
}

# Exit code 2 refuses the call; Codex gets stderr as the reason
refuse() {
  printf 'push-guard: %s\n' "$1" >&2
  exit 2
}

ask() {
  jq --null-input --arg reason "push-guard: $1" '{hookSpecificOutput: {
    hookEventName: "PreToolUse",
    permissionDecision: "ask",
    permissionDecisionReason: $reason
  }}'
}

if [[ "${1:-}" == codex ]]; then
  if grep --extended-regexp --quiet -e "$PUSH" -e "$PR" <<<"$command" && ! bare_push_p "$command"; then
    # shellcheck disable=SC2016 # code marks, not substitutions
    refuse 'the user approves every push and PR, and is asked only for a plain one: run `git push`, `gh pr create` or `gh pr merge` as a command of its own, from the repository, with no option before the subcommand, no variable and no redirection. If this only mentions one, write the text to a file first.'
  fi
elif grep --extended-regexp --quiet -e "$PUSH" -e "$PR" <<<"$command"; then
  ask "every git push, and opening or merging a PR, needs your approval"
elif git_runs_p "$command"; then
  ask "this git command has git run another one, outside the sandbox"
fi
exit 0
