"""Tests for the sandbox Claude Code runs its shell commands in."""

from __future__ import annotations

import json
import tomllib
from pathlib import Path

AGENTS = Path(__file__).resolve().parents[2] / "agents"
SANDBOX = json.loads((AGENTS / "claude-settings.json").read_text())["sandbox"]


def test_the_sandbox_is_on() -> None:
    assert SANDBOX["enabled"] is True


def test_claude_does_not_start_without_it() -> None:
    """Otherwise commands run unsandboxed where bubblewrap can't start."""
    assert SANDBOX["failIfUnavailable"] is True


def test_keys_in_the_environment_stay_out_of_it() -> None:
    """Claude Code takes whole names only, so the usual ones are listed."""
    variables = SANDBOX["credentials"]["envVars"]
    assert {v["mode"] for v in variables} == {"deny"}
    names = [v["name"] for v in variables]
    assert names == sorted(set(names))
    assert {"ANTHROPIC_API_KEY", "GH_TOKEN", "NPM_TOKEN", "OPENAI_API_KEY"} <= set(
        names
    )


def test_codex_drops_keys_from_the_environment_too() -> None:
    """By pattern: its own, off by default, are KEY, SECRET and TOKEN."""
    config = tomllib.loads((AGENTS / "codex" / "config.toml").read_text())
    policy = config["shell_environment_policy"]
    assert policy["ignore_default_excludes"] is False
    assert "*PASSWORD*" in policy["exclude"]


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


def test_the_guards_are_read_only() -> None:
    """They run outside the sandbox, and in this repo a command could
    otherwise rewrite the hook that is to check the next one."""
    settings = json.loads((AGENTS / "claude-settings.json").read_text())
    hooks = {
        hook["command"].split()[0].replace('"$HOME"', "~")
        for group in settings["hooks"]["PreToolUse"]
        for hook in group["hooks"]
    }
    assert hooks | {"~/.pi/agent/extensions", "~/.codex/hooks.json"} <= set(
        SANDBOX["filesystem"]["denyWrite"]
    )


def test_no_writable_folder_holds_commands_or_settings() -> None:
    """A program written there would later run outside the sandbox."""
    risky = ("~/.local/bin", "~/.cargo/bin", "~/.config/emacs", "~/.claude")
    for path in SANDBOX["filesystem"]["allowWrite"]:
        assert path not in ("~", "~/.cargo", "~/.local", "~/.config")
        assert not path.startswith(risky), path
