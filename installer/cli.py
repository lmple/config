"""./bootstrap.py's command line: the menu, or flags."""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

from installer import menu, plan, steps, system


def _parser(offered: tuple[steps.Step, ...]) -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="./bootstrap.py",
        description="Set up this machine. Without steps, a menu picks them.",
    )
    for step in steps.STEPS:
        note = "" if step in offered else f" (not here: {step.where})"
        parser.add_argument(
            f"--{step.name}", action="store_true", help=step.about + note
        )
    parser.add_argument("--list", action="store_true", help="what this system offers")
    parser.add_argument("--dry-run", action="store_true", help="print the commands")
    return parser


def _list(offered: tuple[steps.Step, ...], done: frozenset[str]) -> str:
    return "\n".join(
        f"{step.name:<9} {'installed' if step.name in done else '-':<10} {step.about}"
        for step in offered
    )


def _confirm(commands: list[plan.LinkConfigs | plan.Command]) -> bool:
    print("It will run:\n")
    print("\n".join(f"  {command}" for command in commands))
    return input("\nEnter runs them, q quits: ").strip().lower() != "q"


def main(argv: list[str], repo: str) -> int:
    try:
        here = system.here()
    except system.UnsupportedSystem as err:
        print(f"bootstrap.py: {err}", file=sys.stderr)
        return 1
    offered = steps.offered(here)
    args = _parser(offered).parse_args(argv)
    probe = steps.real_probe(Path(repo))
    done = steps.installed(offered, probe)
    if args.list:
        print(_list(offered, done))
        return 0
    asked = [step for step in steps.STEPS if getattr(args, step.name)]
    if asked:
        refused = [step for step in asked if step not in offered]
        if refused:
            for step in refused:
                print(
                    f"bootstrap.py: --{step.name} is for {step.where}", file=sys.stderr
                )
            return 2
        selected = frozenset(step.name for step in asked)
    else:
        if not sys.stdin.isatty():
            print(
                "bootstrap.py: no terminal for the menu: name the steps (--help)",
                file=sys.stderr,
            )
            return 2
        picked = menu.choose(menu.Menu(offered, done, steps.usual(offered, done)))
        if picked is None:
            return 0
        selected = picked
    commands = plan.plan(selected, here, probe, args.dry_run)
    if not commands:
        print("Nothing ticked: nothing to do.")
        return 0
    if not asked and not _confirm(commands):
        return 0
    return plan.run(commands, args.dry_run)
