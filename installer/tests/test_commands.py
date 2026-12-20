from __future__ import annotations

from collections.abc import Mapping, Sequence
from pathlib import Path

import pytest

from installer.commands import (
    CommandFailed,
    Cmd,
    Section,
    Sh,
    UsePath,
    Warn,
    apply,
)


class Recorder:
    def __init__(self, fail: str = "") -> None:
        self.fail = fail
        self.ran: list[tuple[tuple[str, ...], str]] = []

    def __call__(self, argv: Sequence[str], env: Mapping[str, str]) -> int:
        self.ran.append((tuple(argv), env.get("PATH", "")))
        return 7 if self.fail in argv else 0


def test_runs_each_command_and_says_it() -> None:
    said: list[str] = []
    runner = Recorder()
    apply(
        [Section("one"), Cmd(("echo", "a b")), Sh("curl x | sh")],
        say=said.append,
        runner=runner,
        env={"PATH": "/usr/bin"},
    )
    assert said == ["\n==> one", "+ echo 'a b'", "+ curl x | sh"]
    assert [argv for argv, _ in runner.ran] == [
        ("echo", "a b"),
        ("bash", "-o", "pipefail", "-c", "curl x | sh"),
    ]


def test_a_dry_run_runs_nothing() -> None:
    said: list[str] = []
    runner = Recorder()
    apply([Cmd(("rm", "x"))], dry_run=True, say=said.append, runner=runner)
    assert said == ["+ rm x"]
    assert runner.ran == []


def test_the_first_failure_stops_the_rest() -> None:
    runner = Recorder(fail="b")
    with pytest.raises(CommandFailed) as failed:
        apply(
            [Cmd(("a",)), Cmd(("b",)), Cmd(("c",))],
            say=lambda _: None,
            runner=runner,
            env={},
        )
    assert failed.value.code == 7
    assert str(failed.value) == "b failed (7)"
    assert [argv for argv, _ in runner.ran] == [("a",), ("b",)]


def test_use_path_reaches_the_commands_after_it() -> None:
    runner = Recorder()
    apply(
        [Cmd(("a",)), UsePath(("/opt/homebrew/bin",)), Cmd(("b",))],
        say=lambda _: None,
        runner=runner,
        env={"PATH": "/usr/bin"},
    )
    assert [path for _, path in runner.ran] == [
        "/usr/bin",
        "/opt/homebrew/bin:/usr/bin",
    ]


def test_the_order_holds_in_a_piped_log() -> None:
    """Each line is out before the next command or warning: its output
    doesn't go through Python's buffer."""
    import subprocess
    import sys

    script = (
        "from installer.commands import Cmd, Warn, apply\n"
        "apply([Cmd(('echo', 'out')), Warn('w'), Cmd(('echo', 'after'))])\n"
    )
    done = subprocess.run(
        [sys.executable, "-c", script],
        cwd=Path(__file__).resolve().parents[2],
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        check=True,
    )
    assert done.stdout.splitlines() == [
        "+ echo out",
        "out",
        "warning: w",
        "+ echo after",
        "after",
    ]


def test_a_warning_goes_to_stderr(capsys: pytest.CaptureFixture[str]) -> None:
    said: list[str] = []
    apply([Warn("careful")], say=said.append, runner=Recorder())
    assert said == []
    assert capsys.readouterr().err == "warning: careful\n"
