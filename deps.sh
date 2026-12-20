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

  --heavy       Also install TeX Live, LanguageTool, PlantUML (several GB)
  --firewall    Also install and configure ufw (deny inbound, allow outbound;
                Linux only)
  --clamav      Also install ClamAV and enable its signature updater and
                scanning daemon (clamd, about 1 GB of RAM); scans are manual
                (Linux only)
  --llama       Also install llama.cpp with the llama.app installer, on every
                distro: CUDA/ROCm/Vulkan/CPU build into ~/.local/bin/llama
                (Linux only)
  --hyprland    Also install the Hyprland desktop: Waybar, lock, idle, wifi
                and power tools (Arch only)
  --greeter     Replace SDDM with greetd + tuigreet, a text login screen in
                the active theme (Arch only; from the next boot)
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

heavy() {
  local distro=$1
  log "Heavy extras"
  if [[ "$distro" == arch ]]; then
    # LaTeX (Doom latex): the texlive group is the full TeX Live minus languages,
    # so add French. It brings latexmk and chktex (Doom's checker) via
    # texlive-binextra. biber backs biblatex, and the perl
    # modules let texlab format with latexindent.
    pacman_install texlive texlive-langfrench biber texlab \
      perl-yaml-tiny perl-file-homedir
    # Grammar checking, PlantUML
    pacman_install languagetool plantuml
  elif [[ "$distro" == macos ]]; then
    # MacTeX without its GUI apps: the full TeX Live, latexmk, chktex and
    # biber included
    brew_cask mactex-no-gui
    brew_install texlab languagetool plantuml
  else
    # texlive-full is the full TeX Live, every language included, and already
    # pulls in latexmk, chktex and biber
    apt_install texlive-full
    # Debian 13 does not package texlab; Doom's latex module is enabled
    # without +lsp, so it works without it
    if [[ "$distro" == ubuntu ]]; then
      apt_install texlab
    fi
    # PlantUML; LanguageTool is not packaged on Debian or Ubuntu, Doom's
    # grammar module just warns without it
    apt_install plantuml
  fi
}

firewall() {
  local distro=$1
  log "Firewall (ufw)"
  if [[ "$distro" == macos ]]; then
    warn "--firewall is Linux only; macOS has its own (System Settings, Network, Firewall); skipping"
    return 0
  fi
  if [[ "$distro" == arch ]]; then
    pacman_install ufw
    # EndeavourOS enables firewalld out of the box; two firewalls rewriting the
    # same nftables rules conflict, so turn it off first
    if systemctl list-unit-files firewalld.service >/dev/null 2>&1; then
      run sudo systemctl disable --now firewalld
    fi
    run sudo systemctl enable --now ufw # loads the rules at boot
  else
    # Ubuntu ships ufw installed but inactive, Debian does not install it
    apt_install ufw
  fi
  run sudo ufw default deny incoming
  run sudo ufw default allow outgoing
  # No KDE Connect ports (1714-1764): the desktop is mostly Hyprland, which
  # doesn't start kdeconnectd, so they would be open with nothing behind them
  # Only if this machine runs an SSH server: rate-limit repeated login attempts
  # run sudo ufw limit ssh
  run sudo ufw enable
  run sudo ufw status verbose
}

clamav() {
  local distro=$1
  log "ClamAV"
  if [[ "$distro" == macos ]]; then
    warn "--clamav is Linux only (its daemon runs under systemd); skipping"
    return 0
  fi
  if [[ "$distro" == arch ]]; then
    pacman_install clamav
  else
    # Debian and Ubuntu split the daemon and the updater into their own packages
    apt_install clamav clamav-daemon clamav-freshclam
  fi
  # clamd's unit only starts once the signatures exist (ConditionPathExistsGlob),
  # so `enable --now` alone would skip it until the next boot: fetch them first.
  # Debian/Ubuntu start the updater on install, and a second freshclam fails on
  # its lock, so stop it for the first fetch.
  if ! compgen -G '/var/lib/clamav/main.c[vl]d' >/dev/null; then
    run sudo systemctl stop clamav-freshclam
    run sudo freshclam
  fi
  # The updater keeps the signatures current; clamd keeps them loaded so
  # `clamdscan` is fast. Nothing scans on its own: no schedule, no on-access.
  run sudo systemctl enable --now clamav-freshclam clamav-daemon
}

llama() {
  local distro=$1
  log "llama.cpp"
  # The local model's services are systemd units (systemd/), which macOS
  # doesn't have
  if [[ "$distro" == macos ]]; then
    warn "--llama is Linux only; skipping"
    return 0
  fi
  # llama.app's installer on every distro, Arch included: it picks the CUDA,
  # ROCm, Vulkan or CPU build itself, needs no sudo, and puts one `llama`
  # binary (llama serve, llama cli) in ~/.local/bin. That binary links no
  # ggml or CUDA runtime from the system, only the driver's libcuda, so a
  # distro upgrade can't break it: Arch's split llama-cpp did when ggml 1.0
  # changed its soname before llama-cpp was rebuilt. A re-run updates it to
  # the latest build, and does nothing when it is already there.
  run_sh 'curl -LsSf https://llama.app/install.sh | sh'
  # llama/serve.sh no longer runs a distro package's llama-server
  if [[ -e /usr/bin/llama-server || -e /usr/local/bin/llama-server ]]; then
    warn "a distro llama.cpp is still installed (llama-server); it is unused now, remove it with your package manager (Arch: sudo pacman -Rns llama-cpp ggml-cuda ggml)"
  fi
}

