"""Tests for theme/build.py: palettes, contrast, the active theme, blocks and --check."""

from __future__ import annotations

import configparser
import re
from collections.abc import Callable
from pathlib import Path

import pytest

import build

# A palette of the tests' own, so changing a real one can't break them
PALETTE = """\
description = "Near-black with slightly cool greys and clear colour"
accent = "red"

[neutral]
bg = "#0c0f12"
bg_alt = "#121519"
surface = "#1d2126"
border = "#2c3136"
fg_dim = "#676c73"
comment = "#858b93"
fg = "#dce0e5"

[hue]
red = "#eb6459"
orange = "#eb883b"
yellow = "#e6b731"
green = "#61bd67"
cyan = "#3ebfc6"
blue = "#5fa1f3"
magenta = "#c374d5"

[bright]
red = "#ff8579"
orange = "#faa365"
yellow = "#f4cc64"
green = "#81d584"
cyan = "#5ddae0"
blue = "#82baff"
magenta = "#d892e8"

[syntax]
keyword = "magenta"
string = "green"
function = "blue"
constant = "orange"
type = "cyan"

[contrast]
fg = 12.0
comment = 5.0
fg_dim = 3.0
hue = 4.5
"""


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


@pytest.mark.parametrize("name", build.palette_names())
def test_every_committed_palette_meets_its_targets(name: str) -> None:
    build.load_palette(build.PALETTES_DIR / f"{name}.toml")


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


def test_a_syntax_role_can_be_bright_or_its_own_hex() -> None:
    text = PALETTE.replace('keyword = "magenta"', 'keyword = "bright.magenta"')
    text = text.replace('string = "green"', 'string = "#dfceb8"')
    p = palette(text)
    assert p.syntax_hex("keyword") == p.bright["magenta"]
    assert p.syntax_hex("string") == "#dfceb8"


def test_a_syntax_hex_is_contrast_checked() -> None:
    misses = build.contrast_misses(
        palette(PALETTE.replace('string = "green"', 'string = "#202020"'))
    )
    assert [m.split(" ")[0] for m in misses] == ["syntax.string"]


def test_the_accent_must_name_a_hue() -> None:
    with pytest.raises(build.ThemeError, match="accent"):
        palette(PALETTE.replace('accent = "red"', 'accent = "crimson"'))


def test_an_unknown_top_level_key_fails() -> None:
    with pytest.raises(build.ThemeError, match="unknown key"):
        palette("colour = 1\n" + PALETTE)


def test_the_active_palette_is_the_one_uncommented_line() -> None:
    assert (
        build.parse_active("# a comment\n\nsanguine\n", ["ember", "sanguine"])
        == "sanguine"
    )


@pytest.mark.parametrize("text", ["", "ember\nsanguine\n", "redline\n"])
def test_a_bad_active_palette_fails(text: str) -> None:
    with pytest.raises(build.ThemeError):
        build.parse_active(text, ["ember", "sanguine"])


# ─── Blocks ──────────────────────────────────────────────────────────────────

FILE = """before
    # BEGIN theme:colours (generated)
    old line
    # END theme:colours
after
"""


