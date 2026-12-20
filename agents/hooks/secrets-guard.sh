#!/usr/bin/env bash
# PreToolUse hook of Claude Code and Codex, which call it alike: keeps them
# out of ~/org/secrets, which is for the local model only (README,
# "Secrets"). Claude's deny rules in ~/.claude/settings.json cover its file
# tools by path, Codex's sandbox (agents/codex/config.toml) what its
# commands read; this adds what they can't see:
# - symlinks into the directory, resolved before the check;
# - Bash commands that name it, an encrypted file or gpg: while gpg-agent
#   holds the passphrase, gpg decrypts for any process without asking;
# - `emacsclient -e`, which could read a decrypted note out of an open
#   buffer without naming any file;
# - the IDE's executeCode;
# - the files a Codex patch (apply_patch) adds, changes, deletes or moves to.
# It goes by what a command says, so a command built to hide the path gets
# through; it stops mistakes and plain prompt injections, not a determined
# attacker. Since it matches words, a commit message naming gpg is refused
# too: write it to a file and use `git commit -F`.
set -euo pipefail

# Keep in sync with my/secrets-dir in doom/lisp/secrets.el
readonly SECRETS_DIR="$HOME/org/secrets"

payload=$(cat)
tool=$(jq -r '.tool_name // ""' <<<"$payload")
cwd=$(jq -r '.cwd // ""' <<<"$payload")

# Exit code 2 refuses the call; the agent gets stderr as the reason
refuse() {
  printf 'secrets-guard: %s; ~/org/secrets and encrypted files are for the local model only.\n' "$1" >&2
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
# compared to the directory; any encrypted file name counts too. Its callers
# test it, which turns set -e off inside, so a failed resolve exits here.
secret_path_p() {
  local path=$1 real secrets
  case "$path" in
    \~) path=$HOME ;;
    \~/*) path="$HOME/${path:2}" ;;
    /*) ;;
    *) path="${cwd:-$PWD}/$path" ;;
  esac
  real=$(resolve "$path") || exit 1
  secrets=$(resolve "$SECRETS_DIR") || exit 1
  [[ "$real" == "$secrets" || "$real" == "$secrets"/* ||
    "$real" == *.gpg || "$real" == *.age || "$path" == *.gpg || "$path" == *.age ]]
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
      'pinentry'
      'emacsclient.*[[:space:]](-[[:alnum:]]*e|--eval)([[:space:]=]|$)'
    )
    for pattern in "${patterns[@]}"; do
      if grep -Eiq -- "$pattern" <<<"$command"; then
        refuse "this command names gpg, an encrypted file, the secrets directory or emacsclient --eval"
      fi
    done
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
