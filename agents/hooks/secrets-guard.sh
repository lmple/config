#!/usr/bin/env bash
# PreToolUse hook of Claude Code and Codex, which call it alike: keeps them
# out of ~/org/secrets, which is for the local model only (README,
# "Secrets"), and out of .env files, wherever they are. Claude's deny rules in ~/.claude/settings.json cover its file
# tools by path, Codex's sandbox (agents/codex/config.toml) what its
# commands read; this adds what they can't see:
# - symlinks into the directory, resolved before the check;
# - Bash commands that name it, by a relative path too, a .env file, an
#   encrypted one or gpg: while gpg-agent holds the passphrase, gpg decrypts
#   for any process without asking;
# - `emacsclient -e`, in any spelling, which could read a decrypted note out of an open
#   buffer without naming any file;
# - the IDE's executeCode;
# - the files a Codex patch (apply_patch) adds, changes, deletes or moves to.
# It goes by what a command says, so a command built to hide the path gets
# through; it stops mistakes and plain prompt injections, not a determined
# attacker. A search of a whole directory names no file: git ignores .env
# files as a rule, and rg skips those. Since it matches words, a commit message naming gpg is refused
# too: write it to a file and use `git commit -F`.
set -euo pipefail

# Keep in sync with my/secrets-dir in doom/lisp/secrets.el
readonly SECRETS_DIR="$HOME/org/secrets"

payload=$(cat)
tool=$(jq -r '.tool_name // ""' <<<"$payload")
cwd=$(jq -r '.cwd // ""' <<<"$payload")

# Exit code 2 refuses the call; the agent gets stderr as the reason
refuse() {
  printf 'secrets-guard: %s; ~/org/secrets and encrypted files are for the local model only, .env files for no agent.\n' "$1" >&2
  exit 2
}

# PATH, absolute, with every symlink resolved: GNU's realpath -m, which
# macOS's realpath lacks. Parts that don't exist yet are kept as written;
# . and .. apply where they stand, after the symlinks before them. A symlink
# loop fails rather than guess.
resolve() {
  local rest=$1 out="" part target hops=0
  while [[ -n "$rest" ]]; do
    part=${rest%%/*}
    if [[ "$rest" == */* ]]; then rest=${rest#*/}; else rest=""; fi
    case "$part" in
      "" | .) continue ;;
      ..)
        out=${out%/*}
        continue
        ;;
    esac
    if [[ -L "$out/$part" ]]; then
      if ((++hops > 40)); then
        printf 'secrets-guard: symlink loop at %s\n' "$out/$part" >&2
        return 1
      fi
      target=$(readlink -- "$out/$part")
      [[ "$target" == /* ]] || target="$out/$target"
      rest="$target${rest:+/$rest}"
      out=""
    else
      out="$out/$part"
    fi
  done
  printf '%s\n' "${out:-/}"
}

# PATH as the tool reads it, made absolute and with symlinks resolved, then
# compared to the directory; an encrypted or .env file's name counts too. Its callers
# test it, which turns set -e off inside, so a failed resolve exits here.
secret_path_p() {
  local path real
  path=$(absolute "$1" "${cwd:-$PWD}")
  real=$(resolve "$path") || exit 1
  in_secrets_p "$path" || secret_name_p "$path" || secret_name_p "$real"
}

# Whether PATH's last part, or a glob's, is the name of a file that is secret
# wherever it is: the names in Claude's deny rules
secret_name_p() {
  case "${1##*/}" in
    *.gpg | *.age | .env | .env[.*?[\{]*) return 0 ;;
    *) return 1 ;;
  esac
}

