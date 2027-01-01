"""Linking this repo's configs into ~ and ~/.config.

A link replaces a symlink but stops at a real file or directory, so running
it again never destroys anything. A config the app also writes to (pi's
settings.json, Codex's config.toml) is merged instead, the repo's keys
winning. Planned as data, then applied: a dry run prints the plan."""

from __future__ import annotations

import base64
import json
import os
import shlex
import shutil
import subprocess
import tempfile
from collections.abc import Callable, Sequence
from dataclasses import dataclass
from pathlib import Path

from installer import firefox
from installer.merge_toml import merge, merge_file
from installer.steps import Probe
from installer.system import System


class LinkError(Exception):
    pass


@dataclass(frozen=True)
class Link:
    """DEST pointing at SRC, relative to the repo."""

    src: str
    dest: Path

    def __str__(self) -> str:
        return f"link {self.dest} -> {self.src}"


@dataclass(frozen=True)
class MergeJson:
    src: str
    dest: Path

    def __str__(self) -> str:
        return f"merge {self.src} into {self.dest}"


@dataclass(frozen=True)
class MergeToml:
    src: str
    dest: Path
    # Codex's rules name ~/ paths, which it wants absolute
    home: str

    def __str__(self) -> str:
        return f"merge {self.src} into {self.dest}"


@dataclass(frozen=True)
class PrivateDirs:
    """Directories only you can read, made or set so."""

    paths: tuple[Path, ...]

    def __str__(self) -> str:
        return "make " + " ".join(str(p) for p in self.paths) + " (0700)"


@dataclass(frozen=True)
class Run:
    argv: tuple[str, ...]
    # What the plan says in place of a command it can't show readably
    label: str = ""

    def __str__(self) -> str:
        return self.label or "run " + " ".join(self.argv)


@dataclass(frozen=True)
class Note:
    text: str

    def __str__(self) -> str:
        return self.text


@dataclass(frozen=True)
class IgnoreLine:
    """LINE in git's ignore file DEST. Added rather than linked: the file is
    the machine's own, and Claude Code writes to it too."""

    line: str
    dest: Path

    def __str__(self) -> str:
        return f"have git ignore {self.line} in every project ({self.dest})"


Action = Link | MergeJson | MergeToml | PrivateDirs | Run | Note | IgnoreLine

EMACS_CLIENT_APP = "/Applications/Emacs Client.app"

# Windows' side of WSL, from the distro: by full path, as zshrc's PATH has
# no Windows directory once wsl.conf is in effect
WSLG = "/mnt/c/Program Files/WSL/wslg.exe"
POWERSHELL = "/mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe"
REG_EXE = "/mnt/c/Windows/System32/reg.exe"
HANDLER_KEY = r"HKCU\Software\Classes\org-protocol\shell\open\command"


def org_protocol_command(distro: str, runtime_dir: str) -> str:
    """Windows' command for an org-protocol link: doom/org-protocol.desktop's
    emacsclient, in DISTRO. wslg.exe, unlike wsl.exe, opens no console
    window; --exec runs no shell, so the link's & stay as they are. Nor does
    it set XDG_RUNTIME_DIR, without which emacsclient misses the daemon's
    socket and starts a second daemon: RUNTIME_DIR is the daemon's."""
    return (
        r'"C:\Program Files\WSL\wslg.exe"'
        f' -d "{distro}" --exec /usr/bin/env XDG_RUNTIME_DIR={runtime_dir}'
        ' emacsclient --no-wait --reuse-frame --alternate-editor= "%1"'
    )


def powershell_quote(text: str) -> str:
    """TEXT as a PowerShell single-quoted string, which expands nothing."""
    return "'" + text.replace("'", "''") + "'"


