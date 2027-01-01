"""The base set: the packages and toolchains every machine gets.

Distro packages (Homebrew's on macOS), oh-my-zsh, Node from NVM, the coding
agents, the npm and pipx tools, uv, Lean, Quint and SDKMAN; then Firefox's
policies, or under WSL the WSL settings. In this order, because later steps
need earlier ones (npm needs Node from NVM). Whether a step already ran is
looked at while planning: a dry run shows only what would still run."""

from __future__ import annotations

import difflib
import shlex
from pathlib import Path

from installer.commands import Action, Cmd, PlanError, Section, Sh, UsePath, Warn
from installer.steps import Probe
from installer.system import System

HOMEBREW = "/opt/homebrew"


def _pacman(*packages: str) -> Cmd:
    return Cmd(("sudo", "pacman", "-S", "--needed", *packages))


def _apt(*packages: str) -> Cmd:
    return Cmd(("sudo", "apt", "install", *packages))


def _brew(*packages: str) -> Cmd:
    return Cmd(("brew", "install", *packages))


def _cask(*packages: str) -> Cmd:
    return Cmd(("brew", "install", "--cask", *packages))


def _rust(rustup: str) -> list[Action]:
    return [
        Cmd((rustup, "default", "stable")),
        Cmd((rustup, "component", "add", "rust-analyzer")),
    ]


def _nerd_font(probe: Probe, archive: str, name: str) -> list[Action]:
    """A Nerd Font that the distro doesn't package, from the latest release
    into ~/.local/share/fonts/NAME; skipped once that exists."""
    directory = probe.home / ".local/share/fonts" / name
    if probe.under_root(str(directory)).is_dir():
        return []
    url = f"https://github.com/ryanoasis/nerd-fonts/releases/latest/download/{archive}.tar.xz"
    return [
        Cmd(("mkdir", "-p", str(directory))),
        Sh(
            f"curl -fsSL {url} | tar -xJ -C {shlex.quote(str(directory))} && fc-cache -f"
        ),
    ]


def _arch(probe: Probe) -> list[Action]:
    return [
        Section("Arch packages"),
        # Base tooling (base-devel builds pdf-tools, tree-sitter grammars and
        # AUR packages; SDKMAN's installer refuses to run without zip and unzip)
        _pacman("git", "base-devel", "curl", "wget", "zip", "unzip"),
        # xdg-open: links from Ghostty and Emacs
        _pacman("xdg-utils"),
        # Shell: zshrc loads starship, pyenv and direnv; fzf/ripgrep/fd back
        # fuzzy search in Emacs; jq reads JSON for agent-helper and the
        # agents' hooks
        _pacman("zsh", "starship", "pyenv", "direnv", "fzf", "ripgrep", "fd", "jq"),
        # The sandbox Claude Code and pi run their shell commands in; without
        # them Claude Code doesn't start, and pi runs none
        _pacman("bubblewrap", "socat"),
        # Terminal: Ghostty and Doom use JetBrainsMono Nerd Font, as Waybar,
        # mako and hyprlock do (--hyprland); tmux, by hand, for a session that
        # must outlive its window
        _pacman("ghostty", "ttf-jetbrains-mono-nerd", "tmux", "wl-clipboard", "xclip"),
        # Doom's other fonts: nerd-icons draws its icons with Symbols Nerd
        # Font Mono, and (emoji +unicode) needs a colour emoji font
        _pacman("ttf-nerd-fonts-symbols-mono", "noto-fonts-emoji"),
        # gh for GitHub (pull requests, issues, releases), which the agents
        # use too. Log in per machine: gh auth login
        _pacman("github-cli"),
        # GUI file manager: Super+Shift+E in Hyprland (Super+E is Emacs's dired),
        # and the default for a folder; plasma-integration gives it the theme
        _pacman("dolphin", "plasma-integration"),
        Cmd(
            (
                "xdg-mime",
                "default",
                "org.kde.dolphin.desktop",
                "inode/directory",
            )
        ),
        # Browser: Super+B in Hyprland opens it
        _pacman("firefox"),
        # emacs-wayland is the pure-GTK build for Wayland (KDE); swap in emacs
        # on X11. Skipped when any variant already provides emacs: they
        # conflict with each other, and pacman would ask to remove the
        # installed one.
        *([] if probe.check(("pacman", "-T", "emacs")) else [_pacman("emacs-wayland")]),
        # Languages and LSP servers: Doom (sh +lsp), (cc +lsp), (javascript +lsp)
        _pacman(
            "python-pipx",
            "rustup",
            "shellcheck",
            "shfmt",
            "bash-language-server",
            "clang",
            "typescript-language-server",
            "prettier",
        ),
        *_rust("rustup"),
        # Doom modules: spell (English + French dictionaries), pass, graphviz,
        # org +pandoc/+gnuplot, pdf (poppler-glib)
        _pacman(
            "aspell",
            "aspell-en",
            "aspell-fr",
            "pass",
            "graphviz",
            "pandoc-cli",
            "gnuplot",
            "poppler-glib",
        ),
        # Doom web: tidy formats HTML (stylelint and js-beautify come from npm)
        _pacman("tidy"),
        # Doom org +dragndrop: doctor wants maim/scrot/gnome-screenshot, but
        # on Wayland doom/lisp/documents.el takes screenshots with grim and
        # slurp under Hyprland, spectacle under Plasma; scrot only quiets the
        # warning
        _pacman("scrot"),
    ]


