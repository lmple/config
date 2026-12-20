"""Which system this is: the distro family the packages come from, and WSL."""

from __future__ import annotations

import os
import platform
from dataclasses import dataclass
from pathlib import Path

DISTROS = ("arch", "ubuntu", "debian", "macos")
# /etc/os-release's ID for each family this repo knows
FAMILIES = {
    "arch": "arch",
    "endeavouros": "arch",
    "manjaro": "arch",
    "ubuntu": "ubuntu",
    "debian": "debian",
}


@dataclass(frozen=True)
class System:
    distro: str
    wsl: bool

    @property
    def linux(self) -> bool:
        return self.distro != "macos"


class UnsupportedSystem(Exception):
    pass


def os_release_id(text: str) -> str:
    """The ID= of an /etc/os-release, unquoted."""
    for line in text.splitlines():
        key, _, value = line.partition("=")
        if key.strip() == "ID":
            return value.strip().strip("\"'")
    raise UnsupportedSystem("/etc/os-release has no ID")


def detect(kernel: str, os_release: str | None, kernel_release: str | None) -> System:
    """The system from uname -s, /etc/os-release and the kernel's release."""
    if kernel == "Darwin":
        return System("macos", wsl=False)
    if os_release is None:
        raise UnsupportedSystem("no /etc/os-release")
    found = os_release_id(os_release)
    if found not in FAMILIES:
        raise UnsupportedSystem(
            f"unsupported distro '{found}' (set DEPS_DISTRO={'|'.join(DISTROS)} to force)"
        )
    wsl = kernel_release is not None and "microsoft" in kernel_release.lower()
    return System(FAMILIES[found], wsl)


def _read(path: str) -> str | None:
    try:
        return Path(path).read_text()
    except FileNotFoundError:
        return None


def here() -> System:
    """This machine; DEPS_DISTRO and DEPS_WSL=1/0 override it, to plan for
    another system with --dry-run."""
    forced = os.environ.get("DEPS_DISTRO")
    if forced is not None and forced not in DISTROS:
        raise UnsupportedSystem(f"DEPS_DISTRO must be one of {', '.join(DISTROS)}")
    found = (
        System(forced, wsl=False)
        if forced
        else detect(
            platform.system(),
            _read("/etc/os-release"),
            _read("/proc/sys/kernel/osrelease"),
        )
    )
    wsl = {"1": True, "0": False}.get(os.environ.get("DEPS_WSL", ""), found.wsl)
    return System(found.distro, wsl)
