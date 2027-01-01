"""The links plan per system, and applying it to a made-up home."""

from __future__ import annotations

import json
import re
import stat
from collections.abc import Sequence
from dataclasses import replace
from pathlib import Path

import pytest

from installer import links
from installer.links import (
    IgnoreLine,
    Link,
    LinkError,
    MergeJson,
    MergeToml,
    Note,
    PrivateDirs,
    Run,
)
from installer.steps import Probe
from installer.system import System

REPO = Path(__file__).resolve().parents[2]
ARCH = System("arch", False)
MAC = System("macos", False)


def probe(home: Path, *tools: str) -> Probe:
    """A home with nothing in it, and only TOOLS on the PATH."""
    bin_dir = home / "bin"
    bin_dir.mkdir(parents=True, exist_ok=True)
    for tool in tools:
        (bin_dir / tool).touch(mode=0o755)
    # Rooted in the home, so that the real sbin's tools aren't seen
    return Probe(repo=REPO, home=home, root=home, path=("/bin",))


def dests(actions: list[links.Action]) -> set[str]:
    return {str(a.dest) for a in actions if isinstance(a, Link)}


def test_every_link_points_at_something_in_the_repo(tmp_path: Path) -> None:
    for system in (ARCH, MAC):
        for action in links.plan(system, probe(tmp_path)):
            if isinstance(action, Link | MergeJson):
                assert (REPO / action.src).exists(), action.src


def test_linux_gets_the_desktop_and_the_services(tmp_path: Path) -> None:
    found = dests(links.plan(ARCH, probe(tmp_path)))
    assert str(tmp_path / ".config/hypr") in found
    assert str(tmp_path / ".config/systemd/user/org-backup.timer") in found
    assert str(REPO / "terminal/ghostty/os.ghostty") not in found
    # A KDE colour scheme per palette, where Plasma lists them
    schemes = {d for d in found if d.endswith(".colors")}
    assert schemes == {
        str(tmp_path / f".local/share/color-schemes/{p.stem}.colors")
        for p in (REPO / "theme/palettes").glob("*.toml")
    }


def test_a_mac_gets_its_ghostty_settings_and_no_desktop(tmp_path: Path) -> None:
    found = dests(links.plan(MAC, probe(tmp_path)))
    assert str(REPO / "terminal/ghostty/os.ghostty") in found
    assert not any("hypr" in d or "systemd" in d for d in found)


def test_a_mac_without_emacs_client_app_is_told(tmp_path: Path) -> None:
    """Firefox hands org-protocol links to the system's handler, which on
    macOS is emacs-plus's Emacs Client.app."""

    def told(actions: list[links.Action]) -> bool:
        return any(
            isinstance(a, Note) and "Emacs Client.app" in a.text for a in actions
        )

    assert told(links.plan(MAC, probe(tmp_path)))
    (tmp_path / "Applications/Emacs Client.app").mkdir(parents=True)
    assert not told(links.plan(MAC, probe(tmp_path)))
    assert not told(links.plan(ARCH, probe(tmp_path)))


def test_codex_s_sites_are_asked_for_until_they_are_in_etc(tmp_path: Path) -> None:
    def told() -> bool:
        actions = links.plan(ARCH, probe(tmp_path))
        return any(isinstance(a, Note) and "/etc/codex" in a.text for a in actions)

    assert told()
    sites = tmp_path / "etc/codex/requirements.toml"
    sites.parent.mkdir(parents=True)
    sites.write_text("[experimental_network]\n")
    assert told()
    sites.write_text((REPO / "agents/codex/requirements.toml").read_text())
    assert not told()


def test_codex_is_kept_off_windows_drive_under_wsl_only(tmp_path: Path) -> None:
    def merged(system: System) -> list[str]:
        actions = links.plan(system, probe(tmp_path))
        return [a.src for a in actions if isinstance(a, MergeToml)]

    assert merged(ARCH) == ["agents/codex/config.toml"]
    wsl = System("ubuntu", True)
    assert merged(wsl) == ["agents/codex/config.toml", "agents/codex/wsl.toml"]