def _apt_packages(distro: str, probe: Probe) -> list[Action]:
    """Debian and Ubuntu share one list: Ubuntu's universe is synced from Debian."""
    return [
        Section(f"apt packages ({distro})"),
        # Base tooling (SDKMAN's installer refuses to run without zip and
        # unzip), plus the -dev libraries needed to build pdf-tools and pyenv
        # Pythons
        _apt(
            "git",
            "build-essential",
            "curl",
            "wget",
            "zip",
            "unzip",
            "xdg-utils",
            "pkg-config",
            "autoconf",
            "automake",
            "libpoppler-glib-dev",
            "libpng-dev",
            "zlib1g-dev",
            "libssl-dev",
            "libbz2-dev",
            "libreadline-dev",
            "libsqlite3-dev",
            "libncurses-dev",
            "xz-utils",
            "tk-dev",
            "libffi-dev",
            "liblzma-dev",
            "libxml2-dev",
        ),
        # Shell: Debian and Ubuntu ship fd as fdfind, linked so Emacs finds it
        # as fd
        _apt("zsh", "starship", "pyenv", "direnv", "fzf", "ripgrep", "fd-find", "jq"),
        Cmd(("mkdir", "-p", str(probe.home / ".local/bin"))),
        Sh('ln -sf "$(command -v fdfind)" "$HOME/.local/bin/fd"'),
        # The sandbox Claude Code and pi run their shell commands in; without
        # them Claude Code doesn't start, and pi runs none
        _apt("bubblewrap", "socat"),
        # Terminal: Ghostty isn't in Debian's or Ubuntu's archive, so it's
        # left to you. It and Doom use JetBrainsMono Nerd Font, which is not
        # packaged either, so it's installed per user
        Warn(
            "install Ghostty by hand (ghostty.org/docs/install/binary);"
            " Super+Return and Waybar's pills run it"
        ),
        _apt("tmux", "wl-clipboard", "xclip"),
        *_nerd_font(probe, "JetBrainsMono", "JetBrainsMonoNerd"),
        # Doom's other fonts: nerd-icons draws its icons with Symbols Nerd
        # Font Mono (not packaged either), and (emoji +unicode) needs a colour
        # emoji font
        *_nerd_font(probe, "NerdFontsSymbolsOnly", "NerdFontsSymbolsOnly"),
        _apt("fonts-noto-color-emoji"),
        # emacs-pgtk is for Wayland, swap in emacs-gtk on X11; gh is GitHub's
        # CLI (log in per machine: gh auth login)
        _apt("emacs-pgtk", "gh"),
        # Browser: Super+B in Hyprland opens it. Debian packages only the ESR;
        # Ubuntu's firefox deb installs the snap.
        _apt("firefox-esr" if distro == "debian" else "firefox"),
        # Languages and LSP servers
        _apt("pipx", "rustup", "shellcheck", "shfmt", "clang", "clangd"),
        *_rust("rustup"),
        # Doom modules: spell (English + French dictionaries), pass, graphviz,
        # org +pandoc/+gnuplot
        _apt(
            "aspell", "aspell-en", "aspell-fr", "pass", "graphviz", "pandoc", "gnuplot"
        ),
        # Doom web: tidy formats HTML (stylelint and js-beautify come from npm)
        _apt("tidy"),
        # Doom org +dragndrop: doctor wants maim/scrot/gnome-screenshot, but
        # on Wayland doom/lisp/documents.el takes screenshots with grim and
        # slurp under Hyprland, spectacle under Plasma; scrot only quiets the
        # warning
        _apt("scrot"),
    ]


