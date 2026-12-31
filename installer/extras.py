"""The steps beyond the base set, each planned for one system.

Each is offered only where it applies (installer/steps.py), so none checks
the system again beyond picking its packages."""

from __future__ import annotations

from installer.commands import Action, Cmd, PlanError, Sh, Warn
from installer.steps import Probe
from installer.system import System


def _pacman(*packages: str) -> Cmd:
    return Cmd(("sudo", "pacman", "-S", "--needed", *packages))


def _apt(*packages: str) -> Cmd:
    return Cmd(("sudo", "apt", "install", *packages))


def _brew(*packages: str) -> Cmd:
    return Cmd(("brew", "install", *packages))


def heavy(system: System, probe: Probe) -> list[Action]:
    """TeX Live, LanguageTool and PlantUML: several GB."""
    match system.distro:
        case "arch":
            return [
                # LaTeX (Doom latex): the texlive group is the full TeX Live
                # minus languages, so add French. It brings latexmk and chktex
                # (Doom's checker) via texlive-binextra. biber backs biblatex,
                # and the perl modules let texlab format with latexindent.
                _pacman(
                    "texlive",
                    "texlive-langfrench",
                    "biber",
                    "texlab",
                    "perl-yaml-tiny",
                    "perl-file-homedir",
                ),
                # Grammar checking, PlantUML
                _pacman("languagetool", "plantuml"),
            ]
        case "macos":
            return [
                # MacTeX without its GUI apps: the full TeX Live, latexmk,
                # chktex and biber included
                Cmd(("brew", "install", "--cask", "mactex-no-gui")),
                _brew("texlab", "languagetool", "plantuml"),
            ]
        case distro:
            return [
                # texlive-full is the full TeX Live, every language included,
                # and already pulls in latexmk, chktex and biber
                _apt("texlive-full"),
                # Debian 13 does not package texlab; Doom's latex module is
                # enabled without +lsp, so it works without it
                *([_apt("texlab")] if distro == "ubuntu" else []),
                # PlantUML; LanguageTool is not packaged on Debian or Ubuntu,
                # Doom's grammar module just warns without it
                _apt("plantuml"),
            ]


def firewall(system: System, probe: Probe) -> list[Action]:
    """ufw: deny inbound, allow outbound."""
    if system.distro == "arch":
        actions: list[Action] = [_pacman("ufw")]
        # EndeavourOS enables firewalld out of the box; two firewalls
        # rewriting the same nftables rules conflict, so turn it off first
        if probe.check(("systemctl", "list-unit-files", "firewalld.service")):
            actions.append(Cmd(("sudo", "systemctl", "disable", "--now", "firewalld")))
        # Loads the rules at boot
        actions.append(Cmd(("sudo", "systemctl", "enable", "--now", "ufw")))
    else:
        # Ubuntu ships ufw installed but inactive, Debian does not install it
        actions = [_apt("ufw")]
    # No KDE Connect ports (1714-1764): the desktop is mostly Hyprland, which
    # doesn't start kdeconnectd, so they would be open with nothing behind
    # them. A machine running an SSH server would add `ufw limit ssh`, to
    # rate-limit repeated login attempts.
    return [
        *actions,
        Cmd(("sudo", "ufw", "default", "deny", "incoming")),
        Cmd(("sudo", "ufw", "default", "allow", "outgoing")),
        Cmd(("sudo", "ufw", "enable")),
        Cmd(("sudo", "ufw", "status", "verbose")),
    ]


def clamav(system: System, probe: Probe) -> list[Action]:
    """ClamAV, its signature updater and its scanning daemon. Nothing scans on
    its own: no schedule, no on-access."""
    actions: list[Action] = [
        _pacman("clamav")
        if system.distro == "arch"
        # Debian and Ubuntu split the daemon and the updater into their own
        # packages
        else _apt("clamav", "clamav-daemon", "clamav-freshclam")
    ]
    # clamd's unit only starts once the signatures exist
    # (ConditionPathExistsGlob), so `enable --now` alone would skip it until
    # the next boot: fetch them first. Debian/Ubuntu start the updater on
    # install, and a second freshclam fails on its lock, so stop it for the
    # first fetch.
    if not any(probe.under_root("/var/lib/clamav").glob("main.c[vl]d")):
        actions += [
            Cmd(("sudo", "systemctl", "stop", "clamav-freshclam")),
            Cmd(("sudo", "freshclam")),
        ]
    # The updater keeps the signatures current; clamd keeps them loaded so
    # `clamdscan` is fast.
    actions.append(
        Cmd(
            (
                "sudo",
                "systemctl",
                "enable",
                "--now",
                "clamav-freshclam",
                "clamav-daemon",
            )
        )
    )
    return actions


def llama(system: System, probe: Probe) -> list[Action]:
    """llama.app's installer on every distro, Arch included: it picks the
    CUDA, ROCm, Vulkan or CPU build itself, needs no sudo, and puts one
    `llama` binary (llama serve, llama cli) in ~/.local/bin. That binary links
    no ggml or CUDA runtime from the system, only the driver's libcuda, so a
    distro upgrade can't break it: Arch's split llama-cpp did when ggml 1.0
    changed its soname before llama-cpp was rebuilt. A re-run updates it to
    the latest build, and does nothing when it is already there."""
    actions: list[Action] = [Sh("curl -LsSf https://llama.app/install.sh | sh")]
    # llama/serve.sh no longer runs a distro package's llama-server
    if any(
        probe.under_root(path).exists()
        for path in ("/usr/bin/llama-server", "/usr/local/bin/llama-server")
    ):
        actions.append(
            Warn(
                "a distro llama.cpp is still installed (llama-server); it is unused now,"
                " remove it with your package manager"
                " (Arch: sudo pacman -Rns llama-cpp ggml-cuda ggml)"
            )
        )
    return actions