def _windows_org_protocol(probe: Probe) -> list[Action]:
    """Under WSL the browser is Windows' Firefox: it hands org-protocol
    links (the capture bookmarks) to the handler registered for the Windows
    user (HKCU, no admin rights). Written by PowerShell's -EncodedCommand:
    WSL passes base64 to Windows as it is, where the command's own quotes
    would depend on how WSL quotes arguments for Windows."""
    distro = probe.env.get("WSL_DISTRO_NAME")
    runtime_dir = probe.env.get("XDG_RUNTIME_DIR")
    if not distro or not runtime_dir:
        return [
            Note(
                "WSL_DISTRO_NAME or XDG_RUNTIME_DIR is unset: Firefox's capture"
                " links aren't handed to Emacs"
            )
        ]
    missing = [
        path for path in (WSLG, POWERSHELL, REG_EXE) if not probe.executable(path)
    ]
    if missing:
        return [
            Note(
                f"no {', '.join(missing)}: for Firefox's capture links, run"
                " 'wsl --update' in Windows (wslg.exe), then ./bootstrap.py --links"
            )
        ]
    command = org_protocol_command(distro, runtime_dir)
    query = (REG_EXE, "query", HANDLER_KEY, "/ve")
    if probe.check(query) and command in probe.output(query):
        return []
    key = "'HKCU:\\Software\\Classes\\org-protocol'"
    script = "\n".join(
        (
            "$ErrorActionPreference = 'Stop'",
            f"$key = {key}",
            'New-Item -Path "$key\\shell\\open\\command" -Force | Out-Null',
            "Set-ItemProperty -Path $key -Name '(default)' -Value 'URL:Org Protocol'",
            "Set-ItemProperty -Path $key -Name 'URL Protocol' -Value ''",
            'Set-ItemProperty -Path "$key\\shell\\open\\command" -Name'
            f" '(default)' -Value {powershell_quote(command)}",
        )
    )
    encoded = base64.b64encode(script.encode("utf-16-le")).decode("ascii")
    return [
        Run(
            (POWERSHELL, "-NoProfile", "-NonInteractive", "-EncodedCommand", encoded),
            label=f"register Windows' org-protocol handler: {command}",
        )
    ]