def _homebrew(probe: Probe) -> list[Action]:
    """macOS: the same set as on Arch where macOS has it, from Homebrew; none
    of the Linux desktop (README, "macOS")."""
    rustup = str(probe.home / ".cargo/bin/rustup")
    has_brew = probe.which("brew") or probe.executable(f"{HOMEBREW}/bin/brew")
    return [
        Section("Homebrew packages"),
        # bootstrap.py installed Homebrew to get its Python, unless this runs
        # under another Python 3.11+. Its installer asks for sudo and installs
        # the Xcode Command Line Tools (git, clang, make, python3). Downloaded
        # first: pipefail can't see a failure inside $(...)
        *(
            []
            if has_brew
            else [
                Sh(
                    'script="$(curl -fsSL https://raw.githubusercontent.com/Homebrew/'
                    'install/HEAD/install.sh)" && /bin/bash -c "$script"'
                )
            ]
        ),
        # For the steps after this one; zshrc puts it on PATH for every later
        # shell
        UsePath((f"{HOMEBREW}/bin", f"{HOMEBREW}/sbin")),
        # bash 4+, which agents/agent-helper needs: macOS ships 3.2, and with
        # Homebrew first on PATH every `#!/usr/bin/env bash` script finds this one
        _brew("bash", "wget"),
        # Shell, as on Arch (macOS has zsh already)
        _brew("starship", "pyenv", "direnv", "fzf", "ripgrep", "fd", "jq"),
        # Terminal: Ghostty and Doom use JetBrainsMono Nerd Font; nerd-icons
        # draws with Symbols Nerd Font Mono. macOS has its own colour emoji
        # font. tmux, by hand, for a session that must outlive its window
        _brew("tmux"),
        _cask(
            "ghostty",
            "font-jetbrains-mono-nerd-font",
            "font-symbols-only-nerd-font",
            "firefox",
        ),
        _brew("gh"),
        # Emacs: emacs-plus's prebuilt app (native compilation, Apple Silicon
        # on macOS 15+), from its own tap, which Homebrew 6 only loads once
        # trusted
        Cmd(("brew", "trust", "d12frosted/emacs-plus")),
        Cmd(("brew", "tap", "d12frosted/emacs-plus")),
        _cask("emacs-plus-app"),
        # dired: macOS's ls has no --dired, Doom uses GNU's as gls when it's
        # there
        _brew("coreutils"),
        # Rust from rustup's own installer: zshrc already puts ~/.cargo/bin on
        # PATH
        *(
            []
            if probe.executable(rustup)
            else [
                Sh(
                    "curl --proto =https --tlsv1.2 -sSf https://sh.rustup.rs"
                    " | sh -s -- -y --no-modify-path"
                )
            ]
        ),
        *_rust(rustup),
        # Languages: the LSP servers Arch packages come from npm, and clang
        # from the Command Line Tools
        _brew("pipx", "shellcheck", "shfmt"),
        # Doom modules: spell (Homebrew's aspell has its dictionaries, French
        # included), pass (with gnupg, which Emacs's secrets use too),
        # graphviz, org +pandoc/+gnuplot, pdf (pdf-tools builds against
        # poppler)
        _brew(
            "aspell",
            "gnupg",
            "pass",
            "graphviz",
            "pandoc",
            "gnuplot",
            "poppler",
            "pkgconf",
            "autoconf",
            "automake",
        ),
        # Doom web: tidy formats HTML
        _brew("tidy-html5"),
    ]


def _oh_my_zsh(probe: Probe) -> list[Action]:
    home = probe.home
    custom = Path(probe.env.get("ZSH_CUSTOM", str(home / ".oh-my-zsh/custom")))
    actions: list[Action] = [Section("oh-my-zsh")]
    # --keep-zshrc: ~/.zshrc is this repo's zshrc and already sources
    # oh-my-zsh; --unattended skips chsh, done below. Downloaded first:
    # pipefail can't see a failure inside $(...), and `sh -c ""` would
    # succeed with nothing installed
    if not probe.under_root(str(home / ".oh-my-zsh")).is_dir():
        actions.append(
            Sh(
                'script="$(curl -fsSL https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/'
                'master/tools/install.sh)" && sh -c "$script" "" --unattended --keep-zshrc'
            )
        )
    for plugin in ("zsh-autosuggestions", "zsh-syntax-highlighting"):
        target = custom / "plugins" / plugin
        if not probe.under_root(str(target)).is_dir():
            actions.append(
                Cmd(
                    (
                        "git",
                        "clone",
                        f"https://github.com/zsh-users/{plugin}",
                        str(target),
                    )
                )
            )
    if Path(probe.env.get("SHELL", "")).name != "zsh":
        actions.append(Sh('chsh -s "$(command -v zsh)"'))
    return actions


