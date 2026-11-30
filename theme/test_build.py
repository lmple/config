"""Tests for theme/build.py: palette checks, contrast, blocks and --check."""

from __future__ import annotations

from pathlib import Path

import pytest

import build

PALETTE = (build.THEME_DIR / "palette.toml").read_text()


def palette(text: str = PALETTE) -> build.Palette:
    return build.parse_palette(text)


# ─── Contrast ────────────────────────────────────────────────────────────────


@pytest.mark.parametrize(
    ("a", "b", "ratio"),
    [
        ("#000000", "#ffffff", 21.0),
        ("#ffffff", "#ffffff", 1.0),
        # WebAIM's checker gives 4.54:1 for #767676 on white
        ("#767676", "#ffffff", 4.54),
    ],
)
def test_contrast_ratio_matches_wcag(a: str, b: str, ratio: float) -> None:
    assert build.contrast_ratio(a, b) == pytest.approx(ratio, abs=0.01)
    assert build.contrast_ratio(b, a) == pytest.approx(ratio, abs=0.01)


def test_the_committed_palette_meets_its_targets() -> None:
    assert build.contrast_misses(palette()) == []


def test_a_colour_below_its_target_is_named() -> None:
    dim = PALETTE.replace('comment = "#858b93"', 'comment = "#30353b"')
    misses = build.contrast_misses(palette(dim))
    assert len(misses) == 1
    assert misses[0].startswith("comment #30353b is")


# ─── Palette and accent parsing ──────────────────────────────────────────────


def test_a_missing_colour_fails() -> None:
    with pytest.raises(build.ThemeError, match=r"\[hue\].*missing magenta"):
        palette(PALETTE.replace('magenta = "#c374d5"\n', "", 1))


def test_a_malformed_colour_fails() -> None:
    with pytest.raises(build.ThemeError, match="isn't a #rrggbb colour"):
        palette(PALETTE.replace('fg = "#dce0e5"', 'fg = "#dce0e"'))


def test_a_syntax_role_must_name_a_hue() -> None:
    with pytest.raises(build.ThemeError, match="isn't one of"):
        palette(PALETTE.replace('keyword = "magenta"', 'keyword = "purple"'))


def test_accent_is_the_one_uncommented_line() -> None:
    assert build.parse_accent("# a comment\n\ncyan\n") == "cyan"


@pytest.mark.parametrize("text", ["", "red\nblue\n", "mauve\n"])
def test_a_bad_accent_fails(text: str) -> None:
    with pytest.raises(build.ThemeError):
        build.parse_accent(text)


# ─── Blocks ──────────────────────────────────────────────────────────────────

FILE = """before
    # BEGIN ember:colours (generated)
    old line
    # END ember:colours
after
"""


def test_a_block_is_replaced_with_its_indentation_and_the_rest_kept() -> None:
    out = build.replace_blocks(FILE, {"colours": "a=1\nb=2"}, "f")
    assert out == (
        "before\n"
        "    # BEGIN ember:colours (generated)\n"
        "    a=1\n"
        "    b=2\n"
        "    # END ember:colours\n"
        "after\n"
    )


def test_replacing_twice_gives_the_same_file() -> None:
    once = build.replace_blocks(FILE, {"colours": "a=1"}, "f")
    assert build.replace_blocks(once, {"colours": "a=1"}, "f") == once


def test_a_missing_block_fails() -> None:
    with pytest.raises(build.ThemeError, match="found 0"):
        build.replace_blocks("no markers\n", {"colours": "a=1"}, "f")


def test_a_duplicated_block_fails() -> None:
    with pytest.raises(build.ThemeError, match="found 2"):
        build.replace_blocks(FILE + FILE, {"colours": "a=1"}, "f")


def test_an_unknown_block_fails() -> None:
    with pytest.raises(build.ThemeError, match="unknown block"):
        build.replace_blocks(FILE, {}, "f")


# ─── Outputs ─────────────────────────────────────────────────────────────────


def theme() -> build.Theme:
    return build.Theme(palette(), "orange")


def test_the_terminal_has_16_colours() -> None:
    t16 = theme().terminal16()
    assert len(t16) == 16
    assert t16["red"] == "#eb6459"
    assert t16["bright_black"] == "#676c73"


def test_the_accent_reaches_the_apps() -> None:
    t = theme()
    assert "@define-color accent #eb883b;" in build.waybar(t)
    assert '"rgba(eb883bff)"' in build.hyprland(t)
    assert "background 235 136 59" in build.zellij(t)


def test_check_spots_a_stale_file(tmp_path: Path) -> None:
    fresh, old = tmp_path / "fresh", tmp_path / "old"
    fresh.write_text("same")
    old.write_text("before")
    missing = tmp_path / "missing"
    outputs = {fresh: "same", old: "after", missing: "new"}
    assert build.stale(outputs) == [old, missing]


def test_the_committed_outputs_are_up_to_date() -> None:
    accent = build.parse_accent((build.THEME_DIR / "accent").read_text())
    outputs = build.render(build.Theme(build.load_palette(), accent))
    assert build.stale(outputs) == []
