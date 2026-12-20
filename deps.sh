#!/usr/bin/env bash
# Install the system packages and toolchains this config expects.
# Steps run in a fixed order whatever the flag order, because later steps need
# earlier ones (npm needs Node from NVM, Doom needs the symlinks from ./bootstrap.py --links).

# SC2016: run_sh snippets are single-quoted on purpose; they expand in the inner shell.
# shellcheck disable=SC2016

set -euo pipefail

REPO_DIR="$(dirname "$(realpath "$0")")"
readonly REPO_DIR
readonly NVM_DIR="$HOME/.nvm"
readonly ZSH_CUSTOM_DIR="${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}"

DRY_RUN=false

usage() {
  cat <<'EOF'
Usage: ./deps.sh [options]

Without options, installs the base set: distro packages (Homebrew's on macOS),
oh-my-zsh, Node (NVM),
the coding agents (Claude Code, pi), npm/pipx tools, uv, Lean,
Quint and SDKMAN.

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
  --skip-base   Skip the base set, e.g. ./deps.sh --skip-base --doom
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

# Run a shell snippet; needed for pipes (curl | sh) and for sourcing nvm.sh,
# which is not safe under `set -u`, so it gets its own shell without it.
# pipefail, though: in `curl ... | sh` a failed download gives sh empty
# input, which it runs happily, and the step would pass with nothing installed.
run_sh() {
  printf '+ %s\n' "$1"
  "$DRY_RUN" || bash -o pipefail -c "$1"
}

# WSL2: Microsoft's kernel says so in its release. DEPS_WSL=1|0 overrides,
# to try the WSL step with --dry-run on another machine.
is_wsl() {
  case "${DEPS_WSL:-}" in
    1) return 0 ;;
    0) return 1 ;;
  esac
  grep -qi microsoft /proc/sys/kernel/osrelease 2>/dev/null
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

# A Nerd Font that the distro doesn't package, from the latest release into
# ~/.local/share/fonts/DIR; skipped once DIR exists.
nerd_font() {
  local archive=$1 dir="$HOME/.local/share/fonts/$2"
  if [[ ! -d "$dir" ]]; then
    run mkdir -p "$dir"
    run_sh "curl -fsSL https://github.com/ryanoasis/nerd-fonts/releases/latest/download/$archive.tar.xz | tar -xJ -C \"$dir\" && fc-cache -f"
  fi
}

# ---------------------------------------------------------------- base

pkgs_arch() {
  log "Arch packages"
  # Base tooling (base-devel builds pdf-tools, tree-sitter grammars and AUR
  # packages; SDKMAN's installer refuses to run without zip and unzip)
  pacman_install git base-devel curl wget zip unzip
  # xdg-open: links from Ghostty and Emacs
  pacman_install xdg-utils
  # Shell: zshrc loads starship, pyenv and direnv; fzf/ripgrep/fd back fuzzy search in Emacs;
  # jq reads JSON for agent-helper and the agents' hooks
  pacman_install zsh starship pyenv direnv fzf ripgrep fd jq
  # Terminal: Ghostty and Doom use JetBrainsMono Nerd Font, as Waybar, mako
  # and hyprlock do (--hyprland); tmux, by hand, for a session that must
  # outlive its window
  pacman_install ghostty ttf-jetbrains-mono-nerd tmux wl-clipboard xclip
  # Doom's other fonts: nerd-icons draws its icons with Symbols Nerd Font
  # Mono, and (emoji +unicode) needs a colour emoji font
  pacman_install ttf-nerd-fonts-symbols-mono noto-fonts-emoji
  # Terminal git UI, alongside magit; gh for GitHub (pull requests, issues,
  # releases), which the agents use too. Log in per machine: gh auth login
  pacman_install lazygit github-cli
  # GUI file manager, without KDE: Super+Shift+E in Hyprland (Super+E is
  # Emacs's dired), and the default for opening a folder from other apps
  pacman_install cosmic-files
  run xdg-mime default com.system76.CosmicFiles.desktop inode/directory
  # Browser: Super+B in Hyprland opens it
  pacman_install firefox
  # emacs-wayland is the pure-GTK build for Wayland (KDE); swap in emacs on X11.
  # Skip when any variant already provides emacs: they conflict with each other,
  # and pacman would ask to remove the installed one.
  if ! pacman -T emacs >/dev/null; then
    pacman_install emacs-wayland
  fi
  # Languages and LSP servers: Doom (sh +lsp), (cc +lsp), (javascript +lsp)
  pacman_install python-pipx rustup shellcheck shfmt bash-language-server \
    clang typescript-language-server prettier
  run rustup default stable
  run rustup component add rust-analyzer
  # Doom modules: spell (English + French dictionaries), pass, graphviz, org +pandoc/+gnuplot, pdf (poppler-glib)
  pacman_install aspell aspell-en aspell-fr pass graphviz pandoc-cli gnuplot poppler-glib
  # Doom web: tidy formats HTML (stylelint and js-beautify come from npm)
  pacman_install tidy
  # Doom org +dragndrop: doctor wants maim/scrot/gnome-screenshot, but on Wayland
  # doom/lisp/documents.el takes screenshots with grim and slurp under
  # Hyprland, spectacle under Plasma; scrot only quiets the warning
  pacman_install scrot
}

# Debian and Ubuntu share one package list: Ubuntu's universe is synced from Debian
pkgs_apt() {
  local distro=$1
  log "apt packages ($distro)"
  # Base tooling (SDKMAN's installer refuses to run without zip and unzip),
  # plus the -dev libraries needed to build pdf-tools and pyenv Pythons
  apt_install git build-essential curl wget zip unzip xdg-utils pkg-config autoconf automake \
    libpoppler-glib-dev libpng-dev zlib1g-dev libssl-dev libbz2-dev libreadline-dev \
    libsqlite3-dev libncurses-dev xz-utils tk-dev libffi-dev liblzma-dev libxml2-dev
  # Shell: Debian and Ubuntu ship fd as fdfind, link it so Emacs finds it as fd
  apt_install zsh starship pyenv direnv fzf ripgrep fd-find jq
  run mkdir -p "$HOME/.local/bin"
  run_sh 'ln -sf "$(command -v fdfind)" "$HOME/.local/bin/fd"'
  # Terminal: Ghostty isn't in Debian's or Ubuntu's archive, so it's left to
  # you (ghostty.org/docs/install/binary). It and Doom use JetBrainsMono
  # Nerd Font, which is not packaged either, so it's installed per user
  warn "install Ghostty by hand (ghostty.org/docs/install/binary); Super+Return and Waybar's pills run it"
  apt_install tmux wl-clipboard xclip
  nerd_font JetBrainsMono JetBrainsMonoNerd
  # Doom's other fonts: nerd-icons draws its icons with Symbols Nerd Font
  # Mono (not packaged either), and (emoji +unicode) needs a colour emoji font
  nerd_font NerdFontsSymbolsOnly NerdFontsSymbolsOnly
  apt_install fonts-noto-color-emoji
  # emacs-pgtk is for Wayland, swap in emacs-gtk on X11; lazygit is a terminal
  # git UI; gh is GitHub's CLI (log in per machine: gh auth login)
  apt_install emacs-pgtk lazygit gh
  # Browser: Super+B in Hyprland opens it. Debian packages only the ESR;
  # Ubuntu's firefox deb installs the snap.
  if [[ "$distro" == debian ]]; then
    apt_install firefox-esr
  else
    apt_install firefox
  fi
  # Languages and LSP servers
  apt_install pipx rustup shellcheck shfmt clang clangd
  run rustup default stable
  run rustup component add rust-analyzer
  # Doom modules: spell (English + French dictionaries), pass, graphviz, org +pandoc/+gnuplot
  apt_install aspell aspell-en aspell-fr pass graphviz pandoc gnuplot
  # Doom web: tidy formats HTML (stylelint and js-beautify come from npm)
  apt_install tidy
  # Doom org +dragndrop: doctor wants maim/scrot/gnome-screenshot, but on Wayland
  # doom/lisp/documents.el takes screenshots with grim and slurp under
  # Hyprland, spectacle under Plasma; scrot only quiets the warning
  apt_install scrot
}

# macOS: the same set as on Arch where macOS has it, from Homebrew; none of
# the Linux desktop (README, "macOS"). This script itself must run on
# macOS's bash 3.2, which is all there is until Homebrew's bash is in.
pkgs_brew() {
  log "Homebrew packages"
  # Homebrew's installer asks for sudo and installs the Xcode Command Line
  # Tools (git, clang, make, python3), which builds need anyway. Downloaded
  # first: pipefail can't see a failure inside $(...)
  if ! command -v brew >/dev/null && [[ ! -x /opt/homebrew/bin/brew ]]; then
    run_sh 'script="$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)" && /bin/bash -c "$script"'
  fi
  # For the steps after this one; zshrc puts it on PATH for every later shell
  if [[ -x /opt/homebrew/bin/brew ]]; then
    eval "$(/opt/homebrew/bin/brew shellenv)"
  fi
  # bash 4+, which agents/agent-helper needs: macOS ships 3.2, and with
  # Homebrew first on PATH every `#!/usr/bin/env bash` script finds this one
  brew_install bash wget
  # Shell, as on Arch (macOS has zsh already)
  brew_install starship pyenv direnv fzf ripgrep fd jq
  # Terminal: Ghostty and Doom use JetBrainsMono Nerd Font; nerd-icons draws
  # with Symbols Nerd Font Mono. macOS has its own colour emoji font.
  # tmux, by hand, for a session that must outlive its window
  brew_install tmux
  brew_cask ghostty font-jetbrains-mono-nerd-font font-symbols-only-nerd-font firefox
  brew_install lazygit gh
  # Emacs: emacs-plus's prebuilt app (native compilation, Apple Silicon on
  # macOS 15+), from its own tap, which Homebrew 6 only loads once trusted
  run brew trust d12frosted/emacs-plus
  run brew tap d12frosted/emacs-plus
  brew_cask emacs-plus-app
  # dired: macOS's ls has no --dired, Doom uses GNU's as gls when it's there
  brew_install coreutils
  # Rust from rustup's own installer: zshrc already puts ~/.cargo/bin on PATH
  if [[ ! -x "$HOME/.cargo/bin/rustup" ]]; then
    run_sh 'curl --proto =https --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --no-modify-path'
  fi
  run "$HOME/.cargo/bin/rustup" default stable
  run "$HOME/.cargo/bin/rustup" component add rust-analyzer
  # Languages: the LSP servers Arch packages come from npm (npm_globals), and
  # clang from the Command Line Tools
  brew_install pipx shellcheck shfmt
  # Doom modules: spell (Homebrew's aspell has its dictionaries, French
  # included), pass (with gnupg, which Emacs's secrets use too), graphviz,
  # org +pandoc/+gnuplot, pdf (pdf-tools builds against poppler)
  brew_install aspell gnupg pass graphviz pandoc gnuplot poppler pkgconf autoconf automake
  # Doom web: tidy formats HTML
  brew_install tidy-html5
}

oh_my_zsh() {
  log "oh-my-zsh"
  # --keep-zshrc: ~/.zshrc is this repo's zshrc (symlinked by bootstrap.py) and
  # already sources oh-my-zsh; --unattended skips chsh, so do it below.
  if [[ ! -d "$HOME/.oh-my-zsh" ]]; then
    # Downloaded first: pipefail can't see a failure inside $(...), and
    # `sh -c ""` would succeed with nothing installed
    run_sh 'script="$(curl -fsSL https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh)" && sh -c "$script" "" --unattended --keep-zshrc'
  fi
  local plugin
  for plugin in zsh-autosuggestions zsh-syntax-highlighting; do
    if [[ ! -d "$ZSH_CUSTOM_DIR/plugins/$plugin" ]]; then
      run git clone "https://github.com/zsh-users/$plugin" "$ZSH_CUSTOM_DIR/plugins/$plugin"
    fi
  done
  if [[ "$(basename "${SHELL:-}")" != zsh ]]; then
    run_sh 'chsh -s "$(command -v zsh)"'
  fi
}

nvm_node() {
  log "NVM and Node"
  # PROFILE=/dev/null: zshrc already loads nvm, don't let the installer append to it
  if [[ ! -d "$NVM_DIR" ]]; then
    run_sh 'curl -fsSL https://raw.githubusercontent.com/nvm-sh/nvm/v0.40.4/install.sh | PROFILE=/dev/null bash'
  fi
  with_nvm 'nvm install --lts'
}

# npm from NVM is only on PATH once nvm.sh is sourced
with_nvm() { run_sh ". \"$NVM_DIR/nvm.sh\" && $1"; }

# Coding agents, each from its vendor's installer. Skipped once installed:
# they update themselves (claude and codex on their own, pi update).
# zshrc already puts their bin directories on PATH, and ~/.zshrc is this
# repo's zshrc, so no installer may add its own line there.
agents() {
  log "Coding agents"
  if [[ ! -x "$HOME/.local/bin/claude" ]]; then
    run_sh 'curl -fsSL https://claude.ai/install.sh | bash'
  fi
  # rtk: Claude Code runs `rtk hook claude` before every Bash call
  # (agents/claude-settings.json), so without it each one reports a hook
  # error. Its installer puts one static binary in ~/.local/bin, checks its
  # SHA-256 first, and edits no shell file. ~/.claude/RTK.md comes from
  # `rtk init -g --no-patch` (docs/setup.org, "Claude Code").
  if [[ ! -x "$HOME/.local/bin/rtk" ]]; then
    run_sh 'curl -fsSL https://raw.githubusercontent.com/rtk-ai/rtk/refs/heads/master/install.sh | sh'
  fi
  # Run in a session of its own, with no terminal to ask through. macOS has
  # no setsid command: python3 (Command Line Tools) does the same call, then
  # runs the installer in its place.
  local detach='setsid -w'
  if ! command -v setsid >/dev/null; then
    detach="python3 -c 'import os, sys; os.setsid(); os.execvp(sys.argv[1], sys.argv[1:])'"
  fi
  # Codex's installer adds a PATH line to the shell's rc file when
  # ~/.local/bin isn't on PATH yet, and asks through /dev/tty whether to start
  # Codex: the PATH given here and the detached session leave it neither.
  if [[ ! -x "$HOME/.local/bin/codex" ]]; then
    run_sh "curl -fsSL https://chatgpt.com/codex/install.sh | PATH=\"\$HOME/.local/bin:\$PATH\" $detach sh"
  fi
  # pi needs Node 22.19+, so with NVM's on PATH rather than letting it install
  # its own. It asks through /dev/tty, not stdin, whether to add a PATH line
  # to ~/.zshrc (its duplicate check misses zshrc's $HOME form) and whether to
  # start pi mid-install; a new session leaves it no terminal, so it asks
  # neither.
  if [[ ! -x "$HOME/.pi/agent/bin/pi" ]]; then
    with_nvm "curl -fsSL https://pi.dev/install.sh | $detach sh"
  fi
  # pi's web search and page fetching (README, "pi"), pinned:
  # third-party code that runs inside pi, reviewed at this version. Bump the
  # version only after reading what changed.
  with_nvm '"$HOME/.pi/agent/bin/pi" install npm:pi-web-access@0.48.0'
  # The running Emacs as tools for both agents (doom/lisp/emacs-tools.el):
  # mcp-server-lib's emacsclient script, which the daemon copies to this
  # fixed path at start. pi-local can't use them (pi/guard.ts).
  local emacs_mcp="$HOME/.local/share/emacs-mcp/emacs-mcp-stdio.sh"
  with_nvm "\"\$HOME/.pi/agent/bin/pi\" mcp add emacs -- \"$emacs_mcp\" --server-id=emacs"
  if ! { [[ -x "$HOME/.local/bin/claude" ]] && "$HOME/.local/bin/claude" mcp get emacs >/dev/null 2>&1; }; then
    run "$HOME/.local/bin/claude" mcp add emacs --scope user -- "$emacs_mcp" --server-id=emacs
  fi
}

npm_globals() {
  local distro=$1
  log "npm global packages"
  if [[ "$distro" != arch ]]; then
    # Not packaged on Debian or Ubuntu; on macOS, kept the same as there
    with_nvm 'npm install -g bash-language-server typescript-language-server typescript prettier'
  fi
  # Quint and its language server
  with_nvm 'npm install -g @informalsystems/quint @informalsystems/quint-language-server'
  # Doom web: CSS linting and JS/CSS/HTML formatting, from npm on both distros
  with_nvm 'npm install -g stylelint js-beautify'
}

pipx_tools() {
  log "pipx tools"
  # pytest: theme/build.py's tests (cd theme && pytest)
  run pipx install ruff mypy pylint basedpyright pytest
}

toolchains() {
  log "uv"
  # Astral's standalone installer, into ~/.local/bin; it updates itself with
  # `uv self update`. zshrc already puts ~/.local/bin on PATH, so the
  # installer may not edit shell files. Its uvx starts lean-lsp below.
  if [[ ! -x "$HOME/.local/bin/uv" ]]; then
    run_sh 'curl -LsSf https://astral.sh/uv/install.sh | sh -s -- --no-modify-path'
  fi

  log "Lean"
  # elan adds itself to PATH via ~/.profile and ~/.zprofile, not the repo's zshrc
  if [[ ! -d "$HOME/.elan" ]]; then
    run_sh 'curl https://raw.githubusercontent.com/leanprover/elan/master/elan-init.sh -sSf | sh -s -- -y'
  fi
  # Proof goals and diagnostics for Claude Code without a full lake build,
  # pinned. Its four remote search tools are off: they send goal and search
  # text to outside sites. uvx, installed above, starts it.
  if ! { [[ -x "$HOME/.local/bin/claude" ]] && "$HOME/.local/bin/claude" mcp get lean-lsp >/dev/null 2>&1; }; then
    run "$HOME/.local/bin/claude" mcp add lean-lsp --scope user \
      --env LEAN_MCP_DISABLED_TOOLS=lean_leansearch,lean_loogle,lean_leanfinder,lean_hammer_premise \
      -- uvx lean-lsp-mcp==0.33.0
  fi
}

sdkman() {
  log "SDKMAN"
  # rcupdate=false: zshrc already sources sdkman-init.sh at its end
  if [[ ! -d "$HOME/.sdkman" ]]; then
    run_sh 'curl -fsSL "https://get.sdkman.io?rcupdate=false" | bash'
  fi
}

base() {
  local distro=$1
  case "$distro" in
    arch) pkgs_arch ;;
    ubuntu | debian) pkgs_apt "$distro" ;;
    macos) pkgs_brew ;;
  esac
  oh_my_zsh
  nvm_node
  agents
  npm_globals "$distro"
  pipx_tools
  toolchains
  sdkman
  # if, not `&&`: bash disables `set -e` inside a function called from a && list
  if is_wsl; then wsl_setup "$distro"; else firefox_policies; fi
}

