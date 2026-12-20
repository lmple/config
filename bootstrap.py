#!/usr/bin/env python3
"""Set up this machine from the repo: a menu of the steps, or flags.

    ./bootstrap.py              pick the steps in a menu
    ./bootstrap.py --list       what this system offers, and what's installed
    ./bootstrap.py --base ...   those steps, without the menu (--help lists them)

The program is the installer package, which needs Python 3.11+. This file
runs on the 3.9 a fresh Mac has: there it installs Homebrew's Python first
and starts again under it. Kept to 3.9's syntax for that reason.
"""

from __future__ import annotations

import os
import platform
import subprocess
import sys

REPO = os.path.dirname(os.path.realpath(__file__))
BREW = "/opt/homebrew/bin/brew"
BREW_PYTHON = "/opt/homebrew/bin/python3"
HOMEBREW_INSTALLER = (
    "https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh"
)


def needs_newer_python(version: tuple[int, int]) -> bool:
    return version < (3, 11)


def brew_python() -> str:
    """Homebrew's Python 3, installing Homebrew and it when missing."""
    if not os.path.exists(BREW):
        # Downloaded first, so a failed download can't run half a script.
        # Homebrew's installer asks for sudo and brings the Command Line Tools.
        script = subprocess.run(
            ["curl", "-fsSL", HOMEBREW_INSTALLER],
            check=True,
            capture_output=True,
            text=True,
        ).stdout
        subprocess.run(["/bin/bash", "-c", script], check=True)
    subprocess.run([BREW, "install", "python"], check=True)
    return BREW_PYTHON


def main() -> int:
    if needs_newer_python(sys.version_info[:2]):
        if platform.system() != "Darwin":
            sys.exit(
                "bootstrap.py needs Python 3.11+, this is " + platform.python_version()
            )
        python = brew_python()
        os.execv(python, [python, os.path.realpath(__file__), *sys.argv[1:]])
    sys.path.insert(0, REPO)
    from installer.cli import main as cli_main

    return cli_main(sys.argv[1:], REPO)


if __name__ == "__main__":
    sys.exit(main())
