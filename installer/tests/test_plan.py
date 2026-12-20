from __future__ import annotations

from collections.abc import Sequence
from pathlib import Path

from installer.plan import Command, plan, run


def argvs(commands: list[Command]) -> list[str]:
    return [str(command) for command in commands]


def test_everything() -> None:
    assert argvs(plan({"links", "base", "doom", "heavy", "greeter"})) == [
        "./install.sh",
        "./deps.sh --heavy --greeter --doom",
        "./install.sh",
    ]


def test_without_the_base_set() -> None:
    assert argvs(plan({"doom"})) == ["./deps.sh --skip-base --doom"]


def test_the_configs_alone_link_once() -> None:
    assert argvs(plan({"links"})) == ["./install.sh"]


def test_nothing() -> None:
    assert plan(set()) == []


def test_a_dry_run_runs_only_deps_sh() -> None:
    commands = plan({"links", "base"}, dry_run=True)
    assert argvs(commands) == ["./install.sh", "./deps.sh --dry-run", "./install.sh"]
    assert [c.in_dry_run for c in commands] == [False, True, False]


class Recorder:
    def __init__(self, codes: dict[str, int]) -> None:
        self.codes = codes
        self.ran: list[str] = []

    def __call__(self, argv: Sequence[str], cwd: Path) -> int:
        self.ran.append(" ".join(argv))
        return self.codes.get(" ".join(argv), 0)


def test_run_stops_at_the_first_failure(tmp_path: Path) -> None:
    said: list[str] = []
    execute = Recorder({"./deps.sh": 3})
    code = run(plan({"links", "base"}), tmp_path, execute=execute, say=said.append)
    assert code == 3
    assert execute.ran == ["./install.sh", "./deps.sh"]
    assert said[-1].split("\n")[1:] == [
        "ok  ./install.sh",
        "FAIL (3)  ./deps.sh",
        "skipped  ./install.sh",
    ]


def test_a_dry_run_shows_what_it_skips(tmp_path: Path) -> None:
    said: list[str] = []
    execute = Recorder({})
    commands = plan({"links", "base"}, dry_run=True)
    assert run(commands, tmp_path, True, execute, said.append) == 0
    assert execute.ran == ["./deps.sh --dry-run"]
    assert said[-1].split("\n")[1:] == [
        "would run  ./install.sh",
        "ok  ./deps.sh --dry-run",
        "would run  ./install.sh",
    ]
