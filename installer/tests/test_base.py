"""The base set's plan per system, on a made-up machine."""

from __future__ import annotations

import json
from collections.abc import Sequence
from pathlib import Path

import pytest

from installer import base
from installer.commands import Action, Cmd, PlanError, Section, Sh, UsePath, Warn
from installer.steps import Probe
from installer.system import System

REPO = Path(__file__).resolve().parents[2]
ARCH = System("arch", False)
UBUNTU = System("ubuntu", False)
DEBIAN = System("debian", False)
MAC = System("macos", False)
WSL = System("ubuntu", True)


def machine(
    root: Path,
    tools: Sequence[str] = (),
    succeeds: Sequence[tuple[str, ...]] = (),
    shell: str = "/bin/bash",
) -> Probe:
    """A machine under ROOT: an empty home, TOOLS on its PATH, and the
    commands in SUCCEEDS the only ones that succeed."""
    bin_dir = root / "usr/bin"
    bin_dir.mkdir(parents=True, exist_ok=True)
    for tool in tools:
        (bin_dir / tool).touch(mode=0o755)
    home = Path("/home/me")
    (root / "home/me").mkdir(parents=True, exist_ok=True)
    return Probe(
        repo=REPO,
        home=home,
        root=root,
        path=("/usr/bin",),
        env={"SHELL": shell},
        check=lambda argv: tuple(argv) in succeeds,
        output=lambda argv: "",
    )


def text(actions: list[Action]) -> str:
    return "\n".join(str(a) for a in actions)


def sections(actions: list[Action]) -> list[str]:
    return [a.title for a in actions if isinstance(a, Section)]


def test_the_order_on_arch(tmp_path: Path) -> None:
    assert sections(base.plan(ARCH, machine(tmp_path))) == [
        "Arch packages",
        "oh-my-zsh",
        "NVM and Node",
        "Coding agents",
        "Codex's sites",
        "npm global packages",
        "pipx tools",
        "uv",
        "zoetrope",
        "Lean",
        "SDKMAN",
        "Firefox policies",
    ]


def test_a_fresh_arch_gets_every_installer(tmp_path: Path) -> None:
    plan = text(base.plan(ARCH, machine(tmp_path)))
    for wanted in (
        "pacman -S --needed emacs-wayland",
        "ohmyzsh",
        "chsh",
        "nvm-sh/nvm",
        "claude.ai/install.sh",
        "rtk-ai",
        "codex/install.sh",
        "pi.dev/install.sh",
        "mcp add emacs --scope user",
        "astral.sh/uv",
        "cargo install zoetrope --version",
        "elan-init.sh",
        "mcp add lean-lsp",
        "get.sdkman.io",
        "sudo install -m 644",
    ):
        assert wanted in plan, wanted
    # Arch packages them
    assert "npm install -g bash-language-server" not in plan


def test_what_is_there_is_skipped(tmp_path: Path) -> None:
    home = tmp_path / "home/me"
    for directory in (
        ".oh-my-zsh/custom/plugins/zsh-autosuggestions",
        ".oh-my-zsh/custom/plugins/zsh-syntax-highlighting",
        ".nvm",
        ".elan",
        ".sdkman",
        ".pi/agent/bin",
        ".local/bin",
        ".cargo/bin",
    ):
        (home / directory).mkdir(parents=True)
    for tool in (
        ".local/bin/claude",
        ".local/bin/rtk",
        ".local/bin/codex",
        ".local/bin/uv",
        ".cargo/bin/zoe",
        ".pi/agent/bin/pi",
    ):
        (home / tool).touch(mode=0o755)
    policies = tmp_path / "etc/firefox/policies/policies.json"
    policies.parent.mkdir(parents=True)
    policies.write_bytes((REPO / "firefox/policies.json").read_bytes())
    sites = tmp_path / "etc/codex/requirements.toml"
    sites.parent.mkdir(parents=True)
    sites.write_bytes((REPO / "agents/codex/requirements.toml").read_bytes())
    claude = "/home/me/.local/bin/claude"
    probe = machine(
        tmp_path,
        succeeds=[
            ("pacman", "-T", "emacs"),
            (claude, "mcp", "get", "emacs"),
            (claude, "mcp", "get", "lean-lsp"),
        ],
        shell="/usr/bin/zsh",
    )
    actions = base.plan(ARCH, probe)
    assert not [a for a in actions if isinstance(a, Sh) and "curl" in a.script]
    plan = text(actions)
    for unwanted in (
        "emacs-wayland",
        "git clone",
        "chsh",
        "claude mcp add",
        "cargo install",
        "install -m",
    ):
        assert unwanted not in plan, unwanted
    assert "/etc/firefox/policies/policies.json already set" in sections(actions)
    assert "/etc/codex/requirements.toml already set" in sections(actions)
    # Updated every time: they do nothing when current
    assert "nvm install --lts" in plan
    assert "pi-web-access@0.48.0" in plan


def test_debian_and_ubuntu(tmp_path: Path) -> None:
    debian = text(base.plan(DEBIAN, machine(tmp_path)))
    ubuntu = text(base.plan(UBUNTU, machine(tmp_path)))
    assert "apt install firefox-esr" in debian
    assert "apt install firefox\n" in ubuntu + "\n"
    for plan in (debian, ubuntu):
        assert "pacman" not in plan
        assert "fdfind" in plan
        assert "nerd-fonts/releases/latest/download/JetBrainsMono.tar.xz" in plan
        assert "npm install -g bash-language-server" in plan


