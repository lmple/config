"""The steps beyond the base set, each planned for one system.

Each is offered only where it applies (installer/steps.py), so none checks
the system again beyond picking its packages."""

from __future__ import annotations

from installer.commands import Action, Cmd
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