def hyprland(system: System, probe: Probe) -> list[Action]:
    """Everything desktop/hypr/ and desktop/waybar/ start or bind: the compositor, its lock
    and idle daemons, the bar, the launcher and power menu (wofi),
    screenshots (grim, slurp; wl-clipboard is in the base set), the wifi tray
    applet, a polkit agent, Super+Shift+E's Dolphin and Super+B's
    Firefox (also in the base set, but here for --hyprland alone), the audio
    mixer and power profiles, whose daemon must also be running for the bar
    to switch them, and the notification daemon (mako; Plasma's only runs
    inside Plasma) with the notify-send that the battery alerts use
    (libnotify), and btop, which a click on the bar's CPU module opens.
    Fonts: JetBrainsMono Nerd Font for Waybar, mako and hyprlock (in the base
    set too), and Noto Sans as Waybar's fallback. lua-language-server: Emacs's
    completion and checks in hyprland.lua (doom/lisp/lang-lua.el). Arch only: Debian and
    Ubuntu package Hyprland late or not at all, and desktop/hypr/hyprland.lua needs
    0.57+ (the Lua config)."""
    return [
        _pacman(
            "hyprland",
            "hyprlock",
            "hypridle",
            "hyprpaper",
            "waybar",
            "wofi",
            "grim",
            "slurp",
            "network-manager-applet",
            "polkit-gnome",
            "dolphin",
            "plasma-integration",
            "firefox",
            "pavucontrol",
            "power-profiles-daemon",
            "mako",
            "libnotify",
            "btop",
            "ttf-jetbrains-mono-nerd",
            "noto-fonts",
            "lua-language-server",
        ),
        Cmd(("sudo", "systemctl", "enable", "--now", "power-profiles-daemon")),
    ]


def greeter(system: System, probe: Probe) -> list[Action]:
    """The login screen (docs/setup.org, "Login screen"): greetd + tuigreet,
    in the active theme, instead of SDDM. The greeter user can't read ~
    (mode 700), so it gets copies in /etc. Takes effect at the next boot:
    switching display managers now would end this session. Rerun after
    switching themes to recolour it."""
    repo = probe.repo

    def install(src: str, dest: str) -> Cmd:
        return Cmd(("sudo", "install", "-Dm644", str(repo / src), dest))

    actions: list[Action] = [
        # kbd: setvtrgb, which sets the console's colours
        _pacman("greetd", "greetd-tuigreet", "kbd"),
        # desktop/greetd/vtrgb and config.toml, from the active palette
        Cmd((str(repo / "theme/build.py"),)),
        install("desktop/greetd/config.toml", "/etc/greetd/config.toml"),
        install("desktop/greetd/pam", "/etc/pam.d/greetd"),
        install("desktop/greetd/vtrgb", "/etc/vtrgb"),
        install(
            "desktop/greetd/setvtrgb.service", "/etc/systemd/system/setvtrgb.service"
        ),
        # greetd waits for the boot to finish and has VT1 to itself: no lag,
        # no boot lines over the login screen
        install(
            "desktop/greetd/greetd-tty.conf",
            "/etc/systemd/system/greetd.service.d/tty.conf",
        ),
        # --remember's cache, which tuigreet writes as the greeter user
        Cmd(
            (
                "sudo",
                "install",
                "-d",
                "-m",
                "755",
                "-o",
                "greeter",
                "-g",
                "greeter",
                "/var/cache/tuigreet",
            )
        ),
        Cmd(("sudo", "systemctl", "daemon-reload")),
        Cmd(("sudo", "systemctl", "enable", "setvtrgb.service")),
    ]
    # One display manager: display-manager.service can point at only one
    if probe.check(("systemctl", "is-enabled", "--quiet", "sddm")):
        actions.append(Cmd(("sudo", "systemctl", "disable", "sddm")))
    return [
        *actions,
        Cmd(("sudo", "systemctl", "enable", "greetd.service")),
        Warn(
            "the login screen changes at the next boot; to go back:"
            " sudo systemctl disable greetd && sudo systemctl enable sddm"
        ),
    ]


def doom(system: System, probe: Probe) -> list[Action]:
    """Doom's core into ~/.config/emacs, then `doom install` against this
    repo's config, which must be linked first: without it Doom would write a
    default config of its own into ~/.config/doom."""
    home = probe.home
    config = probe.under_root(str(home / ".config/doom"))
    linked = config.resolve() == (probe.repo / "doom").resolve()
    if not linked and not probe.links_planned:
        raise PlanError(
            f"{home}/.config/doom does not point at {probe.repo}/doom;"
            " run ./bootstrap.py --links first"
        )
    emacs = home / ".config/emacs"
    clone = Cmd(
        (
            "git",
            "clone",
            "--depth",
            "1",
            "https://github.com/doomemacs/core",
            str(emacs),
        )
    )
    return [
        *([] if probe.under_root(str(emacs)).is_dir() else [clone]),
        Cmd((str(emacs / "bin/doom"), "install")),
    ]
