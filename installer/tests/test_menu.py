from __future__ import annotations

from installer import steps
from installer.menu import Menu, lines, press
from installer.system import System

OFFERED = steps.offered(System("macos", wsl=False))


def menu() -> Menu:
    return Menu(OFFERED, frozenset({"base"}), frozenset({"links", "doom"}))


def test_moving_stays_in_the_list() -> None:
    assert press(menu(), "KEY_UP").cursor == 0
    last = len(OFFERED) - 1
    moved = menu()
    for _ in range(10):
        moved = press(moved, "j")
    assert moved.cursor == last
    assert press(moved, "k").cursor == last - 1


def test_space_ticks_and_unticks() -> None:
    ticked = press(menu(), " ")
    assert "links" not in ticked.ticked
    assert "links" in press(ticked, " ").ticked


def test_enter_goes_on_and_q_quits() -> None:
    assert press(menu(), "\n").finished
    assert not press(menu(), "\n").quit
    assert press(menu(), "q").quit


def test_the_lines() -> None:
    shown = lines(menu())
    assert shown[0].startswith("> [x] Configs ")
    assert shown[1].startswith("  [ ] Base set ")
    assert shown[1].endswith("(installed)")
    assert shown[2].startswith("  [x] Doom Emacs")
