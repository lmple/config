"""The commands a selection of steps runs, and running them.

Stage 1 of the move to one program: install.sh and deps.sh still do the
work, so the plan is their command lines."""

from __future__ import annotations

import subprocess
from collections.abc import Callable, Iterable, Sequence
from dataclasses import dataclass
from pathlib import Path

# deps.sh's options, in the order it runs them
DEPS_EXTRAS = ("heavy", "firewall", "clamav", "llama", "hyprland", "greeter", "doom")


@dataclass(frozen=True)
class Command:
    argv: tuple[str, ...]
    # Whether it runs in a dry run: deps.sh prints its commands then, but
    # install.sh has no dry run of its own
    in_dry_run: bool = False

    def __str__(self) -> str:
        return " ".join(self.argv)


def plan(selected: Iterable[str], dry_run: bool = False) -> list[Command]:
    chosen = set(selected)
    flags = [f"--{name}" for name in DEPS_EXTRAS if name in chosen]
    deps = "base" in chosen or bool(flags)
    commands = []
    if "links" in chosen:
        commands.append(Command(("./install.sh",)))
    if deps:
        argv = ["./deps.sh"]
        if "base" not in chosen:
            argv.append("--skip-base")
        argv += flags
        if dry_run:
            argv.append("--dry-run")
        commands.append(Command(tuple(argv), in_dry_run=True))
    # Its second run does what needed deps.sh's tools (README, "Setup")
    if "links" in chosen and deps:
        commands.append(Command(("./install.sh",)))
    return commands


Execute = Callable[[Sequence[str], Path], int]


def _execute(argv: Sequence[str], cwd: Path) -> int:
    return subprocess.run(argv, cwd=cwd, check=False).returncode


def run(
    commands: list[Command],
    repo: Path,
    dry_run: bool = False,
    execute: Execute = _execute,
    say: Callable[[str], None] = print,
) -> int:
    """Run COMMANDS in REPO, stopping at the first that fails; then a line per
    command. Returns the failed command's exit code, or 0."""
    results: list[str] = []
    code = 0
    for command in commands:
        if code:
            results.append(f"skipped  {command}")
        elif dry_run and not command.in_dry_run:
            results.append(f"would run  {command}")
        else:
            say(f"\n==> {command}")
            code = execute(command.argv, repo)
            results.append(f"{'ok' if code == 0 else f'FAIL ({code})'}  {command}")
    say("\n" + "\n".join(results))
    return code
