"""Finding the Firefox profile, on made-up profiles.ini files."""

from __future__ import annotations

from pathlib import Path

import pytest

from installer.firefox import FirefoxError, find, profile
from installer.system import System


def firefox(root: Path, ini: str, *profiles: str) -> Path:
    for name in profiles:
        (root / name).mkdir(parents=True)
    root.mkdir(parents=True, exist_ok=True)
    (root / "profiles.ini").write_text(ini)
    return root


def test_the_install_s_profile_wins(tmp_path: Path) -> None:
    """As on this machine: the install opens default-release, while the
    profile manager's default is another profile."""
    root = firefox(
        tmp_path,
        "[Install4F96D1932A9F858E]\nDefault=b.default-release\nLocked=1\n\n"
        "[Profile1]\nName=default\nIsRelative=1\nPath=a.default\nDefault=1\n\n"
        "[Profile0]\nName=default-release\nIsRelative=1\nPath=b.default-release\n",
        "a.default",
        "b.default-release",
    )
    assert profile(root) == root / "b.default-release"


def test_no_install_the_default_profile(tmp_path: Path) -> None:
    root = firefox(
        tmp_path,
        "[Profile0]\nName=other\nIsRelative=1\nPath=b.other\n\n"
        "[Profile1]\nName=default\nIsRelative=1\nPath=a.default\nDefault=1\n\n"
        "[General]\nStartWithLastProfile=1\n",
        "a.default",
        "b.other",
    )
    assert profile(root) == root / "a.default"


def test_an_absolute_path(tmp_path: Path) -> None:
    elsewhere = tmp_path / "elsewhere/p"
    elsewhere.mkdir(parents=True)
    root = firefox(
        tmp_path / "ff",
        f"[Profile0]\nName=p\nIsRelative=0\nPath={elsewhere}\nDefault=1\n",
    )
    assert profile(root) == elsewhere


def test_never_run_nothing(tmp_path: Path) -> None:
    assert profile(tmp_path) is None


def test_two_installs_two_profiles(tmp_path: Path) -> None:
    root = firefox(
        tmp_path, "[InstallAAAA]\nDefault=a\n\n[InstallBBBB]\nDefault=b\n", "a", "b"
    )
    with pytest.raises(FirefoxError, match="several Firefox installs"):
        profile(root)


def test_two_installs_one_profile(tmp_path: Path) -> None:
    root = firefox(
        tmp_path, "[InstallAAAA]\nDefault=a\n\n[InstallBBBB]\nDefault=a\n", "a"
    )
    assert profile(root) == root / "a"


def test_a_missing_profile(tmp_path: Path) -> None:
    root = firefox(tmp_path, "[InstallAAAA]\nDefault=missing\n")
    with pytest.raises(FirefoxError, match="is missing"):
        profile(root)


def test_no_default_at_all(tmp_path: Path) -> None:
    root = firefox(tmp_path, "[Profile0]\nName=a\nIsRelative=1\nPath=a\n", "a")
    with pytest.raises(FirefoxError, match="no default profile"):
        profile(root)


INI = "[InstallAAAA]\nDefault=p\n"


def test_find_prefers_the_xdg_place(tmp_path: Path) -> None:
    firefox(tmp_path / ".config/mozilla/firefox", INI, "p")
    firefox(tmp_path / ".mozilla/firefox", INI, "p")
    found = find(tmp_path, System("arch", False))
    assert found == tmp_path / ".config/mozilla/firefox/p"


def test_find_falls_back_to_the_old_place(tmp_path: Path) -> None:
    firefox(tmp_path / ".mozilla/firefox", INI, "p")
    assert find(tmp_path, System("ubuntu", True)) == tmp_path / ".mozilla/firefox/p"


def test_find_on_a_mac(tmp_path: Path) -> None:
    firefox(tmp_path / ".mozilla/firefox", INI, "p")
    assert find(tmp_path, System("macos", False)) is None
    firefox(tmp_path / "Library/Application Support/Firefox", INI, "p")
    assert find(tmp_path, System("macos", False)) == (
        tmp_path / "Library/Application Support/Firefox/p"
    )
