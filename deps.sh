#!/usr/bin/env bash
# The extras ./bootstrap.py hasn't taken over yet (installer/ has the
# links and the base set): it runs this with the ticked ones as flags.
# Steps run in a fixed order whatever the flag order, because later steps need
# earlier ones (Doom needs the symlinks from ./bootstrap.py --links).

set -euo pipefail

REPO_DIR="$(dirname "$(realpath "$0")")"
readonly REPO_DIR

DRY_RUN=false

usage() {
  cat <<'EOF'
Usage: ./deps.sh [options]

Run by ./bootstrap.py, which installs the base set itself.

  --doom        Also install Doom Emacs (run ./bootstrap.py --links first)
  --dry-run     Print the commands instead of running them
  -h, --help    Show this help

DEPS_DISTRO=arch|ubuntu|debian|macos overrides detection (useful with --dry-run).
EOF
}

log() { printf '\n==> %s\n' "$*"; }
warn() { printf 'warning: %s\n' "$*" >&2; }
die() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}

# Run a command given as separate arguments.
run() {
  printf '+ %s\n' "$*"
  "$DRY_RUN" || "$@"
}

# Run a shell snippet, for pipes (curl | sh), in its own shell. With
# pipefail: in `curl ... | sh` a failed download gives sh empty
# input, which it runs happily, and the step would pass with nothing installed.
run_sh() {
  printf '+ %s\n' "$1"
  "$DRY_RUN" || bash -o pipefail -c "$1"
}

detect_distro() {
  if [[ -n "${DEPS_DISTRO:-}" ]]; then
    printf '%s\n' "$DEPS_DISTRO"
    return
  fi
  if [[ "$(uname -s)" == Darwin ]]; then
    printf 'macos\n'
    return
  fi
  local id
  # shellcheck source=/dev/null
  id="$(. /etc/os-release && printf '%s' "$ID")"
  case "$id" in
    arch | endeavouros | manjaro) printf 'arch\n' ;;
    ubuntu) printf 'ubuntu\n' ;;
    debian) printf 'debian\n' ;;
    *) die "unsupported distro '$id' (set DEPS_DISTRO=arch|ubuntu|debian|macos to force)" ;;
  esac
}

pacman_install() { run sudo pacman -S --needed "$@"; }
apt_install() { run sudo apt install "$@"; }
brew_install() { run brew install "$@"; }
brew_cask() { run brew install --cask "$@"; }

# ---------------------------------------------------------------- extras

doom() {
  log "Doom Emacs"
  if [[ "$(realpath "$HOME/.config/doom" 2>/dev/null)" != "$REPO_DIR/doom" ]]; then
    die "$HOME/.config/doom does not point at $REPO_DIR/doom; run ./bootstrap.py --links first"
  fi
  if [[ ! -d "$HOME/.config/emacs" ]]; then
    run git clone --depth 1 https://github.com/doomemacs/core "$HOME/.config/emacs"
  fi
  run "$HOME/.config/emacs/bin/doom" install
}

# ---------------------------------------------------------------- main

main() {
  local want_doom=false
  local arg
  for arg in "$@"; do
    case "$arg" in
      --doom) want_doom=true ;;
      --dry-run) DRY_RUN=true ;;
      -h | --help)
        usage
        exit 0
        ;;
      *)
        usage >&2
        die "unknown option '$arg'"
        ;;
    esac
  done

  local distro
  distro="$(detect_distro)"
  [[ "$distro" == arch || "$distro" == ubuntu || "$distro" == debian || "$distro" == macos ]] ||
    die "DEPS_DISTRO must be arch, ubuntu, debian or macos"
  log "Distro: $distro$("$DRY_RUN" && printf ' (dry run)')"

  # if, not `&&`: bash disables `set -e` inside a function called from a && list
  if "$want_doom"; then doom; fi
  log "Done"
}

main "$@"
