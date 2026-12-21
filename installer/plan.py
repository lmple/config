"""The work a selection of steps does, and running it: the links
(installer/links.py), then each step that installs (installer/base.py,
installer/extras.py), then the links again."""

from __future__ import annotations

import subprocess
import sys
from collections.abc import Callable, Iterable
from dataclasses import dataclass, replace

from installer import base, commands, extras, firefox, links, steps
from installer.steps import Probe
from installer.system import System


@dataclass(frozen=True)
class LinkConfigs:
    """Planned when it runs: its second pass sees what the packages installed."""

    system: System
    probe: Probe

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

# The steps that install, in the order they run: later ones need earlier
# ones (npm needs Node from the base set, Doom needs the links)
INSTALLERS: dict[str, Planner] = {
    "base": base.plan,
    "heavy": extras.heavy,
    "firewall": extras.firewall,
    "clamav": extras.clamav,
    "llama": extras.llama,
    "hyprland": extras.hyprland,
    "greeter": extras.greeter,
    "doom": extras.doom,
}


@dataclass(frozen=True)
class Install:
    """A step that installs, planned when it runs, so it sees what the steps
    before it did."""

    step: str
    system: System
    probe: Probe
    # The links step runs before this one
    after_links: bool = False

    def __str__(self) -> str:
        return f"install: {steps.BY_NAME[self.step].label}"

    def execute(self, dry_run: bool) -> int:
        try:
            probe = replace(self.probe, links_planned=dry_run and self.after_links)
            actions = INSTALLERS[self.step](self.system, probe)
            commands.apply(actions, dry_run)
        except commands.PlanError as err:
            print(f"error: {err}", file=sys.stderr)
            return 1
        except commands.CommandFailed as err:
            print(f"error: {err}", file=sys.stderr)
            return err.code
        return 0


Item = LinkConfigs | Install


def plan(selected: Iterable[str], system: System, probe: Probe) -> list[Item]:
    chosen = set(selected)
    items: list[Item] = []
    if "links" in chosen:
        items.append(LinkConfigs(system, probe))
    items += [
        Install(name, system, probe, after_links="links" in chosen)
        for name in INSTALLERS
        if name in chosen
    ]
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
        else:
            say(f"\n==> {item}")
            # Before the commands' output, which doesn't go through this buffer
            sys.stdout.flush()
            code = item.execute(dry_run)
            results.append(f"{'ok' if code == 0 else f'FAIL ({code})'}  {item}")
    say("\n" + "\n".join(results))
    return code
