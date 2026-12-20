"""The menu: a checkbox list of the steps this system offers. Its state and
keys are plain functions; curses only draws them."""

from __future__ import annotations

import curses
from dataclasses import dataclass, replace

from installer.steps import Step

UP = ("KEY_UP", "k")
DOWN = ("KEY_DOWN", "j")
TOGGLE = (" ",)
DONE = ("\n", "KEY_ENTER")
QUIT = ("q", "\x1b")


@dataclass(frozen=True)
class Menu:
    steps: tuple[Step, ...]
    done: frozenset[str]
    ticked: frozenset[str]
    cursor: int = 0
    # Set by Enter or q
    finished: bool = False
    quit: bool = False


def press(menu: Menu, key: str) -> Menu:
    """MENU after KEY."""
    if key in UP:
        return replace(menu, cursor=max(menu.cursor - 1, 0))
    if key in DOWN:
        return replace(menu, cursor=min(menu.cursor + 1, len(menu.steps) - 1))
    if key in TOGGLE:
        name = menu.steps[menu.cursor].name
        return replace(menu, ticked=menu.ticked ^ {name})
    if key in DONE:
        return replace(menu, finished=True)
    if key in QUIT:
        return replace(menu, finished=True, quit=True)
    return menu


HELP = "↑↓ move   Space tick   Enter go on   q quit"


def lines(menu: Menu) -> list[str]:
    width = max(len(step.label) for step in menu.steps)
    return [
        f"{'>' if i == menu.cursor else ' '} "
        f"[{'x' if step.name in menu.ticked else ' '}] "
        f"{step.label:<{width}}  {step.about}"
        f"{'  (installed)' if step.name in menu.done else ''}"
        for i, step in enumerate(menu.steps)
    ]


def _draw(screen: curses.window, menu: Menu) -> None:
    screen.erase()
    height, width = screen.getmaxyx()
    screen.addnstr(
        0, 0, "Set up this machine: tick what to run", width - 1, curses.A_BOLD
    )
    for row, text in enumerate(lines(menu), start=2):
        if row >= height - 2:
            break
        attr = curses.A_REVERSE if row - 2 == menu.cursor else curses.A_NORMAL
        screen.addnstr(row, 0, text, width - 1, attr)
    screen.addnstr(
        min(len(menu.steps) + 3, height - 1), 0, HELP, width - 1, curses.A_DIM
    )
    screen.refresh()


def _loop(screen: curses.window, menu: Menu) -> Menu:
    curses.curs_set(0)
    while not menu.finished:
        _draw(screen, menu)
        menu = press(menu, screen.getkey())
    return menu


def choose(menu: Menu) -> frozenset[str] | None:
    """The ticked steps once Enter is pressed, or None for q."""
    final = curses.wrapper(_loop, menu)
    return None if final.quit else final.ticked
