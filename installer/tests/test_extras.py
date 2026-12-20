"""The extras' plans per system."""

from __future__ import annotations

from pathlib import Path

from installer import extras
from installer.commands import Action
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
