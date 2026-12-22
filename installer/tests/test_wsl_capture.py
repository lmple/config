"""Firefox's capture links on WSL: Windows' Firefox hands org-protocol
links to a handler registered under the Windows user, which runs
emacsclient in the distro."""

from __future__ import annotations

import base64
from collections.abc import Sequence
from dataclasses import replace
from pathlib import Path

from installer import links
from installer.links import Note, Run
from installer.steps import Probe
from installer.system import System

REPO = Path(__file__).resolve().parents[2]
WSL = System("ubuntu", True)
ENV = {"WSL_DISTRO_NAME": "Ubuntu", "XDG_RUNTIME_DIR": "/run/user/1000"}
COMMAND = (
    '"C:\\Program Files\\WSL\\wslg.exe" -d "Ubuntu" --exec /usr/bin/env'
    " XDG_RUNTIME_DIR=/run/user/1000 emacsclient --no-wait --reuse-frame"
    ' --alternate-editor= "%1"'
)


def windows(root: Path, registered: str = "") -> Probe:
    """WSL with Windows' tools under /mnt/c, and REGISTERED as reg.exe's
    answer about the handler."""
    for tool in (links.WSLG, links.POWERSHELL, links.REG_EXE):
        path = root / tool.lstrip("/")
        path.parent.mkdir(parents=True, exist_ok=True)
        path.touch(mode=0o755)

    def query(argv: Sequence[str]) -> str:
        if argv[0] == "git":  # no ignore file of its own set
            return ""
        assert list(argv) == [links.REG_EXE, "query", links.HANDLER_KEY, "/ve"]
        return registered

    return Probe(
        repo=REPO,
        home=root / "home",
        root=root,
        env=ENV,
        # reg.exe fails while the key doesn't exist
        check=lambda argv: bool(query(argv)),
        output=query,
    )


def registrations(actions: list[links.Action]) -> list[Run]:
    return [a for a in actions if isinstance(a, Run) and a.argv[0] == links.POWERSHELL]


def script(run: Run) -> str:
    assert run.argv[1:4] == ("-NoProfile", "-NonInteractive", "-EncodedCommand")
    return base64.b64decode(run.argv[4]).decode("utf-16-le")


def test_the_command_runs_emacsclient_in_the_distro() -> None:
    """As doom/org-protocol.desktop's, through wslg.exe (no console window
    flashing), with the daemon's runtime folder: wsl's --exec has none, and
    emacsclient would start a second daemon."""
    assert links.org_protocol_command("Ubuntu", "/run/user/1000") == COMMAND


def test_wsl_registers_the_handler(tmp_path: Path) -> None:
    (run,) = registrations(links.plan(WSL, windows(tmp_path)))
    text = script(run)
    assert text.startswith("$ErrorActionPreference = 'Stop'")
    assert "'HKCU:\\Software\\Classes\\org-protocol'" in text
    assert "-Name 'URL Protocol' -Value ''" in text
    # PowerShell's single quotes: the command goes in as it is
    assert f"-Value '{COMMAND}'" in text
    assert "Windows' org-protocol handler" in str(run)


def test_a_quote_in_the_command_is_doubled() -> None:
    assert links.powershell_quote("it's") == "'it''s'"


def test_registered_already_changes_nothing(tmp_path: Path) -> None:
    answer = f"\r\n{links.HANDLER_KEY}\r\n    (Default)    REG_SZ    {COMMAND}\r\n"
    assert not registrations(links.plan(WSL, windows(tmp_path, answer)))


def test_no_wslg_is_told(tmp_path: Path) -> None:
    probe = windows(tmp_path)
    (tmp_path / links.WSLG.lstrip("/")).unlink()
    actions = links.plan(WSL, probe)
    assert not registrations(actions)
    assert any(isinstance(a, Note) and "wsl --update" in a.text for a in actions)


def test_without_the_distro_s_name_it_is_told(tmp_path: Path) -> None:
    probe = replace(windows(tmp_path), env={"XDG_RUNTIME_DIR": "/run/user/1000"})
    actions = links.plan(WSL, probe)
    assert not registrations(actions)
    assert any(isinstance(a, Note) and "WSL_DISTRO_NAME" in a.text for a in actions)


def test_only_on_wsl(tmp_path: Path) -> None:
    assert not registrations(links.plan(System("ubuntu", False), windows(tmp_path)))
