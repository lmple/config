"""The steps beyond the base set, each planned for one system.

Each is offered only where it applies (installer/steps.py), so none checks
the system again beyond picking its packages."""

from __future__ import annotations

from installer.commands import Action, Cmd, Sh, Warn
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
    """Everything hypr/ and waybar/ start or bind: the compositor, its lock
    and idle daemons, the bar, the launcher and power menu (wofi),
    screenshots (grim, slurp; wl-clipboard is in the base set), the wifi tray
    applet, a polkit agent, Super+Shift+E's COSMIC Files and Super+B's
    Firefox (also in the base set, but here for --hyprland alone), the audio
    mixer and power profiles, whose daemon must also be running for the bar
    to switch them, and the notification daemon (mako; Plasma's only runs
    inside Plasma) with the notify-send that the battery alerts use
    (libnotify), and btop, which a click on the bar's CPU module opens.
    Fonts: JetBrainsMono Nerd Font for Waybar, mako and hyprlock (in the base
    set too), and Noto Sans as Waybar's fallback. Arch only: Debian and
    Ubuntu package Hyprland late or not at all, and hypr/hyprland.lua needs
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
            "cosmic-files",
            "firefox",
            "pavucontrol",
            "power-profiles-daemon",
            "mako",
            "libnotify",
            "btop",
            "ttf-jetbrains-mono-nerd",
            "noto-fonts",
        ),
        Cmd(("sudo", "systemctl", "enable", "--now", "power-profiles-daemon")),
    ]