def _with_nvm(probe: Probe, command: str) -> Sh:
    """npm from NVM is only on PATH once nvm.sh is sourced."""
    nvm = shlex.quote(str(probe.home / ".nvm/nvm.sh"))
    return Sh(f". {nvm} && {command}")


def _nvm_node(probe: Probe) -> list[Action]:
    actions: list[Action] = [Section("NVM and Node")]
    # PROFILE=/dev/null: zshrc already loads nvm, the installer mustn't
    # append to it
    if not probe.under_root(str(probe.home / ".nvm")).is_dir():
        actions.append(
            Sh(
                "curl -fsSL https://raw.githubusercontent.com/nvm-sh/nvm/v0.40.4/install.sh"
                " | PROFILE=/dev/null bash"
            )
        )
    actions.append(_with_nvm(probe, "nvm install --lts"))
    return actions


def _has_mcp(probe: Probe, claude: str, name: str) -> bool:
    return probe.executable(claude) and probe.check((claude, "mcp", "get", name))


def _agents(probe: Probe) -> list[Action]:
    """Each from its vendor's installer, skipped once installed: they update
    themselves (claude and codex on their own, pi update). zshrc already puts
    their bin directories on PATH, and ~/.zshrc is this repo's zshrc, so no
    installer may add its own line there."""
    home = probe.home
    claude = str(home / ".local/bin/claude")
    pi = str(home / ".pi/agent/bin/pi")
    actions: list[Action] = [Section("Coding agents")]
    if not probe.executable(claude):
        actions.append(Sh("curl -fsSL https://claude.ai/install.sh | bash"))
    # rtk: Claude Code runs `rtk hook claude` before every Bash call
    # (agents/claude-settings.json), so without it each one reports a hook
    # error. Its installer puts one static binary in ~/.local/bin, checks its
    # SHA-256 first, and edits no shell file. ~/.claude/RTK.md comes from
    # `rtk init -g --no-patch` (docs/setup.org, "Claude Code").
    if not probe.executable(home / ".local/bin/rtk"):
        actions.append(
            Sh(
                "curl -fsSL https://raw.githubusercontent.com/rtk-ai/rtk/refs/heads/master/"
                "install.sh | sh"
            )
        )
    # In a session of its own, with no terminal to ask through. macOS has no
    # setsid command: python3 does the same call, then runs the installer in
    # its place.
    detach = (
        "setsid -w"
        if probe.which("setsid")
        else "python3 -c 'import os, sys; os.setsid(); os.execvp(sys.argv[1], sys.argv[1:])'"
    )
    # Codex's installer adds a PATH line to the shell's rc file when
    # ~/.local/bin isn't on PATH yet, and asks through /dev/tty whether to
    # start Codex: the PATH given here and the detached session leave it
    # neither.
    if not probe.executable(home / ".local/bin/codex"):
        actions.append(
            Sh(
                "curl -fsSL https://chatgpt.com/codex/install.sh"
                f' | PATH="$HOME/.local/bin:$PATH" {detach} sh'
            )
        )
    # pi needs Node 22.19+, so with NVM's on PATH rather than letting it
    # install its own. It asks through /dev/tty, not stdin, whether to add a
    # PATH line to ~/.zshrc (its duplicate check misses zshrc's $HOME form)
    # and whether to start pi mid-install; a new session leaves it no
    # terminal, so it asks neither.
    if not probe.executable(pi):
        actions.append(
            _with_nvm(probe, f"curl -fsSL https://pi.dev/install.sh | {detach} sh")
        )
    # The running Emacs as tools for both agents (doom/lisp/emacs-tools.el):
    # mcp-server-lib's emacsclient script, which the daemon copies to this
    # fixed path at start. The local model can't use them (pi's local-model.ts).
    emacs_mcp = str(home / ".local/share/emacs-mcp/emacs-mcp-stdio.sh")
    actions += [
        # pi's web search and page fetching (README, "pi"), pinned:
        # third-party code that runs inside pi, reviewed at this version.
        # Bump the version only after reading what changed.
        _with_nvm(probe, f"{shlex.quote(pi)} install npm:pi-web-access@0.48.0"),
        # The sandbox of pi's shell commands, pinned by its lockfile; pi runs
        # no command without it
        _with_nvm(
            probe,
            shlex.join(
                (
                    "npm",
                    "ci",
                    "--ignore-scripts",
                    "--prefix",
                    str(probe.repo / "agents/pi/extensions/sandbox"),
                )
            ),
        ),
        _with_nvm(
            probe,
            shlex.join(
                (pi, "mcp", "add", "emacs", "--", emacs_mcp, "--server-id=emacs")
            ),
        ),
    ]
    if not _has_mcp(probe, claude, "emacs"):
        actions.append(
            Cmd(
                (
                    claude,
                    "mcp",
                    "add",
                    "emacs",
                    "--scope",
                    "user",
                    "--",
                    emacs_mcp,
                    "--server-id=emacs",
                )
            )
        )
    return actions