def test_xdg_mime_once_it_is_installed(tmp_path: Path) -> None:
    before = links.plan(ARCH, probe(tmp_path))
    assert any(isinstance(a, Note) and "xdg-mime" in a.text for a in before)
    assert not any(isinstance(a, Run) and a.argv[0] == "xdg-mime" for a in before)
    after = links.plan(ARCH, probe(tmp_path, "xdg-mime"))
    assert any(isinstance(a, Run) and a.argv[0] == "xdg-mime" for a in after)


def test_the_agent_reload_only_with_gnupg(tmp_path: Path) -> None:
    def reloads(actions: list[links.Action]) -> bool:
        return any(isinstance(a, Run) and a.argv[0] == "gpgconf" for a in actions)

    assert not reloads(links.plan(MAC, probe(tmp_path)))
    assert reloads(links.plan(MAC, probe(tmp_path, "gpgconf")))


def test_user_js_once_firefox_has_a_profile(tmp_path: Path) -> None:
    before = links.plan(ARCH, probe(tmp_path))
    assert any(isinstance(a, Note) and "Firefox" in a.text for a in before)
    root = tmp_path / ".config/mozilla/firefox"
    (root / "p").mkdir(parents=True)
    (root / "profiles.ini").write_text("[InstallAAAA]\nDefault=p\n")
    found = dests(links.plan(ARCH, probe(tmp_path)))
    assert str(root / "p/user.js") in found
    # The active palette's colours, from where Firefox reads them
    assert str(root / "p/chrome/userChrome.css") in found
    assert str(root / "p/chrome/userContent.css") in found


def test_the_private_directories_come_before_their_contents(tmp_path: Path) -> None:
    actions = links.plan(ARCH, probe(tmp_path))
    private = next(i for i, a in enumerate(actions) if isinstance(a, PrivateDirs))
    agent = next(
        i
        for i, a in enumerate(actions)
        if isinstance(a, Link) and a.dest.name == "gpg-agent.conf"
    )
    assert private < agent


def ignored(actions: list[links.Action]) -> list[IgnoreLine]:
    return [a for a in actions if isinstance(a, IgnoreLine)]


def test_the_handoff_is_ignored_where_git_looks(tmp_path: Path) -> None:
    """In the file core.excludesfile names, else in git's default one, which
    git doesn't read once the setting names another."""
    plain = probe(tmp_path)
    assert ignored(links.plan(ARCH, plain)) == [
        IgnoreLine("HANDOFF.md", tmp_path / ".config/git/ignore")
    ]
    named = replace(
        plain,
        check=lambda argv: "core.excludesfile" in argv,
        output=lambda argv: "/elsewhere/ignore\n",
    )
    assert ignored(links.plan(ARCH, named)) == [
        IgnoreLine("HANDOFF.md", Path("/elsewhere/ignore"))
    ]


def test_an_ignored_line_is_added_once_below_the_others(tmp_path: Path) -> None:
    dest = tmp_path / "git/ignore"
    action = IgnoreLine("HANDOFF.md", dest)
    links.apply([action], REPO, lambda _: None)
    assert dest.read_text() == "HANDOFF.md\n"
    dest.write_text("*.swp")  # no newline at the end
    links.apply([action, action], REPO, lambda _: None)
    assert dest.read_text() == "*.swp\nHANDOFF.md\n"


class Recorder:
    def __init__(self) -> None:
        self.ran: list[tuple[str, ...]] = []

    def __call__(self, argv: Sequence[str]) -> None:
        self.ran.append(tuple(argv))


