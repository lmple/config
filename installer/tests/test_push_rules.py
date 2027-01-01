"""Codex asks before a change on GitHub through its rules, which see only a
command's first words; push-guard.sh refuses the forms they miss. A command in
one list and not the other would go through unasked, or never."""

from __future__ import annotations

import ast
import json
import re
import subprocess
from itertools import product
from pathlib import Path

AGENTS = Path(__file__).resolve().parents[2] / "agents"
GUARD = AGENTS / "hooks" / "push-guard.sh"


def asked_by_rules() -> set[str]:
    """Every command prefix push.rules asks about, its alternatives expanded."""
    prefixes: set[str] = set()
    for node in ast.parse((AGENTS / "codex" / "rules" / "push.rules").read_text()).body:
        assert isinstance(node, ast.Expr) and isinstance(node.value, ast.Call)
        rule = {k.arg: ast.literal_eval(k.value) for k in node.value.keywords}
        assert rule["decision"] == "prompt"
        parts = [[p] if isinstance(p, str) else p for p in rule["pattern"]]
        prefixes |= {" ".join(words) for words in product(*parts)}
    return prefixes


def guard(agent: str, command: str) -> subprocess.CompletedProcess[str]:
    payload = {"tool_name": "Bash", "tool_input": {"command": command}}
    return subprocess.run(
        [str(GUARD), agent],
        input=json.dumps(payload),
        capture_output=True,
        text=True,
        timeout=10,
    )


def test_the_guard_leaves_codex_s_rules_what_they_ask_about() -> None:
    found = re.search(r"GH_ASKED='([^']*)'", GUARD.read_text())
    assert found
    asked = {f"gh {command}" for command in found[1].split("|")}
    api = {command for command in asked_by_rules() if command.startswith("gh api ")}
    assert api and asked_by_rules() == asked | api | {"git push"}


def test_every_agent_s_guard_knows_what_the_rules_ask_about() -> None:
    for command in sorted(asked_by_rules()):
        assert '"ask"' in guard("claude", command).stdout, command
        assert guard("codex", command).returncode == 0, command
        assert guard("codex", f"cd /x && {command}").returncode == 2, command
