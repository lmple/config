from __future__ import annotations

import pytest

from installer import system
from installer.system import System, UnsupportedSystem, detect


@pytest.mark.parametrize(
    ("release", "distro"),
    [
        ("NAME=EndeavourOS\nID=endeavouros\nID_LIKE=arch\n", "arch"),
        ("ID=arch\n", "arch"),
        ('ID="manjaro"\n', "arch"),
        ("ID=ubuntu\nID_LIKE=debian\n", "ubuntu"),
        ("ID=debian\n", "debian"),
    ],
)
def test_the_distro_family_from_os_release(release: str, distro: str) -> None:
    assert detect("Linux", release, "6.18.2-arch1-1") == System(distro, wsl=False)


def test_a_mac() -> None:
    assert detect("Darwin", None, None) == System("macos", wsl=False)


def test_wsl_from_the_kernel_release() -> None:
    found = detect("Linux", "ID=ubuntu\n", "6.6.87.2-microsoft-standard-WSL2")
    assert found == System("ubuntu", wsl=True)


def test_an_unknown_distro_is_refused() -> None:
    with pytest.raises(UnsupportedSystem, match="fedora"):
        detect("Linux", "ID=fedora\n", None)


def test_deps_sh_overrides_still_apply(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("DEPS_DISTRO", "debian")
    monkeypatch.setenv("DEPS_WSL", "1")
    assert system.here() == System("debian", wsl=True)
    monkeypatch.setenv("DEPS_DISTRO", "plan9")
    with pytest.raises(UnsupportedSystem):
        system.here()