# Firefox's policies (README, "Second brain"): the capture bookmarks on a
# toolbar shown on every page, and org-protocol links handed to Emacs without
# asking which app. Firefox reads policies only from a system directory. Not
# under WSL, where the browser is Windows'. A policies file already there
# (an employer's) stops the script, to merge by hand.
# On macOS, Firefox reads them from inside its app, which an update may
# replace: rerun deps.sh then (README, "macOS").
firefox_policies() {
  log "Firefox policies"
  if [[ "$(uname -s)" == Darwin ]]; then
    install_unless_different "$REPO_DIR/firefox/policies.json" \
      /Applications/Firefox.app/Contents/Resources/distribution/policies.json
  else
    install_unless_different "$REPO_DIR/firefox/policies.json" /etc/firefox/policies/policies.json sudo
  fi
}

# Put SRC at DEST (with sudo when the third argument is "sudo") unless DEST
# already holds the same; a DEST with other contents stops the script with
# both shown, to merge by hand: it may hold settings of its own.
install_unless_different() {
  local src=$1 dest=$2 sudo=${3:-}
  if [[ ! -e "$dest" ]]; then
    # mkdir, then install: macOS's install has no -D
    run ${sudo:+"$sudo"} mkdir -p "$(dirname "$dest")"
    run ${sudo:+"$sudo"} install -m 644 "$src" "$dest"
  elif cmp -s "$src" "$dest"; then
    log "$dest already set"
  else
    diff -u "$dest" "$src" >&2 || true
    die "$dest has other settings: merge $src into it by hand (diff above), then rerun"
  fi
}

