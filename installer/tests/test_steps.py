from __future__ import annotations

from pathlib import Path

from installer import steps
from installer.steps import Probe
from installer.system import System


def names(found: tuple[steps.Step, ...]) -> list[str]:
    return [step.name for step in found]


def test_what_each_system_offers() -> None:
    every = names(steps.STEPS)
    assert names(steps.offered(System("arch", wsl=False))) == every
    assert names(steps.offered(System("macos", wsl=False))) == [
        "links",
        "base",
        "doom",
        "heavy",
    ]
    assert names(steps.offered(System("ubuntu", wsl=False))) == [
        "links",
        "base",
        "doom",
        "heavy",
        "firewall",
        "clamav",
        "llama",
    ]
    # No desktop, display manager or firewall of its own under WSL
    assert names(steps.offered(System("arch", wsl=True))) == [
        "links",
        "base",
        "doom",
        "heavy",
        "clamav",
        "llama",
    ]


def executable(path: Path) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("#!/bin/sh\n")
    path.chmod(0o755)


def test_the_markers(tmp_path: Path) -> None:
    repo, home, root = tmp_path / "repo", tmp_path / "home", tmp_path / "root"
    (repo / "doom").mkdir(parents=True)
    home.mkdir()
    probe = Probe(repo=repo, home=home, root=root, path=("/usr/bin",))
    assert steps.installed(steps.STEPS, probe) == frozenset()

    (home / ".config").mkdir()
    (home / ".config/doom").symlink_to(repo / "doom")
    (home / ".oh-my-zsh").mkdir()
    executable(home / ".local/bin/claude")
    (home / ".config/emacs").mkdir()
    executable(root / "usr/bin/tex")
    # Debian keeps ufw and clamd in sbin, off a user's PATH
    executable(root / "usr/sbin/ufw")
    executable(root / "usr/sbin/clamd")
    executable(home / ".local/bin/llama")
    executable(root / "usr/bin/Hyprland")
    (root / "etc/systemd/system").mkdir(parents=True)
    (root / "etc/systemd/system/display-manager.service").symlink_to(
        "/usr/lib/systemd/system/greetd.service"
    )
    assert steps.installed(steps.STEPS, probe) == frozenset(names(steps.STEPS))


def test_the_configs_linked_elsewhere_dont_count(tmp_path: Path) -> None:
    (tmp_path / "repo/doom").mkdir(parents=True)
    (tmp_path / "other").mkdir()
    (tmp_path / "home/.config").mkdir(parents=True)
    (tmp_path / "home/.config/doom").symlink_to(tmp_path / "other")
    probe = Probe(repo=tmp_path / "repo", home=tmp_path / "home", root=tmp_path)
    assert "links" not in steps.installed(steps.STEPS, probe)


def test_what_the_menu_ticks() -> None:
    offered = steps.offered(System("arch", wsl=False))
    assert steps.usual(offered, frozenset()) == {"links", "base", "doom"}
    # Done: unticked, but the configs are linked again anyway
    assert steps.usual(offered, frozenset({"links", "base", "doom"})) == {"links"}