def test_nerd_fonts_once(tmp_path: Path) -> None:
    fonts = tmp_path / "home/me/.local/share/fonts"
    (fonts / "JetBrainsMonoNerd").mkdir(parents=True)
    (fonts / "NerdFontsSymbolsOnly").mkdir()
    assert "nerd-fonts" not in text(base.plan(UBUNTU, machine(tmp_path)))


def test_ghostty_by_hand_on_debian(tmp_path: Path) -> None:
    warnings = [a for a in base.plan(DEBIAN, machine(tmp_path)) if isinstance(a, Warn)]
    assert any("Ghostty" in w.text for w in warnings)


def test_a_mac(tmp_path: Path) -> None:
    actions = base.plan(MAC, machine(tmp_path))
    plan = text(actions)
    assert "Homebrew/install" in plan
    assert "apt" not in plan and "pacman" not in plan
    # Before the first brew command, so a brew installed this run is found
    use_path = next(i for i, a in enumerate(actions) if isinstance(a, UsePath))
    first_brew = next(
        i for i, a in enumerate(actions) if isinstance(a, Cmd) and a.argv[0] == "brew"
    )
    assert use_path < first_brew
    assert "sh.rustup.rs" in plan
    assert "/home/me/.cargo/bin/rustup default stable" in plan
    # No setsid on macOS
    assert "os.setsid()" in plan
    # Inside the app, which needs no sudo
    assert (
        "+ install -m 644 "
        f"{REPO}/firefox/policies.json "
        "/Applications/Firefox.app/Contents/Resources/distribution/policies.json"
    ) in plan
    # Only for Codex's sites
    sudo = [line for line in plan.splitlines() if "sudo" in line]
    assert len(sudo) == 2 and all("/etc/codex" in line for line in sudo)


def test_a_mac_with_homebrew(tmp_path: Path) -> None:
    brew = tmp_path / "opt/homebrew/bin/brew"
    brew.parent.mkdir(parents=True)
    brew.touch(mode=0o755)
    assert "Homebrew/install" not in text(base.plan(MAC, machine(tmp_path)))


def test_setsid_where_there_is_one(tmp_path: Path) -> None:
    plan = text(base.plan(ARCH, machine(tmp_path, tools=["setsid"])))
    assert "| setsid -w sh" in plan
    assert "os.setsid()" not in plan


def test_policies_with_other_settings_stop_the_plan(tmp_path: Path) -> None:
    policies = tmp_path / "etc/firefox/policies/policies.json"
    policies.parent.mkdir(parents=True)
    policies.write_text('{"policies": {"theirs": true}}\n')
    with pytest.raises(PlanError, match="has other settings") as stopped:
        base.plan(ARCH, machine(tmp_path))
    assert '-{"policies": {"theirs": true}}' in str(stopped.value)


def wsl_machine(root: Path, distro_tools: Sequence[str] = ()) -> Probe:
    cmd = root / base.CMD_EXE.lstrip("/")
    cmd.parent.mkdir(parents=True)
    cmd.touch(mode=0o755)
    probe = machine(root, distro_tools)
    answers = {
        (base.CMD_EXE, "/c", "echo %UserProfile%"): "C:\\Users\\me\r\n",
        ("wslpath", "C:\\Users\\me"): "/mnt/c/Users/me\n",
    }
    return Probe(
        repo=probe.repo,
        home=probe.home,
        root=probe.root,
        path=probe.path,
        env=probe.env,
        check=probe.check,
        output=lambda argv: answers[tuple(argv)],
    )


def test_wsl_instead_of_firefox(tmp_path: Path) -> None:
    actions = base.plan(WSL, wsl_machine(tmp_path))
    assert sections(actions)[-1] == "WSL"
    plan = text(actions)
    assert "Firefox policies" not in plan
    assert "apt install wslu" in plan
    assert f"sudo install -m 644 {REPO}/system/wsl/wsl.conf /etc/wsl.conf" in plan
    assert (
        f"+ install -m 644 {REPO}/system/wsl/wslconfig /mnt/c/Users/me/.wslconfig"
        in plan
    )


def test_wsl_on_arch_needs_no_wslu(tmp_path: Path) -> None:
    plan = text(base.plan(System("arch", True), wsl_machine(tmp_path)))
    assert "wslu" not in plan


def test_wsl_without_windows(tmp_path: Path) -> None:
    with pytest.raises(PlanError, match="is this WSL"):
        base.plan(WSL, machine(tmp_path))


@pytest.mark.parametrize("system", [ARCH, UBUNTU, DEBIAN], ids=lambda s: s.distro)
def test_claude_s_sandbox_has_its_programs(system: System, tmp_path: Path) -> None:
    """Without them Claude Code doesn't start, and pi runs no command."""
    plan = text(base.plan(system, machine(tmp_path)))
    assert "bubblewrap socat" in plan


def test_pi_s_sandbox_is_installed_from_its_lockfile(tmp_path: Path) -> None:
    """Exactly the versions reviewed, and none of their install scripts."""
    folder = REPO / "agents/pi/extensions/sandbox"
    plan = text(base.plan(ARCH, machine(tmp_path)))
    assert f"npm ci --ignore-scripts --prefix {folder}" in plan
    wanted = json.loads((folder / "package.json").read_text())["dependencies"]
    lock = json.loads((folder / "package-lock.json").read_text())["packages"]
    for name, version in wanted.items():
        assert lock[f"node_modules/{name}"]["version"] == version
    assert all("integrity" in p for path, p in lock.items() if path)