def test_a_fresh_home_gets_everything(tmp_path: Path) -> None:
    home = tmp_path / "home"
    actions = links.plan(ARCH, probe(home, "xdg-mime"))
    execute = Recorder()
    said: list[str] = []
    links.apply(actions, REPO, said.append, execute)
    assert (home / ".config/doom").resolve() == REPO / "doom"
    assert (home / ".claude/hooks/push-guard.sh").resolve() == (
        REPO / "agents/hooks/push-guard.sh"
    )
    assert stat.S_IMODE((home / ".gnupg").stat().st_mode) == 0o700
    assert json.loads((home / ".pi/agent/settings.json").read_text()) == json.loads(
        (REPO / "agents/pi/settings.json").read_text()
    )
    assert (home / ".codex/config.toml").exists()
    # Every hook Codex is told to run is there
    for hook in re.findall(
        r"/\.codex/(hooks/[\w.-]+)", (REPO / "agents/codex/hooks.json").read_text()
    ):
        assert (home / ".codex" / hook).exists(), hook
    assert (home / ".codex/rules/push.rules").resolve() == (
        REPO / "agents/codex/rules/push.rules"
    )
    assert [argv[0] for argv in execute.ran] == [
        "xdg-mime",
        str(REPO / "theme/build.py"),
    ]
    assert said == [str(a) for a in actions]


def test_running_it_again_changes_nothing(tmp_path: Path) -> None:
    home = tmp_path / "home"
    # A Mac's plan links into the repo too: into a made-up one, or this
    # machine's Ghostty would read macOS's settings
    repo = tmp_path / "repo"
    actions = links.plan(MAC, replace(probe(home), repo=repo))
    links.apply(actions, REPO, lambda _: None, Recorder())
    links.apply(actions, REPO, lambda _: None, Recorder())
    assert (home / ".config/doom").resolve() == REPO / "doom"
    assert (repo / "terminal/ghostty/os.ghostty").resolve() == (
        REPO / "terminal/ghostty/macos.ghostty"
    )


def test_a_symlink_is_replaced(tmp_path: Path) -> None:
    dest = tmp_path / "zshrc"
    dest.symlink_to(tmp_path / "elsewhere")
    links.apply([Link("terminal/zshrc", dest)], REPO, lambda _: None)
    assert dest.resolve() == REPO / "terminal/zshrc"


def test_a_real_file_stops_everything(tmp_path: Path) -> None:
    taken = tmp_path / "zshrc"
    taken.write_text("mine")
    after = tmp_path / "starship.toml"
    with pytest.raises(LinkError, match="is not a symlink"):
        links.apply(
            [Link("terminal/zshrc", taken), Link("terminal/starship.toml", after)],
            REPO,
            lambda _: None,
        )
    assert taken.read_text() == "mine"
    assert not after.exists()


def test_merge_json_keeps_the_app_s_keys_and_the_mode(tmp_path: Path) -> None:
    src = tmp_path / "src.json"
    src.write_text('{"theme": "dark", "nested": {"a": 1}}')
    dest = tmp_path / "out/settings.json"
    dest.parent.mkdir()
    dest.write_text('{"model": "local", "theme": "light", "nested": {"b": 2}}')
    dest.chmod(0o600)
    links.apply([MergeJson("src.json", dest)], tmp_path, lambda _: None)
    assert json.loads(dest.read_text()) == {
        "model": "local",
        "theme": "dark",
        "nested": {"a": 1, "b": 2},
    }
    assert stat.S_IMODE(dest.stat().st_mode) == 0o600


def test_merge_json_copies_when_there_is_nothing_yet(tmp_path: Path) -> None:
    src = tmp_path / "src.json"
    src.write_text('{"theme": "dark"}')
    dest = tmp_path / "new/dir/settings.json"
    links.apply([MergeJson("src.json", dest)], tmp_path, lambda _: None)
    assert json.loads(dest.read_text()) == {"theme": "dark"}
    assert stat.S_IMODE(dest.stat().st_mode) == 0o644
