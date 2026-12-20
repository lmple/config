"""Tests for merge_toml.py, and for the Codex config it merges."""

from __future__ import annotations

import datetime
import json
import tomllib
from pathlib import Path

import pytest

from installer import links
from installer.links import PrivateDirs
from installer.merge_toml import dumps, expand_home, merge, merge_file
from installer.steps import Probe
from installer.system import System

REPO = Path(__file__).resolve().parents[2]
AGENTS = REPO / "agents"


def test_merge_tables_key_by_key_the_source_winning() -> None:
    base = {"tui": {"a": 1, "b": 2}, "keep": True}
    over = {"tui": {"b": 3}, "new": "x"}
    assert merge(base, over) == {"tui": {"a": 1, "b": 3}, "keep": True, "new": "x"}


def test_merge_replaces_anything_but_two_tables() -> None:
    assert merge({"a": [1, 2], "b": {"c": 1}}, {"a": [3], "b": 4}) == {"a": [3], "b": 4}
    assert merge({"a": 1}, {"a": {"b": 2}}) == {"a": {"b": 2}}


def test_expand_home_only_a_leading_tilde_slash() -> None:
    value = {"~/.ssh": "deny", "x": ["~/a", "b~/c", "~"], "~": "~x"}
    assert expand_home(value, "/home/me") == {
        "/home/me/.ssh": "deny",
        "x": ["/home/me/a", "b~/c", "~"],
        "~": "~x",
    }


def test_dumps_reads_back_the_same() -> None:
    table = {
        "model": "gpt",
        "flag": False,
        "n": 3,
        "ratio": 0.5,
        "big": 1e20,
        "when": datetime.date(2026, 12, 20),
        "list": [1, "two", {"three": 3}],
        "empty": [],
        "text": 'quote " back \\ newline \n tab \t del \x7f é',
        "projects": {"/home/me/a b": {"trust_level": "trusted"}},
        "permissions": {
            "p": {"filesystem": {":workspace_roots": {"**/*.env": "deny"}}}
        },
        "nothing": {},
        "hooks": [{"matcher": "Bash", "sub": {"x": 1}}, {"matcher": "Edit"}],
    }
    assert tomllib.loads(dumps(table)) == table


def test_dumps_puts_plain_keys_before_tables() -> None:
    text = dumps({"t": {"a": 1}, "top": 2})
    assert text.index("top = 2") < text.index("[t]")


def test_dumps_of_nothing_is_empty() -> None:
    assert dumps({}) == ""


def test_merge_file_keeps_what_the_app_wrote(tmp_path: Path) -> None:
    src = tmp_path / "src.toml"
    dest = tmp_path / "config.toml"
    src.write_text('[analytics]\nenabled = false\n[perm.fs]\n"~/.ssh" = "deny"\n')
    dest.write_text(
        "[tui]\nscreen_reader_detection_done = true\n[analytics]\nenabled = true\n"
    )
    dest.chmod(0o600)
    merge_file(src, dest, "/home/me")
    assert tomllib.loads(dest.read_text()) == {
        "tui": {"screen_reader_detection_done": True},
        "analytics": {"enabled": False},
        "perm": {"fs": {"/home/me/.ssh": "deny"}},
    }
    assert dest.stat().st_mode & 0o777 == 0o600
    assert sorted(p.name for p in tmp_path.iterdir()) == ["config.toml", "src.toml"]


def test_merge_file_creates_a_missing_file(tmp_path: Path) -> None:
    src = tmp_path / "src.toml"
    src.write_text("a = 1\n")
    dest = tmp_path / "sub" / "config.toml"
    merge_file(src, dest, "/home/me")
    assert tomllib.loads(dest.read_text()) == {"a": 1}
    assert dest.stat().st_mode & 0o777 == 0o644


def test_merge_file_leaves_an_unreadable_file_alone(tmp_path: Path) -> None:
    src = tmp_path / "src.toml"
    src.write_text("a = 1\n")
    dest = tmp_path / "config.toml"
    dest.write_text("not = = toml\n")
    with pytest.raises(tomllib.TOMLDecodeError):
        merge_file(src, dest, "/home/me")
    assert dest.read_text() == "not = = toml\n"


# The Codex config in the repo

CODEX = tomllib.loads((AGENTS / "codex" / "config.toml").read_text())


def test_codex_sends_no_telemetry() -> None:
    assert CODEX["analytics"] == {"enabled": False}
    assert CODEX["feedback"] == {"enabled": False}
    assert CODEX["otel"] == {
        "exporter": "none",
        "metrics_exporter": "none",
        "trace_exporter": "none",
    }


def test_codex_reads_claude_md() -> None:
    assert CODEX["project_doc_fallback_filenames"] == ["CLAUDE.md"]


def test_codex_denies_what_claude_code_denies() -> None:
    """Every Read deny rule in claude-settings.json on a path has its sandbox
    rule; those on a pattern (encrypted files, .env) are left to the hook."""
    claude = json.loads((AGENTS / "claude-settings.json").read_text())
    filesystem = CODEX["permissions"][CODEX["default_permissions"]]["filesystem"]
    for rule in claude["permissions"]["deny"]:
        path = rule.removeprefix("Read(").removesuffix(")")
        if rule.startswith("Read(") and not path.startswith("//**/"):
            assert filesystem.get(path.removesuffix("/**")) == "deny", rule


def test_codex_read_only_denies_the_same() -> None:
    """agent-helper's read-only codex: the read-only profile its config
    selects only reads, and denies what the default one does."""
    read_only = tomllib.loads((AGENTS / "codex" / "read-only.config.toml").read_text())
    profiles = CODEX["permissions"]
    profile = profiles[read_only["default_permissions"]]
    assert profile["extends"] == ":read-only"
    assert profile["filesystem"] == profiles[CODEX["default_permissions"]]["filesystem"]


def test_codex_denies_no_pattern() -> None:
    """Codex expands a pattern by scanning the workspace when its sandbox
    starts, and fails to start on a directory it can't read."""
    filesystem = CODEX["permissions"][CODEX["default_permissions"]]["filesystem"]
    assert all(not isinstance(v, dict) and "*" not in k for k, v in filesystem.items())


def test_the_links_make_the_denied_paths_codex_guards_itself(tmp_path: Path) -> None:
    """Codex guards these at a workspace's root on its own; a deny rule on
    one that doesn't exist clashes with that when Codex runs in ~."""
    actions = links.plan(System("arch", False), Probe(repo=REPO, home=tmp_path))
    made = {p for a in actions if isinstance(a, PrivateDirs) for p in a.paths}
    filesystem = CODEX["permissions"][CODEX["default_permissions"]]["filesystem"]
    for name in (".aws", ".codex", ".agents", ".git"):
        if f"~/{name}" in filesystem:
            assert tmp_path / name in made, name
