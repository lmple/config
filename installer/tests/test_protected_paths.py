"""The credential paths no agent may read are written down once per tool, each
in its own language: these tests keep the lists the same."""

from __future__ import annotations

import json
import re
import tomllib
from pathlib import Path, PurePosixPath

import pytest

AGENTS = Path(__file__).resolve().parents[2] / "agents"
LLM_TOOLS = AGENTS.parent / "doom" / "lisp" / "llm-tools.el"
PATHS_TS = AGENTS / "pi" / "extensions" / "lib" / "paths.ts"
CONFIRM_BASH = AGENTS / "pi" / "extensions" / "confirm-bash.ts"

# The local model may read these notes, so pi and gptel leave them to their own
# secrets check instead of listing them
SECRET_NOTES = "~/org/secrets"
# Claude Code reads its own memory and settings; the others need nothing there
CLAUDE_LOGIN = "~/.claude/.credentials.json"
CLAUDE_DIR = "~/.claude"
# Codex's git and gh run in its sandbox, and need gh's login there
GH_LOGIN = "~/.config/gh"
WINDOWS = "/mnt/c"


def between(path: Path, start: str, end: str) -> str:
    """The text of PATH from START to the next END, which must both be there."""
    _, found, rest = path.read_text().partition(start)
    assert found, f"{path.name}: no {start!r}"
    body, found, _ = rest.partition(end)
    assert found, f"{path.name}: no {end!r} after {start!r}"
    return body


def quoted_paths(text: str) -> set[str]:
    """The quoted paths in TEXT, a directory's final slash dropped."""
    return {p.removesuffix("/") for p in re.findall(r'"([~/][^"\s]*)"', text)}


def claude_paths() -> set[str]:
    """Claude Code's Read deny rules on a path, without those on a pattern."""
    settings = json.loads((AGENTS / "claude-settings.json").read_text())
    paths = {
        # "//" starts an absolute path in Claude Code's rules
        rule.removeprefix("Read(").removesuffix(")").removesuffix("/**")
        for rule in settings["permissions"]["deny"]
        if rule.startswith("Read(") and not rule.startswith("Read(//**/")
    }
    paths = {path.replace("//", "/", 1) for path in paths}
    assert {CLAUDE_LOGIN, SECRET_NOTES, GH_LOGIN, WINDOWS} <= paths
    return paths


def claude_refuses(path: str) -> bool:
    """Whether a Read deny rule of Claude Code covers PATH, a file under ~."""
    settings = json.loads((AGENTS / "claude-settings.json").read_text())
    patterns = [
        rule.removeprefix("Read(//**/").removesuffix(")")
        for rule in settings["permissions"]["deny"]
        if rule.startswith("Read(//**/")
    ]
    return any(PurePosixPath(path).match(pattern) for pattern in patterns) or any(
        path == denied or path.startswith(f"{denied}/") for denied in claude_paths()
    )


def test_claude_refuses_the_files_every_guard_refuses() -> None:
    cases = json.loads((AGENTS / "test" / "secret-paths.json").read_text())
    assert [p for p in cases["refused"] if not claude_refuses(p)] == []
    assert [p for p in cases["allowed"] if claude_refuses(p)] == []


def shared_paths() -> set[str]:
    """What pi and gptel should list, going by Claude Code's rules."""
    return claude_paths() - {SECRET_NOTES, CLAUDE_LOGIN} | {CLAUDE_DIR}


@pytest.mark.parametrize("profile", ["agents", "agents-read-only"])
def test_codex_denies_the_same_paths(profile: str) -> None:
    """All but gh's login; Windows' drive under WSL only, since where it
    doesn't exist no command could be approved to run outside the sandbox."""

    def denied(name: str) -> set[str]:
        config = tomllib.loads((AGENTS / "codex" / name).read_text())
        filesystem = config["permissions"][profile]["filesystem"]
        return {k for k, v in filesystem.items() if v == "deny"}

    assert denied("config.toml") == claude_paths() - {GH_LOGIN, WINDOWS}
    assert denied("wsl.toml") == {WINDOWS}


def test_pi_denies_the_same_paths() -> None:
    """And /proc, where a process's environment is one read away."""
    listed = quoted_paths(between(PATHS_TS, "export const DENIED_PATHS = [", "];"))
    assert listed == shared_paths() | {"/proc"}


def test_gptel_denies_the_same_paths() -> None:
    start = "(defconst my/gptel-tool-denied-paths\n  '("
    assert quoted_paths(between(LLM_TOOLS, start, ")")) == shared_paths()


def test_pi_asks_before_a_command_that_names_one() -> None:
    lines = [
        line
        for line in CONFIRM_BASH.read_text().splitlines()
        if '"reaches credentials"' in line or "\"reaches Windows'" in line
    ]
    assert len(lines) == 2
    # The rules match a path as text, its dots and slashes escaped
    text = "".join(lines).replace("\\", "")
    missing = {p for p in shared_paths() if p.removeprefix("~/") not in text}
    assert not missing
