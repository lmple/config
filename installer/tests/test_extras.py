"""The extras' plans per system."""

from __future__ import annotations

from pathlib import Path

from installer import extras
import pytest

from installer.commands import Action, PlanError
from installer.steps import Probe
from installer.system import System

REPO = Path(__file__).resolve().parents[2]


def machine(root: Path) -> Probe:
    return Probe(repo=REPO, home=Path("/home/me"), root=root)


def text(actions: list[Action]) -> str:
    return "\n".join(str(a) for a in actions)


def test_heavy_per_distro(tmp_path: Path) -> None:
    probe = machine(tmp_path)
    arch = text(extras.heavy(System("arch", False), probe))
    assert "pacman -S --needed texlive texlive-langfrench" in arch
    assert "languagetool plantuml" in arch
    mac = text(extras.heavy(System("macos", False), probe))
    assert "brew install --cask mactex-no-gui" in mac
    ubuntu = text(extras.heavy(System("ubuntu", False), probe))
    debian = text(extras.heavy(System("debian", False), probe))
    assert "apt install texlive-full" in debian
    # Debian doesn't package texlab
    assert "texlab" in ubuntu and "texlab" not in debian


def test_firewall_turns_firewalld_off_first(tmp_path: Path) -> None:
    unit = ("systemctl", "list-unit-files", "firewalld.service")
    with_firewalld = Probe(
        repo=REPO,
        home=Path("/home/me"),
        root=tmp_path,
        check=lambda argv: tuple(argv) == unit,
    )
    actions = extras.firewall(System("arch", False), with_firewalld)
    plan = text(actions)
    assert plan.index("disable --now firewalld") < plan.index("enable --now ufw")
    assert "firewalld" not in text(
        extras.firewall(System("arch", False), machine(tmp_path))
    )
    debian = text(extras.firewall(System("debian", False), machine(tmp_path)))
    assert "apt install ufw" in debian and "systemctl" not in debian
    assert debian.endswith("+ sudo ufw status verbose")


def test_clamav_fetches_the_signatures_once(tmp_path: Path) -> None:
    first = text(extras.clamav(System("ubuntu", False), machine(tmp_path)))
    assert "apt install clamav clamav-daemon clamav-freshclam" in first
    assert "sudo freshclam" in first
    signatures = tmp_path / "var/lib/clamav"
    signatures.mkdir(parents=True)
    (signatures / "main.cvd").touch()
    again = text(extras.clamav(System("arch", False), machine(tmp_path)))
    assert "freshclam\n" not in again + "\n"
    assert again.endswith("enable --now clamav-freshclam clamav-daemon")


def test_llama_warns_about_a_distro_build(tmp_path: Path) -> None:
    clean = extras.llama(System("arch", False), machine(tmp_path))
    assert text(clean) == "+ curl -LsSf https://llama.app/install.sh | sh"
    (tmp_path / "usr/bin").mkdir(parents=True)
    (tmp_path / "usr/bin/llama-server").touch()
    assert "llama-server" in text(
        extras.llama(System("arch", False), machine(tmp_path))
    )


def test_hyprland(tmp_path: Path) -> None:
    plan = text(extras.hyprland(System("arch", False), machine(tmp_path)))
    assert "pacman -S --needed hyprland hyprlock" in plan
    # Emacs's checks in hyprland.lua
    assert "lua-language-server" in plan
    assert plan.endswith("enable --now power-profiles-daemon")


def test_greeter_replaces_sddm(tmp_path: Path) -> None:
    sddm = ("systemctl", "is-enabled", "--quiet", "sddm")
    with_sddm = Probe(
        repo=REPO,
        home=Path("/home/me"),
        root=tmp_path,
        check=lambda argv: tuple(argv) == sddm,
    )
    actions = extras.greeter(System("arch", False), with_sddm)
    plan = text(actions)
    assert f"+ {REPO}/theme/build.py" in plan
    assert f"sudo install -Dm644 {REPO}/desktop/greetd/pam /etc/pam.d/greetd" in plan
    assert plan.index("disable sddm") < plan.index("enable greetd.service")
    assert (
        "sddm"
        not in text(extras.greeter(System("arch", False), machine(tmp_path)))[:-120]
    )


def test_doom_needs_the_link(tmp_path: Path) -> None:
    with pytest.raises(PlanError, match="run ./bootstrap.py --links first"):
        extras.doom(System("arch", False), machine(tmp_path))


def test_doom_clones_once(tmp_path: Path) -> None:
    config = tmp_path / "home/me/.config"
    config.mkdir(parents=True)
    (config / "doom").symlink_to(REPO / "doom")
    first = text(extras.doom(System("macos", False), machine(tmp_path)))
    assert "git clone --depth 1 https://github.com/doomemacs/core" in first
    assert first.endswith("+ /home/me/.config/emacs/bin/doom install")
    (config / "emacs").mkdir()
    again = text(extras.doom(System("macos", False), machine(tmp_path)))
    assert again == "+ /home/me/.config/emacs/bin/doom install"
