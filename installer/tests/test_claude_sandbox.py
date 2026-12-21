"""Tests for the sandbox Claude Code runs its shell commands in."""

from __future__ import annotations

import json
import tomllib
from pathlib import Path

AGENTS = Path(__file__).resolve().parents[2] / "agents"
SANDBOX = json.loads((AGENTS / "claude-settings.json").read_text())["sandbox"]


def test_the_sandbox_is_on() -> None:
    assert SANDBOX["enabled"] is True


def test_unix_sockets_stay_closed() -> None:
    """On Linux it's all of them or none, and systemd's or Emacs's runs
    anything outside the sandbox: what needs one is excluded by name."""
    assert "allowAllUnixSockets" not in SANDBOX["network"]


def test_an_excluded_command_is_excluded_through_rtk_too() -> None:
    """rtk's hook rewrites git and gh before the sandbox sees them."""
    excluded = SANDBOX["excludedCommands"]
    for command in ("git *", "gh *"):
        assert command in excluded and f"rtk {command}" in excluded


def test_godot_s_folders_are_writable_as_in_codex() -> None:
    config = tomllib.loads((AGENTS / "codex" / "config.toml").read_text())
    filesystem = config["permissions"]["agents"]["filesystem"]
    writes = {path for path, access in filesystem.items() if access == "write"}
    assert writes <= set(SANDBOX["filesystem"]["allowWrite"])


def test_no_writable_folder_holds_commands_or_settings() -> None:
    """A program written there would later run outside the sandbox."""
    risky = ("~/.local/bin", "~/.cargo/bin", "~/.config/emacs", "~/.claude")
    for path in SANDBOX["filesystem"]["allowWrite"]:
        assert path not in ("~", "~/.cargo", "~/.local", "~/.config")
        assert not path.startswith(risky), path