def _npm_globals(probe: Probe, distro: str) -> list[Action]:
    actions: list[Action] = [Section("npm global packages")]
    if distro != "arch":
        # Not packaged on Debian or Ubuntu; on macOS, kept the same as there
        actions.append(
            _with_nvm(
                probe,
                "npm install -g bash-language-server typescript-language-server"
                " typescript prettier",
            )
        )
    return [
        *actions,
        # Quint and its language server
        _with_nvm(
            probe,
            "npm install -g @informalsystems/quint @informalsystems/quint-language-server",
        ),
        # Doom web: CSS linting and JS/CSS/HTML formatting
        _with_nvm(probe, "npm install -g stylelint js-beautify"),
    ]


def _toolchains(probe: Probe) -> list[Action]:
    home = probe.home
    claude = str(home / ".local/bin/claude")
    actions: list[Action] = [
        Section("pipx tools"),
        # pytest: theme/build.py's and the installer's tests
        Cmd(("pipx", "install", "ruff", "mypy", "pylint", "basedpyright", "pytest")),
        Section("uv"),
    ]
    # Astral's standalone installer, into ~/.local/bin; it updates itself
    # with `uv self update`. zshrc already puts ~/.local/bin on PATH, so the
    # installer may not edit shell files. Its uvx starts lean-lsp below.
    if not probe.executable(home / ".local/bin/uv"):
        actions.append(
            Sh("curl -LsSf https://astral.sh/uv/install.sh | sh -s -- --no-modify-path")
        )
    actions.append(Section("zoetrope"))
    # zoe: an agent's session as a graph (z in Emacs's agents list), pinned:
    # it reads every session the agents keep. Bump the version only after
    # reading what changed. rustup's cargo is there from the packages above;
    # on macOS it is in ~/.cargo/bin, not on PATH yet
    if not probe.executable(home / ".cargo/bin/zoe"):
        actions.append(
            Sh(
                'PATH="$HOME/.cargo/bin:$PATH"'
                " cargo install zoetrope --version 0.2.0 --locked"
            )
        )
    actions.append(Section("Lean"))
    # elan adds itself to PATH via ~/.profile and ~/.zprofile, not the repo's
    # zshrc
    if not probe.under_root(str(home / ".elan")).is_dir():
        actions.append(
            Sh(
                "curl https://raw.githubusercontent.com/leanprover/elan/master/elan-init.sh"
                " -sSf | sh -s -- -y"
            )
        )
    # Proof goals and diagnostics for Claude Code without a full lake build,
    # pinned. Its four remote search tools are off: they send goal and search
    # text to outside sites. uvx, installed above, starts it.
    if not _has_mcp(probe, claude, "lean-lsp"):
        actions.append(
            Cmd(
                (
                    claude,
                    "mcp",
                    "add",
                    "lean-lsp",
                    "--scope",
                    "user",
                    "--env",
                    "LEAN_MCP_DISABLED_TOOLS=lean_leansearch,lean_loogle,lean_leanfinder,"
                    "lean_hammer_premise",
                    "--",
                    "uvx",
                    "lean-lsp-mcp==0.33.0",
                )
            )
        )
    actions.append(Section("SDKMAN"))
    # rcupdate=false: zshrc already sources sdkman-init.sh at its end
    if not probe.under_root(str(home / ".sdkman")).is_dir():
        actions.append(Sh('curl -fsSL "https://get.sdkman.io?rcupdate=false" | bash'))
    return actions