def plan(system: System, probe: Probe) -> list[Action]:
    """Every link and merge for this SYSTEM, in order."""
    home = probe.home
    config = home / ".config"
    pi = home / ".pi/agent"
    claude = home / ".claude"
    codex = home / ".codex"
    actions: list[Action] = [
        Link("terminal/zshrc", home / ".zshrc"),
        Link("terminal/starship.toml", config / "starship.toml"),
        # The whole directory: Ghostty reads config.ghostty and the generated
        # theme next to it
        Link("terminal/ghostty", config / "ghostty"),
    ]
    if system.distro == "macos":
        # config.ghostty's os.ghostty is macOS's settings (README, "macOS")
        actions.append(
            Link(
                "terminal/ghostty/macos.ghostty",
                probe.repo / "terminal/ghostty/os.ghostty",
            )
        )
        # Firefox hands org-protocol links (its capture bookmarks) to the
        # system's handler: emacs-plus's Emacs Client.app, which the cask
        # installs and registers. Without it a bookmark does nothing.
        if not probe.under_root(EMACS_CLIENT_APP).is_dir():
            actions.append(
                Note(
                    f"no {EMACS_CLIENT_APP}: Firefox's capture bookmarks need it"
                    " (./bootstrap.py --base installs emacs-plus-app)"
                )
            )
    actions.append(Link("doom", config / "doom"))
    if system.linux:
        # The Linux desktop, the systemd services and the desktop's link
        # handler: macOS has none of them (README, "macOS")
        user_units = config / "systemd/user"
        actions += [
            # Hyprland session (picked at the login screen)
            Link("desktop/hypr", config / "hypr"),
            Link("desktop/waybar", config / "waybar"),
            Link("desktop/mako", config / "mako"),
            # KDE's colour schemes, one by one: the directory also holds
            # those added in System Settings
            *(
                Link(
                    f"desktop/kde/{scheme.name}",
                    home / ".local/share/color-schemes" / scheme.name,
                )
                for scheme in sorted((probe.repo / "desktop/kde").glob("*.colors"))
            ),
            # llama-server's presets and its service (enabled per machine,
            # docs/setup.org), and the embedding server for the notes' search
            Link("llama", config / "llama"),
            Link("llama/llama-server@.service", user_units / "llama-server@.service"),
            Link("llama/llama-embed.service", user_units / "llama-embed.service"),
            # The notes' backup (README, "Second brain"): its timer is
            # enabled once per machine
            Link("system/org-backup/org-backup.sh", home / ".local/bin/org-backup"),
            Link(
                "system/org-backup/org-backup.service",
                user_units / "org-backup.service",
            ),
            Link("system/org-backup/org-backup.timer", user_units / "org-backup.timer"),
            # org-protocol links (Firefox's capture bookmarks) go to the
            # Emacs daemon
            Link(
                "doom/org-protocol.desktop",
                home / ".local/share/applications/org-protocol.desktop",
            ),
        ]
        # The base set installs xdg-utils: on a fresh system, the second pass
        # after it does this
        actions.append(
            Run(
                (
                    "xdg-mime",
                    "default",
                    "org-protocol.desktop",
                    "x-scheme-handler/org-protocol",
                )
            )
            if probe.which("xdg-mime")
            else Note(
                "xdg-mime isn't installed yet: ./bootstrap.py --links after the"
                " base set, for org-protocol links"
            )
        )
        if system.wsl:
            actions += _windows_org_protocol(probe)
    # Firefox's preferences and the active palette's colours (README,
    # "Firefox"), in the profile it opens, which Firefox makes on its first
    # start. The colours are linked one by one: chrome/ may hold other files.
    profile = firefox.find(home, system)
    actions += (
        [
            Link("firefox/user.js", profile / "user.js"),
            Link("firefox/userChrome.css", profile / "chrome/userChrome.css"),
            Link("firefox/userContent.css", profile / "chrome/userContent.css"),
        ]
        if profile
        else [
            Note(
                "Firefox has no profile yet: start it once, then ./bootstrap.py --links"
            )
        ]
    )
    actions += [
        # pi: its launcher and guard, and in its own directory, which also
        # holds its logins, the provider, the extensions, the subagents and
        # their workflows, the keys (Shift+Tab: plan mode, as in Claude
        # Code) and the orchestrator's rules
        Link("agents/pi", config / "pi"),
        Link("agents/pi/models.json", pi / "models.json"),
        Link("agents/pi/extensions", pi / "extensions"),
        Link("agents/pi/agents", pi / "agents"),
        Link("agents/pi/prompts", pi / "prompts"),
        Link("agents/pi/keybindings.json", pi / "keybindings.json"),
        Link("agents/pi/APPEND_SYSTEM.md", pi / "APPEND_SYSTEM.md"),
        # Also holds each machine's default model and pi's own markers: what
        # every machine shares is merged over it. A key taken out of the
        # repo's stays in the local file until removed there.
        MergeJson("agents/pi/settings.json", pi / "settings.json"),
        # One set of coding rules for every agent, in each agent's own
        # directory, which also holds its logins and sessions: the file is
        # linked, not the directory. Claude Code reads CLAUDE.md, which
        # imports AGENTS.md.
        Link("agents/AGENTS.md", claude / "AGENTS.md"),
        Link("agents/CLAUDE.md", claude / "CLAUDE.md"),
        Link("agents/subagents", claude / "agents"),
        Link("agents/statusline.sh", claude / "statusline.sh"),
        # Claude Code writes to its settings too: its changes show up as a
        # diff to review. The repo is public: keys go in ~/.extra_config.
        Link("agents/claude-settings.json", claude / "settings.json"),
        # ~/.claude/hooks also holds rtk's files: the hooks are linked one by one
        Link("agents/hooks/secrets-guard.sh", claude / "hooks/secrets-guard.sh"),
        Link("agents/hooks/rtk-hook.sh", claude / "hooks/rtk-hook.sh"),
        Link("agents/hooks/push-guard.sh", claude / "hooks/push-guard.sh"),
        # README, "Helpers that report back"
        Link("agents/agent-helper", home / ".local/bin/agent-helper"),
        # Skills: Claude Code reads ~/.claude/skills, pi and Codex ~/.agents/skills
        Link("agents/skills/document-project", claude / "skills/document-project"),
        Link(
            "agents/skills/document-project", home / ".agents/skills/document-project"
        ),
        # Encrypted notes, for the local model only (README, "Secrets"): both
        # directories private first, since gpg warns about a ~/.gnupg others
        # can read
        PrivateDirs((home / ".gnupg", home / "org/secrets")),
        Link("system/gnupg/gpg-agent.conf", home / ".gnupg/gpg-agent.conf"),
    ]
    # A running agent rereads its cache times; without GnuPG (a fresh Mac,
    # before the base set) no agent runs either
    if probe.which("gpgconf"):
        actions.append(Run(("gpgconf", "--reload", "gpg-agent")))
    actions += [
        # Every app's colours from the active theme: they are gitignored, so
        # a new clone has none until this runs
        Run((str(probe.repo / "theme/build.py"), "--verbose")),
        Link("agents/AGENTS.md", pi / "AGENTS.md"),
        # Codex: the shared rules, its hooks, its approval rule for pushes
        # (Codex refuses an "ask" from a hook: there the push-guard only
        # refuses the pushes this rule can't see), the read-only profile agent-helper uses, and the settings every
        # machine shares, merged into the config.toml Codex writes to as well
        Link("agents/AGENTS.md", codex / "AGENTS.md"),
        Link("agents/codex/rules/push.rules", codex / "rules/push.rules"),
        Link("agents/codex/hooks.json", codex / "hooks.json"),
        Link("agents/hooks/secrets-guard.sh", codex / "hooks/secrets-guard.sh"),
        Link("agents/hooks/push-guard.sh", codex / "hooks/push-guard.sh"),
        Link("agents/hooks/codex-status.sh", codex / "hooks/codex-status.sh"),
        Link("agents/codex/read-only.config.toml", codex / "read-only.config.toml"),
        MergeToml("agents/codex/config.toml", codex / "config.toml", str(home)),
        *(
            [MergeToml("agents/codex/wsl.toml", codex / "config.toml", str(home))]
            if system.wsl
            else []
        ),
        *_codex_sites(probe),
        # Codex's sandbox guards ~/.aws itself when it runs in ~; its deny
        # rule on a missing one asks for a file in the same place, and the
        # sandbox won't start. An empty folder keeps both happy.
        PrivateDirs((home / ".aws",)),
        # The agents' notes on the task in progress (agents/AGENTS.md,
        # "Handoff"): for this machine only, in any project
        IgnoreLine("HANDOFF.md", _ignore_file(probe)),
    ]
    return actions


