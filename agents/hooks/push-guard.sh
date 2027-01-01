#!/usr/bin/env bash
# Claude Code PreToolUse hook on Bash: asks before any git push, and before
# any gh command that changes something on GitHub or shows its token, as Codex
# does (agents/codex/rules/push.rules), in auto mode and Code Mode too: a
# gist, an issue or an API call publishes as well as a push does. An `ask`
# rule such as `Bash(git push *)` matches the command's text from its start,
# so `git -C dir push`, which Claude writes for a push in another directory,
# gets through it; this hook allows options between git and push.
#
# It asks as well before a git command that names another command to run (an
# alias, a pager, `rebase --exec`...): git runs outside Claude's sandbox
# (excludedCommands in agents/claude-settings.json), and so would that one.
#
# Codex refuses an "ask" from a hook. There, as `push-guard.sh codex`, it
# leaves asking to Codex's own rules, which match a command by its first words
# only, and refuses a push or a GitHub change in any form they wouldn't see.
#
# pi calls it as `push-guard.sh pi` (agents/pi/extensions/confirm-bash.ts):
# without a sandbox there, a git command that runs another is like any other.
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
# A command in one of gh's groups. What isn't known to read counts as a
# change, so one that gh adds later does too.
readonly GH_GROUP='(agent-task|alias|attestation|auth|cache|codespace|config|discussion|extension|gist|gpg-key|issue|label|org|pr|project|release|repo|ruleset|run|secret|skill|ssh-key|variable|workflow)'
readonly GH_ACTION="$GH_GROUP${GH_OPTIONS}[[:space:]]+[\"']?([a-z][a-z-]*)"
# gh config can print the token, so none of it is here
readonly GH_READS='^(pr checkout|(repo|gist) clone|repo (gitignore|license|read-dir|read-file|set-default)|project (field|item)-list|(agent-task|alias|attestation|auth|cache|codespace|discussion|extension|gist|gpg-key|issue|label|org|pr|project|release|repo|ruleset|run|secret|skill|ssh-key|variable|workflow) (check|checks|diff|download|get|list|ls|preview|search|status|trusted-root|verify|verify-asset|view|watch))$'
# gh api and its arguments, up to the end of the command
readonly GH_API="${START}gh${GH_OPTIONS}[[:space:]]+api([[:space:]]+(\"[^\"]*\"|'[^']*'|>&|[^[:space:]\"';|&])+)*"
readonly API_METHOD="[[:space:]](-[a-zA-Z]*X|--method)[[:space:]=]*[\"']?"
readonly API_FIELDS='[[:space:]](-i?[fF]|--field|--raw-field|--input)'
# The changes Codex's rules ask about, as they write them:
# installer/tests/test_push_rules.py keeps the two the same
readonly GH_ASKED='agent-task create|auth token|cache delete|discussion comment|discussion create|discussion edit|gist create|gist delete|gist edit|gist new|gist rename|issue close|issue comment|issue create|issue delete|issue develop|issue edit|issue lock|issue new|issue pin|issue reopen|issue transfer|issue unlock|issue unpin|label clone|label create|label delete|label edit|label new|pr close|pr comment|pr create|pr edit|pr lock|pr merge|pr new|pr ready|pr reopen|pr revert|pr review|pr unlock|pr update-branch|project close|project copy|project create|project delete|project edit|project field-create|project field-delete|project item-add|project item-archive|project item-create|project item-delete|project item-edit|project link|project mark-template|project unlink|release create|release delete|release delete-asset|release edit|release new|release upload|repo archive|repo autolink|repo create|repo delete|repo deploy-key|repo edit|repo fork|repo new|repo rename|repo sync|repo unarchive|run cancel|run delete|run rerun|secret delete|secret set|ssh-key add|ssh-key delete|variable delete|variable set|workflow disable|workflow enable|workflow run'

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

# Whether CALL, a whole `gh api` command, changes something. gh sends a POST
# once there are fields, unless told otherwise; GraphQL's queries are POSTs too.
api_changes_p() {
  local call=$1 method
  local -a methods=()
  while IFS= read -r method; do
    methods+=("$method")
  done < <(matches "${API_METHOD}[a-zA-Z]*" <<<"$call")
  if ((${#methods[@]})); then
    for method in "${methods[@]}"; do
      [[ "$method" =~ ([Gg][Ee][Tt]|[Hh][Ee][Aa][Dd])$ ]] || return 0
    done
    return 1
  fi
  if grep --extended-regexp --quiet -e "[[:space:]][\"']?/?graphql([\"'[:space:]]|$)" <<<"$call"; then
    # A query that isn't in the command could be a mutation
    grep --extended-regexp --quiet -e 'mutation|--input|=@|\$\(|`|query="?\$' <<<"$call"
    return
  fi
  grep --extended-regexp --quiet -e "$API_FIELDS" <<<"$call"
}

# Whether COMMAND has gh change something on GitHub or show its token
gh_changes_p() {
  local found
  while IFS= read -r found; do
    [[ "$found" =~ [[:space:]]$GH_ACTION$ ]] || continue
    [[ "${BASH_REMATCH[1]} ${found##*[[:space:]\"\']}" =~ $GH_READS ]] || return 0
  done < <(matches "${START}gh${GH_OPTIONS}[[:space:]]+$GH_ACTION" <<<"$1")
  grep --extended-regexp --quiet -e "${START}gh[[:space:]]+auth[[:space:]]+status[[:space:]]([^;|&]*[[:space:]])?(-[a-z]*t|--show-token)" <<<"$1" && return 0
  # On one line: a quoted query can have several
  while IFS= read -r found; do
    api_changes_p "$found" && return 0
  done < <(matches "$GH_API" <<<"${1//$'\n'/;}")
  return 1
}

# Whether COMMAND pushes or changes something on GitHub
leaves_p() {
  grep --extended-regexp --quiet -e "$PUSH" <<<"$1" || gh_changes_p "$1"
}

# Whether COMMAND is a push or a GitHub change and nothing else, its
# arguments plain words or plainly quoted: what Codex's rules see as such
bare_p() {
  local argument="([[:alnum:]_./:@%+,=~^#-]|'[^']*'|\"[^\"\$\`\\]*\")+"
  local bare="^(git push|gh ($GH_ASKED)|gh api (-X|--method) (POST|PUT|PATCH|DELETE))( +$argument)*[[:space:]]*$"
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

readonly AGENT=${1:-claude}
if [[ "$AGENT" == codex ]]; then
  if leaves_p "$command" && ! bare_p "$command"; then
    # shellcheck disable=SC2016 # code marks, not substitutions
    refuse 'the user approves every push and every change on GitHub, and is asked only for a plain one: run `git push`, `gh pr create`, `gh issue comment`... as a command of its own, from the repository, with no option before the subcommand, no variable and no redirection, and an API call as `gh api -X METHOD ...`, the method first. If that is refused too, leave it to the user. If this only mentions one, write the text to a file first.'
  fi
elif leaves_p "$command"; then
  ask "every git push, and every gh command that changes something on GitHub or shows its token, needs your approval"
elif [[ "$AGENT" == claude ]] && git_runs_p "$command"; then
  ask "this git command has git run another one, outside the sandbox"
fi
exit 0