def install_file(probe: Probe, src: Path, dest: Path, sudo: bool) -> list[Action]:
    """SRC at DEST unless DEST already holds the same. A DEST with other
    contents stops the run, the difference shown, to merge by hand: it may
    hold settings of its own (an employer's Firefox policies)."""
    found = probe.under_root(str(dest))
    if found.exists():
        theirs, ours = found.read_text(), src.read_text()
        if theirs == ours:
            return [Section(f"{dest} already set")]
        diff = "".join(
            difflib.unified_diff(
                theirs.splitlines(keepends=True),
                ours.splitlines(keepends=True),
                str(dest),
                str(src),
            )
        )
        raise PlanError(
            f"{diff}{dest} has other settings: merge {src} into it by hand"
            " (diff above), then rerun"
        )
    prefix = ("sudo",) if sudo else ()
    # mkdir, then install: macOS's install has no -D
    return [
        Cmd((*prefix, "mkdir", "-p", str(dest.parent))),
        Cmd((*prefix, "install", "-m", "644", str(src), str(dest))),
    ]


def _firefox_policies(system: System, probe: Probe) -> list[Action]:
    """The capture bookmarks on a toolbar shown on every page, and
    org-protocol links handed to Emacs without asking which app (README,
    "Second brain"). Firefox reads policies only from a system directory; on
    macOS from inside its app, which an update may replace: rerun then
    (README, "macOS")."""
    src = probe.repo / "firefox/policies.json"
    if system.distro == "macos":
        dest = Path(
            "/Applications/Firefox.app/Contents/Resources/distribution/policies.json"
        )
        return [
            Section("Firefox policies"),
            *install_file(probe, src, dest, sudo=False),
        ]
    dest = Path("/etc/firefox/policies/policies.json")
    return [Section("Firefox policies"), *install_file(probe, src, dest, sudo=True)]


def _codex_sites(probe: Probe) -> list[Action]:
    """The sites Codex's commands reach without asking. It asks about the
    others only when the list is in /etc."""
    src = probe.repo / "agents/codex/requirements.toml"
    dest = Path("/etc/codex/requirements.toml")
    return [Section("Codex's sites"), *install_file(probe, src, dest, sudo=True)]


CMD_EXE = "/mnt/c/Windows/System32/cmd.exe"


def windows_profile(probe: Probe) -> Path:
    """Windows' %UserProfile%, as a Linux path. cmd.exe by its full path:
    zshrc's PATH has no Windows directory once wsl.conf is in effect."""
    if not probe.executable(CMD_EXE):
        raise PlanError(f"no {CMD_EXE}: is this WSL?")
    windows = probe.output((CMD_EXE, "/c", "echo %UserProfile%")).strip()
    return Path(probe.output(("wslpath", windows)).strip())


def _wsl(system: System, probe: Probe) -> list[Action]:
    """WSL2 (docs/setup.org, "WSL2"): its defaults made the shell and Emacs
    slow. WSL reads both files at its next start, so it ends with the steps
    only Windows can do. No Firefox policies: the browser is Windows'."""
    return [
        Section("WSL"),
        # wslview: links open in Windows' browser (zshrc's BROWSER, Emacs)
        *([] if system.distro == "arch" else [_apt("wslu")]),
        *install_file(
            probe, probe.repo / "system/wsl/wsl.conf", Path("/etc/wsl.conf"), sudo=True
        ),
        *install_file(
            probe,
            probe.repo / "system/wsl/wslconfig",
            windows_profile(probe) / ".wslconfig",
            sudo=False,
        ),
        Warn(
            "WSL applies these at its next start: in Windows run 'wsl --shutdown',"
            " reopen the distro, then run 'doom env' and restart the Emacs daemon"
        ),
    ]


def plan(system: System, probe: Probe) -> list[Action]:
    """The base set for SYSTEM, without what PROBE shows is already there."""
    match system.distro:
        case "arch":
            packages = _arch(probe)
        case "ubuntu" | "debian":
            packages = _apt_packages(system.distro, probe)
        case "macos":
            packages = _homebrew(probe)
        case other:
            raise PlanError(f"no base set for {other}")
    return [
        *packages,
        *_oh_my_zsh(probe),
        *_nvm_node(probe),
        *_agents(probe),
        *_codex_sites(probe),
        *_npm_globals(probe, system.distro),
        *_toolchains(probe),
        *(_wsl(system, probe) if system.wsl else _firefox_policies(system, probe)),
    ]