def _codex_sites(probe: Probe) -> list[Action]:
    """What to run when /etc/codex lacks the repo's list of sites: linking
    doesn't use sudo, and without the list Codex's commands reach none."""
    src = probe.repo / "agents/codex/requirements.toml"
    found = probe.under_root("/etc/codex/requirements.toml")
    if found.exists() and found.read_text() == src.read_text():
        return []
    return [
        Note(
            "Codex's commands need their list of sites in /etc/codex: sudo mkdir -p"
            f" /etc/codex && sudo install -m 644 {shlex.quote(str(src))} /etc/codex/"
        )
    ]


def _ignore_file(probe: Probe) -> Path:
    """The ignore file git reads in every project: the one core.excludesfile
    names or, without one, git's default."""
    named = ("git", "config", "--global", "--type=path", "core.excludesfile")
    if probe.check(named):
        return Path(probe.output(named).rstrip("\n"))
    return probe.home / ".config/git/ignore"


def _ignore_line(action: IgnoreLine) -> None:
    dest = action.dest
    text = dest.read_text() if dest.exists() else ""
    if action.line in text.splitlines():
        return
    dest.parent.mkdir(parents=True, exist_ok=True)
    start = "" if text == "" or text.endswith("\n") else "\n"
    with dest.open("a", encoding="utf-8") as out:
        out.write(f"{start}{action.line}\n")


def _link(repo: Path, action: Link) -> None:
    dest = action.dest
    if dest.exists() and not dest.is_symlink():
        raise LinkError(f"{dest} exists and is not a symlink; move it away and re-run")
    dest.parent.mkdir(parents=True, exist_ok=True)
    if dest.is_symlink():
        dest.unlink()
    dest.symlink_to(repo / action.src)


def _write_keeping_mode(dest: Path, text: str) -> None:
    mode = dest.stat().st_mode & 0o7777
    fd, tmp = tempfile.mkstemp(dir=dest.parent, prefix=dest.name + ".")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as out:
            out.write(text)
        os.chmod(tmp, mode)
        os.replace(tmp, dest)
    except BaseException:
        Path(tmp).unlink(missing_ok=True)
        raise


def _merge_json(repo: Path, action: MergeJson) -> None:
    src, dest = repo / action.src, action.dest
    if not dest.exists():
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(src, dest)
        dest.chmod(0o644)
        return
    merged = merge(json.loads(dest.read_text()), json.loads(src.read_text()))
    _write_keeping_mode(dest, json.dumps(merged, indent=2, ensure_ascii=False) + "\n")


Execute = Callable[[Sequence[str]], None]


def _execute(argv: Sequence[str]) -> None:
    subprocess.run(argv, check=True)


def apply(
    actions: list[Action],
    repo: Path,
    say: Callable[[str], None] = print,
    execute: Execute = _execute,
) -> None:
    """Carry out ACTIONS, saying each; the first that fails stops the rest."""
    for action in actions:
        match action:
            case Link():
                _link(repo, action)
            case MergeJson():
                _merge_json(repo, action)
            case MergeToml():
                merge_file(repo / action.src, action.dest, action.home)
            case PrivateDirs():
                for path in action.paths:
                    path.mkdir(parents=True, exist_ok=True)
                    path.chmod(0o700)
            case IgnoreLine():
                _ignore_line(action)
            case Run():
                execute(action.argv)
            case Note():
                pass
        say(str(action))
