"""The steps a machine's setup offers, where each applies, and how to tell
one already ran. The markers are rough on purpose: enough for the menu to
say where you stand, not a check that everything is in place."""

from __future__ import annotations

import os
import subprocess
from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass, field
from pathlib import Path

from installer.system import System

# Where a system tool may live beyond a user's PATH: Debian keeps ufw and
# clamd in sbin
SBIN = ("/usr/local/sbin", "/usr/sbin", "/sbin")


def _no(argv: Sequence[str]) -> bool:
    return False


def _nothing(argv: Sequence[str]) -> str:
    return ""


@dataclass(frozen=True)
class Probe:
    """What the markers and the plans look at: a filesystem from ROOT (/ for
    real), a home, a PATH, the environment, and commands asked quietly
    (CHECK: whether one succeeds, OUTPUT: what it prints). Tests give a
    directory and answers of their own; by default every command fails."""

    repo: Path
    home: Path
    root: Path = Path("/")
    path: tuple[str, ...] = field(default_factory=tuple)
    env: Mapping[str, str] = field(default_factory=dict)
    check: Callable[[Sequence[str]], bool] = _no
    output: Callable[[Sequence[str]], str] = _nothing
    # A dry run whose links step only printed its links: a plan that needs
    # them takes them as made
    links_planned: bool = False

    def under_root(self, path: str) -> Path:
        return self.root / path.lstrip("/")

    def which(self, name: str) -> bool:
        return any(
            os.access(self.under_root(directory) / name, os.X_OK)
            for directory in (*self.path, *SBIN)
        )

    def executable(self, path: Path | str) -> bool:
        """Whether PATH (from ROOT) is a file this user may run."""
        return os.access(self.under_root(str(path)), os.X_OK)

    def links_to(self, path: str, name: str) -> bool:
        """Whether the symlink PATH (from ROOT) points at a file called NAME."""
        link = self.under_root(path)
        return link.is_symlink() and Path(os.readlink(link)).name == name


def _check(argv: Sequence[str]) -> bool:
    try:
        done = subprocess.run(argv, capture_output=True, check=False)
    except FileNotFoundError:
        return False
    return done.returncode == 0


def _output(argv: Sequence[str]) -> str:
    return subprocess.run(argv, capture_output=True, text=True, check=True).stdout


def real_probe(repo: Path) -> Probe:
    return Probe(
        repo=repo,
        home=Path.home(),
        path=tuple(os.environ.get("PATH", "").split(os.pathsep)),
        env=dict(os.environ),
        check=_check,
        output=_output,
    )


@dataclass(frozen=True)
class Step:
    name: str
    label: str
    about: str
    where: str
    available: Callable[[System], bool]
    installed: Callable[[Probe], bool]
    # Ticked in the menu unless already installed
    usual: bool = False


def _everywhere(_system: System) -> bool:
    return True


def _linux(system: System) -> bool:
    return system.linux


def _linux_not_wsl(system: System) -> bool:
    return system.linux and not system.wsl


def _arch_not_wsl(system: System) -> bool:
    return system.distro == "arch" and not system.wsl


def _linked(probe: Probe) -> bool:
    doom = probe.home / ".config" / "doom"
    return doom.is_symlink() and doom.resolve() == (probe.repo / "doom").resolve()


STEPS: tuple[Step, ...] = (
    Step(
        "links",
        "Configs",
        "link this repo's configs into ~ and ~/.config",
        "everywhere",
        _everywhere,
        _linked,
        usual=True,
    ),
    Step(
        "base",
        "Base set",
        "packages, oh-my-zsh, Node, the coding agents, Lean, Quint, ...",
        "everywhere",
        _everywhere,
        lambda p: (
            (p.home / ".oh-my-zsh").is_dir() and (p.home / ".local/bin/claude").exists()
        ),
        usual=True,
    ),
    Step(
        "doom",
        "Doom Emacs",
        "Doom's core and doom install",
        "everywhere",
        _everywhere,
        lambda p: (p.home / ".config/emacs").is_dir(),
        usual=True,
    ),
    Step(
        "heavy",
        "Heavy extras",
        "TeX Live, LanguageTool, PlantUML: several GB",
        "everywhere",
        _everywhere,
        lambda p: p.which("tex"),
    ),
    Step(
        "firewall",
        "Firewall",
        "ufw: deny inbound, allow outbound",
        "Linux, not WSL",
        _linux_not_wsl,
        lambda p: p.which("ufw"),
    ),
    Step(
        "clamav",
        "ClamAV",
        "the virus scanner and its daemon, about 1 GB of RAM",
        "Linux",
        _linux,
        lambda p: p.which("clamd"),
    ),
    Step(
        "llama",
        "llama.cpp",
        "the local model's server",
        "Linux",
        _linux,
        lambda p: (p.home / ".local/bin/llama").exists(),
    ),
    Step(
        "hyprland",
        "Hyprland",
        "the desktop: Waybar, lock, idle, wifi and power tools",
        "Arch, not WSL",
        _arch_not_wsl,
        lambda p: p.which("Hyprland"),
    ),
    Step(
        "greeter",
        "Login screen",
        "greetd + tuigreet instead of SDDM, from the next boot",
        "Arch, not WSL",
        _arch_not_wsl,
        lambda p: p.links_to(
            "/etc/systemd/system/display-manager.service", "greetd.service"
        ),
    ),
)

BY_NAME = {step.name: step for step in STEPS}


def offered(system: System) -> tuple[Step, ...]:
    return tuple(step for step in STEPS if step.available(system))


def installed(steps: tuple[Step, ...], probe: Probe) -> frozenset[str]:
    return frozenset(step.name for step in steps if step.installed(probe))


def usual(steps: tuple[Step, ...], done: frozenset[str]) -> frozenset[str]:
    """What the menu ticks: the usual steps not done yet; the configs always,
    since linking them again is cheap and picks up new ones."""
    return frozenset(
        step.name
        for step in steps
        if step.name == "links" or (step.usual and step.name not in done)
    )