hyprland() {
  local distro=$1
  log "Hyprland desktop"
  # Debian/Ubuntu package Hyprland late or not at all, and hypr/hyprland.lua
  # needs 0.57+ (the Lua config)
  if [[ "$distro" != arch ]]; then
    warn "--hyprland is Arch only; skipping"
    return 0
  fi
  # Everything hypr/ and waybar/ start or bind: the compositor, its lock and
  # idle daemons, the bar, the launcher and power menu (wofi), screenshots
  # (grim, slurp; wl-clipboard is in the base set), the wifi tray applet,
  # a polkit agent, Super+Shift+E's COSMIC Files and Super+B's Firefox (also
  # in the base set, but here for --skip-base --hyprland), the audio mixer and
  # power profiles,
  # whose daemon must also be running for the bar to switch them, and the
  # notification daemon (mako; Plasma's only runs inside Plasma) with the
  # notify-send that the battery alerts use (libnotify), and btop, which a
  # click on the bar's CPU module opens. Fonts: JetBrainsMono Nerd Font for
  # Waybar, mako and hyprlock (in the base set too, but here for --skip-base
  # --hyprland), and Noto Sans as Waybar's fallback.
  pacman_install hyprland hyprlock hypridle hyprpaper waybar wofi grim slurp \
    network-manager-applet polkit-gnome cosmic-files firefox pavucontrol power-profiles-daemon \
    mako libnotify btop ttf-jetbrains-mono-nerd noto-fonts
  run sudo systemctl enable --now power-profiles-daemon
}

# The login screen (docs/setup.org, "Login screen"): greetd + tuigreet, in the active
# theme, instead of SDDM. The greeter user can't read ~ (mode 700), so it
# gets copies in /etc. Takes effect at the next boot: switching display
# managers now would end this session. Rerun after switching themes to
# recolour it.
greeter() {
  local distro=$1
  log "Login screen (greetd + tuigreet)"
  if [[ "$distro" != arch ]]; then
    warn "--greeter is Arch only; skipping"
    return 0
  fi
  # kbd: setvtrgb, which sets the console's colours
  pacman_install greetd greetd-tuigreet kbd
  # console/vtrgb and greetd/config.toml, from the active palette
  run "$REPO_DIR/theme/build.py"
  run sudo install -Dm644 "$REPO_DIR/greetd/config.toml" /etc/greetd/config.toml
  run sudo install -Dm644 "$REPO_DIR/greetd/pam" /etc/pam.d/greetd
  run sudo install -Dm644 "$REPO_DIR/console/vtrgb" /etc/vtrgb
  run sudo install -Dm644 "$REPO_DIR/systemd/setvtrgb.service" /etc/systemd/system/setvtrgb.service
  # greetd waits for the boot to finish and has VT1 to itself: no lag, no
  # boot lines over the login screen
  run sudo install -Dm644 "$REPO_DIR/systemd/greetd-tty.conf" /etc/systemd/system/greetd.service.d/tty.conf
  # --remember's cache, which tuigreet writes as the greeter user
  run sudo install -d -m 755 -o greeter -g greeter /var/cache/tuigreet
  run sudo systemctl daemon-reload
  run sudo systemctl enable setvtrgb.service
  # One display manager: display-manager.service can point at only one
  if systemctl is-enabled --quiet sddm 2>/dev/null; then
    run sudo systemctl disable sddm
  fi
  run sudo systemctl enable greetd.service
  warn "the login screen changes at the next boot; to go back: sudo systemctl disable greetd && sudo systemctl enable sddm"
}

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
  local want_heavy=false want_firewall=false want_clamav=false want_llama=false want_hyprland=false want_greeter=false want_doom=false
  local arg
  for arg in "$@"; do
    case "$arg" in
      --heavy) want_heavy=true ;;
      --firewall) want_firewall=true ;;
      --clamav) want_clamav=true ;;
      --llama) want_llama=true ;;
      --hyprland) want_hyprland=true ;;
      --greeter) want_greeter=true ;;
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
  if "$want_heavy"; then heavy "$distro"; fi
  if "$want_firewall"; then firewall "$distro"; fi
  if "$want_clamav"; then clamav "$distro"; fi
  if "$want_llama"; then llama "$distro"; fi
  if "$want_hyprland"; then hyprland "$distro"; fi
  if "$want_greeter"; then greeter "$distro"; fi
  if "$want_doom"; then doom; fi
  log "Done"
}

main "$@"