def test_a_block_is_replaced_with_its_indentation_and_the_rest_kept() -> None:
    out = build.replace_blocks(FILE, {"colours": "a=1\nb=2"}, "f")
    assert out == (
        "before\n"
        "    # BEGIN theme:colours (generated)\n"
        "    a=1\n"
        "    b=2\n"
        "    # END theme:colours\n"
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


# ─── Style ───────────────────────────────────────────────────────────────────

STYLE = """
[style]
keyword = "normal"
function = "semi-bold"
type = "semi-bold"
comment = "italic"
cursor = "orange"
search = "orange"
"""


def test_style_is_optional() -> None:
    assert palette().style == {}


def test_style_sets_type_and_the_cursor_and_search_hues() -> None:
    assert palette(PALETTE + STYLE).style == {
        "keyword": "normal",
        "function": "semi-bold",
        "type": "semi-bold",
        "comment": "italic",
        "cursor": "orange",
        "search": "orange",
    }


@pytest.mark.parametrize(
    ("line", "error"),
    [
        ('heading = "bold"', "unknown key"),
        ('keyword = "heavy"', "isn't one of"),
        ('cursor = "purple"', "isn't one of"),
        ('search = "bold"', "isn't one of"),
    ],
)
def test_a_bad_style_fails(line: str, error: str) -> None:
    with pytest.raises(build.ThemeError, match=rf"\[style\].*{error}"):
        palette(PALETTE + "\n[style]\n" + line + "\n")


# ─── Outputs ─────────────────────────────────────────────────────────────────


def theme(text: str = PALETTE, name: str = "ember") -> build.Theme:
    return build.Theme(palette(text), name)


def test_the_terminal_has_16_colours() -> None:
    t16 = theme().terminal16()
    assert len(t16) == 16
    assert t16["red"] == "#eb6459"
    assert t16["bright_black"] == "#676c73"


def test_the_palette_accent_reaches_the_apps() -> None:
    t = theme(PALETTE.replace('accent = "red"', 'accent = "orange"'))
    assert "@define-color accent #eb883b;" in build.waybar(t)
    assert '"rgba(eb883bff)"' in build.hyprland(t)


def test_macos_gets_no_linux_desktop_files(tmp_path: Path) -> None:
    for source, _ in build.TEMPLATES.values():
        (tmp_path / source).parent.mkdir(parents=True, exist_ok=True)
        (tmp_path / source).write_text((build.REPO_DIR / source).read_text())
    linux = build.render(theme(), [theme()], tmp_path, system="Linux")
    macos = build.render(theme(), [theme()], tmp_path, system="Darwin")
    desktop = {tmp_path / p for p in build.LINUX_ONLY}
    assert desktop <= linux.keys()
    assert macos.keys() == linux.keys() - desktop
    assert {
        tmp_path / "terminal/ghostty/theme",
        tmp_path / "terminal/zsh-theme.zsh",
        tmp_path / "terminal/starship.toml",
        tmp_path / "doom/themes/ember-theme.el",
    } <= macos.keys()


def test_the_active_palette_drives_the_apps_and_every_palette_gets_an_emacs_theme(
    tmp_path: Path,
) -> None:
    for source, _ in build.TEMPLATES.values():
        (tmp_path / source).parent.mkdir(parents=True, exist_ok=True)
        (tmp_path / source).write_text((build.REPO_DIR / source).read_text())
    other = theme(PALETTE.replace('bg = "#0c0f12"', 'bg = "#000000"'), "other")
    out = build.render(other, [theme(), other], tmp_path)
    ghostty = out[tmp_path / "terminal/ghostty/theme"]
    assert "background = #000000" in ghostty
    assert [
        line.split("=")[1].strip()
        for line in ghostty.splitlines()
        if line.startswith("palette")
    ] == [str(i) for i in range(16)]
    starship = out[tmp_path / "terminal/starship.toml"]
    assert starship.startswith(
        "# Generated by theme/build.py from terminal/starship.toml.in"
    )
    assert 'background = "#000000"' in starship
    assert "(def-doom-theme ember" in out[tmp_path / "doom/themes/ember-theme.el"]
    assert "(def-doom-theme other" in out[tmp_path / "doom/themes/other-theme.el"]


def kde_scheme(t: build.Theme) -> configparser.ConfigParser:
    """T's KDE colour scheme, read back as KDE's sections and keys."""
    scheme = configparser.ConfigParser(interpolation=None)
    # Keys keep their case, as in KDE; mypy takes the documented override for
    # an assignment to a method
    scheme.optionxform = str  # type: ignore[assignment, method-assign]
    # A nested group, [Colors:Header][Inactive], is a name of its own here
    scheme.read_string(build.kde(t).replace("][", "/"))
    return scheme


def test_every_palette_gets_a_kde_scheme_kde_can_find(tmp_path: Path) -> None:
    for source, _ in build.TEMPLATES.values():
        (tmp_path / source).parent.mkdir(parents=True, exist_ok=True)
        (tmp_path / source).write_text((build.REPO_DIR / source).read_text())
    other = theme(name="other")
    out = build.render(theme(), [theme(), other], tmp_path, system="Linux")
    assert out[tmp_path / "desktop/kde/ember.colors"] == build.kde(theme())
    # KDE finds a scheme by its file's name
    assert out[tmp_path / "desktop/kde/other.colors"] == build.kde(other)
    assert kde_scheme(other)["General"]["ColorScheme"] == "other"


def test_a_kde_scheme_has_every_colour_as_decimals() -> None:
    scheme = kde_scheme(theme())
    sets = [s for s in scheme.sections() if s.startswith("Colors:")]
    assert len(sets) == 8
    for section in (*sets, "WM"):
        for value in scheme[section].values():
            channels = [int(c) for c in value.split(",")]
            assert len(channels) == 3 and all(0 <= c <= 255 for c in channels)
    assert len({frozenset(scheme[s]) for s in sets}) == 1
    # #0c0f12, and the accent #eb6459 under text in that background
    assert scheme["Colors:View"]["BackgroundNormal"] == "12,15,18"
    assert scheme["Colors:Selection"]["BackgroundNormal"] == "235,100,89"
    assert scheme["Colors:Selection"]["ForegroundNormal"] == "12,15,18"


def test_style_reaches_emacs() -> None:
    el = build.emacs(theme(PALETTE + STYLE))
    assert "((font-lock-keyword-face &override) :weight 'normal :slant 'normal)" in el
    assert "((font-lock-function-name-face &override) :weight 'semi-bold)" in el
    # Calls inherit the definitions' face: only definitions get the weight
    assert "((font-lock-function-call-face &override) :weight 'normal)" in el
    assert "((font-lock-comment-face &override) :slant 'italic)" in el
    assert "(cursor :background orange)" in el
    assert "(isearch :background orange :foreground bg :weight 'bold)" in el
    assert "(lazy-highlight :background (doom-blend orange bg 0.3)" in el


def test_without_style_emacs_keeps_doom_s_faces() -> None:
    el = build.emacs(theme())
    assert "&override) :weight" not in el
    assert "(cursor " not in el and "(isearch " not in el


def test_style_reaches_ghostty() -> None:
    t = theme(PALETTE + STYLE)
    orange = t.palette.hue["orange"]
    assert f"cursor-color = {orange}" in build.ghostty(t)
    assert f"search-selected-background = {orange}" in build.ghostty(t)
    plain = build.ghostty(theme())
    assert f"cursor-color = {theme().n['fg']}" in plain
    assert f"search-selected-background = {theme().palette.hue['yellow']}" in plain


def test_a_build_leaves_the_file_another_one_is_writing(tmp_path: Path) -> None:
    other = tmp_path / ".out.tmp"
    other.write_text("half of")
    build.write(tmp_path / "out", "whole")
    assert (tmp_path / "out").read_text() == "whole"
    assert other.read_text() == "half of"
    assert sorted(p.name for p in tmp_path.iterdir()) == [".out.tmp", "out"]


def test_check_spots_a_stale_file(tmp_path: Path) -> None:
    fresh, old = tmp_path / "fresh", tmp_path / "old"
    fresh.write_text("same")
    old.write_text("before")
    missing = tmp_path / "missing"
    outputs = {fresh: "same", old: "after", missing: "new"}
    assert build.stale(outputs) == [old, missing]


def test_theme_local_wins_over_the_committed_default(tmp_path: Path) -> None:
    (tmp_path / "theme").write_text("ember\n")
    assert build.active_file(tmp_path) == tmp_path / "theme"
    (tmp_path / "theme.local").write_text("sanguine\n")
    assert build.active_file(tmp_path) == tmp_path / "theme.local"


def test_the_committed_emacs_and_kde_themes_are_up_to_date() -> None:
    # The other outputs are gitignored, written per machine
    names = build.palette_names()
    every = [
        build.Theme(build.load_palette(build.PALETTES_DIR / f"{n}.toml"), n)
        for n in names
    ]
    outputs = build.render(every[0], every)
    committed = {p: t for p, t in outputs.items() if p.parent.name in ("themes", "kde")}
    assert len(committed) == 2 * len(names)
    assert build.stale(committed) == []


CSS_VARIABLE = re.compile(r"  --([a-z-]+): (?:#[0-9a-f]{6}|transparent) !important;")


@pytest.mark.parametrize("make", [build.firefox_chrome, build.firefox_content])
def test_firefox_css_only_sets_variables_over_a_theme_add_on(
    make: Callable[[build.Theme], str],
) -> None:
    css = make(theme())
    assert css.count("{") == css.count("}")
    lines = [line for line in css.splitlines() if line.startswith("  --")]
    # A line without !important would lose to an add-on's inline style
    assert lines and all(CSS_VARIABLE.fullmatch(line) for line in lines)
    names = [line.split(":")[0] for line in lines]
    assert len(names) == len(set(names))


def test_firefox_follows_the_palette_and_its_accent() -> None:
    t = theme(PALETTE.replace('accent = "red"', 'accent = "orange"'))
    chrome, content = build.firefox_chrome(t), build.firefox_content(t)
    assert "--toolbar-background-color: #0c0f12 !important;" in chrome
    assert "--newtab-background-color: #0c0f12 !important;" in content
    for css in (chrome, content):
        assert "--color-accent-primary: #eb883b !important;" in css


def test_firefox_private_windows_keep_their_own_look() -> None:
    assert ":root:not([privatebrowsingmode]) {" in build.firefox_chrome(theme())
    selector = re.search(r'regexp\("(.*)"\)', build.firefox_content(theme()))
    assert selector
    page = re.compile(selector[1])
    for url in ("about:home", "about:newtab", "about:preferences#privacy"):
        assert page.fullmatch(url)
    for url in ("about:privatebrowsing", "about:reader?url=x", "about:blank"):
        assert not page.fullmatch(url)
    assert not page.fullmatch("https://example.org/about:home")


def test_vtrgb_is_three_lines_of_16_colours_with_the_background_first() -> None:
    t = theme()
    lines = build.vtrgb(t).splitlines()
    assert len(lines) == 3
    assert all(len(line.split(",")) == 16 for line in lines)
    bg = t.n["bg"]
    assert [int(line.split(",")[0]) for line in lines] == [
        int(bg[i : i + 2], 16) for i in (1, 3, 5)
    ]


def test_greetd_names_the_accent_as_a_console_colour() -> None:
    red = build.greetd(theme())
    assert "border=red" in red and "--cmd /usr/bin/start-hyprland" in red
    orange = build.greetd(theme(PALETTE.replace('accent = "red"', 'accent = "orange"')))
    assert "border=yellow" in orange