# Windows' %UserProfile%, as a Linux path. cmd.exe by its full path: zshrc's
# PATH has no Windows directory once wsl.conf is in effect.
windows_profile() {
  local cmd=/mnt/c/Windows/System32/cmd.exe
  if [[ ! -x "$cmd" ]]; then
    "$DRY_RUN" && { printf '/mnt/c/Users/%%USERNAME%%\n'; return; }
    die "no $cmd: is this WSL?"
  fi
  wslpath "$("$cmd" /c 'echo %UserProfile%' 2>/dev/null | tr -d '\r')"
}

# WSL2 (docs/setup.org, "WSL2"): its defaults made the shell and Emacs slow. WSL
# reads both files at its next start, so it ends with the steps only Windows
# can do.
wsl_setup() {
  local distro=$1
  log "WSL"
  # wslview: links open in Windows' browser (zshrc's BROWSER, Emacs)
  if [[ "$distro" != arch ]]; then
    apt_install wslu
  fi
  install_unless_different "$REPO_DIR/wsl/wsl.conf" /etc/wsl.conf sudo
  install_unless_different "$REPO_DIR/wsl/wslconfig" "$(windows_profile)/.wslconfig"
  warn "WSL applies these at its next start: in Windows run 'wsl --shutdown', reopen the distro, then run 'doom env' and restart the Emacs daemon"
}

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
  local want_base=true want_heavy=false want_firewall=false want_clamav=false want_llama=false want_hyprland=false want_greeter=false want_doom=false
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
      --skip-base) want_base=false ;;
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
  if "$want_base"; then base "$distro"; fi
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
