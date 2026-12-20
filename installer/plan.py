"""The work a selection of steps does, and running it.

The links (installer/links.py), the base set (installer/base.py) and the
extras in installer/extras.py are done here; the other steps still come
from deps.sh, until they move into installer/ too."""

from __future__ import annotations

import subprocess
import sys
from collections.abc import Callable, Iterable
from dataclasses import dataclass
from pathlib import Path

from installer import base, commands, extras, firefox, links, steps
from installer.steps import Probe
from installer.system import System

# deps.sh's options, in the order it runs them, after the base set
DEPS_EXTRAS = ("doom",)


@dataclass(frozen=True)
class Command:
    argv: tuple[str, ...]
    cwd: Path
    # deps.sh prints its commands in a dry run
    in_dry_run: bool = True

    def __str__(self) -> str:
        return " ".join(self.argv)

    def execute(self, dry_run: bool) -> int:
        return subprocess.run(self.argv, cwd=self.cwd, check=False).returncode


@dataclass(frozen=True)
class LinkConfigs:
    """Planned when it runs: its second pass sees what the packages installed."""

    system: System
    probe: Probe
    in_dry_run: bool = True

    def __str__(self) -> str:
        return "link the configs"

    def execute(self, dry_run: bool) -> int:
        try:
            actions = links.plan(self.system, self.probe)
            if dry_run:
                print("\n".join(f"would {action}" for action in actions))
            else:
                links.apply(actions, self.probe.repo)
        except (links.LinkError, firefox.FirefoxError) as err:
            print(f"error: {err}", file=sys.stderr)
            return 1
        except subprocess.CalledProcessError as err:
            print(
                f"error: {' '.join(err.cmd)} failed ({err.returncode})", file=sys.stderr
            )
            return 1
        return 0


Planner = Callable[[System, Probe], list[commands.Action]]

# The steps installer/ does itself, in the order they run, all before
# deps.sh's: base.py's first, then extras.py's in deps.sh's order
PORTED: dict[str, Planner] = {
    "base": base.plan,
    "heavy": extras.heavy,
    "firewall": extras.firewall,
    "clamav": extras.clamav,
    "llama": extras.llama,
    "hyprland": extras.hyprland,
    "greeter": extras.greeter,
}


@dataclass(frozen=True)
class Install:
    """A step installer/ does itself, planned when it runs, so it sees what
    the steps before it did."""

    step: str
    system: System
    probe: Probe
    in_dry_run: bool = True

    def __str__(self) -> str:
        return f"install: {steps.BY_NAME[self.step].label}"

    def execute(self, dry_run: bool) -> int:
        try:
            actions = PORTED[self.step](self.system, self.probe)
            commands.apply(actions, dry_run)
        except commands.PlanError as err:
            print(f"error: {err}", file=sys.stderr)
            return 1
        except commands.CommandFailed as err:
            print(f"error: {err}", file=sys.stderr)
            return err.code
        return 0


Item = LinkConfigs | Install | Command


def plan(
    selected: Iterable[str], system: System, probe: Probe, dry_run: bool = False
) -> list[Item]:
    chosen = set(selected)
    flags = [f"--{name}" for name in DEPS_EXTRAS if name in chosen]
    items: list[Item] = []
    if "links" in chosen:
        items.append(LinkConfigs(system, probe))
    items += [Install(name, system, probe) for name in PORTED if name in chosen]
    if flags:
        argv = ["./deps.sh", *flags]
        if dry_run:
            argv.append("--dry-run")
        items.append(Command(tuple(argv), probe.repo))
    # The second pass does what needed the base set's tools (README, "Setup")
    if "links" in chosen and len(items) > 1:
        items.append(LinkConfigs(system, probe))
    return items


def run(
    items: list[Item],
    dry_run: bool = False,
    say: Callable[[str], None] = print,
) -> int:
    """Run ITEMS, stopping at the first that fails; then a line for each.
    Returns the failed one's exit code, or 0."""
    results: list[str] = []
    code = 0
    for item in items:
        if code:
            results.append(f"skipped  {item}")
        elif dry_run and not item.in_dry_run:
            results.append(f"would run  {item}")
        else:
            say(f"\n==> {item}")
            # Before deps.sh's output, which doesn't go through this buffer
            sys.stdout.flush()
            code = item.execute(dry_run)
            results.append(f"{'ok' if code == 0 else f'FAIL ({code})'}  {item}")
    say("\n" + "\n".join(results))
    return code
