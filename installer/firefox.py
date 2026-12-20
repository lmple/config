"""The Firefox profile this machine opens, for user.js to be linked into."""

from __future__ import annotations

import configparser
from pathlib import Path

from installer.system import System


class FirefoxError(Exception):
    pass


def roots(home: Path, system: System) -> list[Path]:
    """Where profiles.ini may be: ~/.config/mozilla/firefox since Firefox moved
    to XDG, ~/.mozilla/firefox before, ~/Library/Application Support on a Mac."""
    if system.distro == "macos":
        return [home / "Library/Application Support/Firefox"]
    return [home / ".config/mozilla/firefox", home / ".mozilla/firefox"]


def profile(root: Path) -> Path | None:
    """The profile directory the install under ROOT opens, or None when
    Firefox has never run there.

    It is the [Install...] section's Default: a profile marked Default=1 is
    only the profile manager's choice, which an install overrides. Several
    installs with different profiles: which is "the" browser is for you to
    say, so it stops."""
    ini = root / "profiles.ini"
    if not ini.exists():
        return None
    parser = configparser.ConfigParser(interpolation=None, strict=False)
    parser.read(ini)
    installs = sorted(
        {
            parser[name]["default"]
            for name in parser.sections()
            if name.startswith("Install") and "default" in parser[name]
        }
    )
    if len(installs) > 1:
        raise FirefoxError(
            f"several Firefox installs open different profiles in {ini}: "
            + " ".join(installs)
        )
    if installs:
        found = Path(installs[0])
        directory = found if found.is_absolute() else root / found
    else:
        chosen = [
            parser[name]
            for name in parser.sections()
            if name.startswith("Profile") and parser[name].get("default") == "1"
        ]
        if not chosen:
            raise FirefoxError(f"no default profile in {ini}")
        section = chosen[0]
        relative = section.get("isrelative") == "1"
        directory = root / section["path"] if relative else Path(section["path"])
    if not directory.is_dir():
        raise FirefoxError(f"the profile in {ini} is missing: {directory}")
    return directory


def find(home: Path, system: System) -> Path | None:
    """The profile this machine opens, from the first place with a profiles.ini."""
    for root in roots(home, system):
        if (root / "profiles.ini").exists():
            return profile(root)
    return None
