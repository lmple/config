from __future__ import annotations

from pathlib import Path

import pytest

from installer import cli, plan, steps
from installer.steps import Probe


@pytest.fixture
def mac(monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> list[list[str]]:
    """A Mac with nothing installed; the commands it would run, recorded."""
    monkeypatch.setenv("DEPS_DISTRO", "macos")
    monkeypatch.setattr(
        steps, "real_probe", lambda repo: Probe(repo=repo, home=tmp_path, root=tmp_path)
    )
    ran: list[list[str]] = []

    def record(commands: list[plan.LinkConfigs | plan.Command], dry_run: bool) -> int:
        ran.append([str(c) for c in commands])
        return 0

    monkeypatch.setattr(plan, "run", record)
    return ran


def test_list(mac: list[list[str]], capsys: pytest.CaptureFixture[str]) -> None:
    assert cli.main(["--list"], "/repo") == 0
    out = capsys.readouterr().out.splitlines()
    assert [line.split()[0] for line in out] == ["links", "base", "doom", "heavy"]
    assert all(line.split()[1] == "-" for line in out)


def test_flags_run_without_the_menu(mac: list[list[str]]) -> None:
    assert cli.main(["--links", "--doom"], "/repo") == 0
    assert mac == [
        ["link the configs", "./deps.sh --skip-base --doom", "link the configs"]
    ]


def test_a_step_this_system_lacks(
    mac: list[list[str]], capsys: pytest.CaptureFixture[str]
) -> None:
    assert cli.main(["--hyprland"], "/repo") == 2
    assert "--hyprland is for Arch, not WSL" in capsys.readouterr().err
    assert mac == []


def test_no_terminal_no_menu(
    mac: list[list[str]],
    monkeypatch: pytest.MonkeyPatch,
    capsys: pytest.CaptureFixture[str],
) -> None:
    monkeypatch.setattr("sys.stdin.isatty", lambda: False)
    assert cli.main([], "/repo") == 2
    assert "name the steps" in capsys.readouterr().err