# PATH made absolute from directory BASE
absolute() {
  case "$1" in
    \~) printf '%s\n' "$HOME" ;;
    \~/*) printf '%s\n' "$HOME/${1:2}" ;;
    /*) printf '%s\n' "$1" ;;
    *) printf '%s\n' "$2/$1" ;;
  esac
}

# Whether absolute PATH is the directory or inside it
in_secrets_p() {
  local real secrets
  real=$(resolve "$1") || exit 1
  secrets=$(resolve "$SECRETS_DIR") || exit 1
  [[ "$real" == "$secrets" || "$real" == "$secrets"/* ]]
}

# Whether COMMAND names the directory by a path relative to where it runs or
# to a directory it goes to (cd, pushd, git -C): `cd ~/org && cat secrets/a`.
# Its words are checked from each of those; only the words holding the
# directory's name, since each check resolves a path.
relative_secret_p() {
  local text=$1 here="${cwd:-$PWD}" word base going=0
  local -a bases
  in_secrets_p "$here" && return 0
  bases=("$here")
  # shellcheck disable=SC2016 # the command's own text, unexpanded
  text=${text//'${HOME}'/$HOME}
  # shellcheck disable=SC2016
  text=${text//'$HOME'/$HOME}
  while IFS= read -r word; do
    [[ -n "$word" ]] || continue
    if ((going)); then
      [[ "$word" != -* ]] || continue # cd -P DIR
      going=0
      here=$(absolute "$word" "$here")
      in_secrets_p "$here" && return 0
      bases+=("$here")
    elif [[ "$word" == cd || "$word" == pushd || "$word" == -C ]]; then
      going=1
      continue
    fi
    [[ "$word" == *"${SECRETS_DIR##*/}"* ]] || continue
    for base in "${bases[@]}"; do
      in_secrets_p "$(absolute "$word" "$base")" && return 0
    done
  done < <(tr -s '[:space:];&|()<>"\047`=' '\n' <<<"$text")
  return 1
}

check_path() {
  [[ -z "$1" ]] || ! secret_path_p "$1" || refuse "$tool would reach $1"
}

case "$tool" in
  Bash)
    command=$(jq -r '.tool_input.command // ""' <<<"$payload")
    patterns=(
      'org/secrets'
      "${SECRETS_DIR//./\\.}"
      # gpg, gpg2, gpgconf, gpg-connect-agent..., and any .gpg file or socket
      '(^|[^[:alnum:]_.-])gpg'
      '\.(gpg|age)([^[:alnum:]_]|$)'
      # .env and .env.local, not process.env, .envrc or a virtualenv's .env/bin
      '(^|[^[:alnum:]_.-])\.env(\.[[:alnum:]_.-]*)?([^[:alnum:]_./-]|$)'
      'pinentry'
      # -e in a group of short options, and any prefix of -eval or --eval
      'emacsclient.*[[:space:]](-[[:alnum:]]*e[[:alnum:]]*|--e[[:alpha:]]*)([[:space:]=]|$)'
    )
    # As written, then as the shell reads it: a continued line joined, quotes
    # and backslashes gone
    bare=${command//$'\\\n'/ }
    bare=${bare//[\"\'\\]/}
    for pattern in "${patterns[@]}"; do
      if grep -Eiq -- "$pattern" <<<"$command"$'\n'"$bare"; then
        refuse "this command names gpg, an encrypted or .env file, the secrets directory or emacsclient --eval"
      fi
    done
    ! relative_secret_p "$command" || refuse "this command reaches the secrets directory"
    ;;
  Read | Edit | Write | MultiEdit)
    check_path "$(jq -r '.tool_input.file_path // ""' <<<"$payload")"
    ;;
  NotebookEdit)
    check_path "$(jq -r '.tool_input.notebook_path // ""' <<<"$payload")"
    ;;
  Grep | Glob)
    path=$(jq -r '.tool_input.path // ""' <<<"$payload")
    check_path "$path"
    # Glob's pattern, and Grep's glob filter, can name the directory or *.gpg
    for field in pattern glob; do
      value=$(jq -r --arg f "$field" '.tool_input[$f] // ""' <<<"$payload")
      [[ "$tool" == Grep && "$field" == pattern ]] && continue
      [[ -z "$value" ]] || check_path "${path:+$path/}$value"
    done
    ;;
  apply_patch)
    while IFS= read -r path; do
      check_path "$path"
    done < <(jq -r '.tool_input.command // ""' <<<"$payload" |
      sed -n -E 's/^\*\*\* (Add File|Update File|Delete File|Move to): //p')
    ;;
  mcp__ide__executeCode)
    refuse "executeCode runs arbitrary code"
    ;;
esac
exit 0
