from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path

import pytest

from installer.plan import Command, LinkConfigs, plan, run
from installer.steps import Probe
from installer.system import System

PROBE = Probe(repo=Path("/repo"), home=Path("/home/me"))
ARCH = System("arch", False)


def names(items: list[LinkConfigs | Command]) -> list[str]:
    return [str(item) for item in items]


def test_everything() -> None:
    items = plan({"links", "base", "doom", "heavy", "greeter"}, ARCH, PROBE)
    assert names(items) == [
        "link the configs",
        "./deps.sh --heavy --greeter --doom",
        "link the configs",
    ]


def test_without_the_base_set() -> None:
    assert names(plan({"doom"}, ARCH, PROBE)) == ["./deps.sh --skip-base --doom"]


def test_the_configs_alone_link_once() -> None:
    assert names(plan({"links"}, ARCH, PROBE)) == ["link the configs"]


def test_nothing() -> None:
    assert plan(set(), ARCH, PROBE) == []


def test_deps_sh_runs_in_the_repo() -> None:
    items = plan({"base"}, ARCH, PROBE, dry_run=True)
    assert items == [Command(("./deps.sh", "--dry-run"), Path("/repo"))]


@dataclass(frozen=True)
class Fake:
    name: str
    code: int = 0
    in_dry_run: bool = True

    def __str__(self) -> str:
        return self.name

    def execute(self, dry_run: bool) -> int:
        ran.append((self.name, dry_run))
        return self.code


ran: list[tuple[str, bool]] = []


def test_run_stops_at_the_first_failure() -> None:
    ran.clear()
    said: list[str] = []
    code = run([Fake("a"), Fake("b", 3), Fake("c")], say=said.append)  # type: ignore[list-item]
    assert code == 3
    assert ran == [("a", False), ("b", False)]
    assert said[-1].split("\n")[1:] == ["ok  a", "FAIL (3)  b", "skipped  c"]


def test_a_dry_run_shows_what_it_skips() -> None:
    ran.clear()
    said: list[str] = []
    items = [Fake("a", in_dry_run=False), Fake("b")]
    assert run(items, True, said.append) == 0  # type: ignore[arg-type]
    assert ran == [("b", True)]
    assert said[-1].split("\n")[1:] == ["would run  a", "ok  b"]


def test_a_dry_run_of_the_links_prints_them(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    item = LinkConfigs(System("macos", False), Probe(repo=Path("/repo"), home=tmp_path))
    assert item.execute(dry_run=True) == 0
    out = capsys.readouterr().out
    assert f"would link {tmp_path}/.zshrc -> zshrc" in out
    assert not (tmp_path / ".zshrc").exists()


def test_a_link_in_the_way_fails_the_item(tmp_path: Path) -> None:
    (tmp_path / ".zshrc").write_text("mine")
    item = LinkConfigs(System("macos", False), Probe(repo=Path("/repo"), home=tmp_path))
    assert item.execute(dry_run=False) == 1
