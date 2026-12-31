#!/usr/bin/env python3
"""Build the active theme: check theme/palettes/*.toml, then write each app's colours.

Every colour lives in a palette, theme/palettes/<name>.toml, and theme/theme
names the active one, unless this machine's theme/theme.local names another;
this script is the only thing that turns them into app config. The apps get the active palette, and Emacs gets a theme for
every palette, so `M-x load-theme' can compare them. It fails loudly on a
malformed palette, an unknown name or a contrast target missed, and writes
nothing then, so the last good build stays in place.
"""

from __future__ import annotations

import argparse
import os
import platform
import re
import sys
import tomllib
from dataclasses import dataclass, field
from pathlib import Path

THEME_DIR = Path(__file__).resolve().parent
REPO_DIR = THEME_DIR.parent

NEUTRALS = ("bg", "bg_alt", "surface", "border", "fg_dim", "comment", "fg")
HUES = ("red", "orange", "yellow", "green", "cyan", "blue", "magenta")
SYNTAX = ("keyword", "string", "function", "constant", "type")
CONTRAST = ("fg", "comment", "fg_dim", "hue")
# The terminal's hues, in ANSI order: there is no orange slot
ANSI_HUES = ("red", "green", "yellow", "blue", "magenta", "cyan")

HEX = re.compile(r"#[0-9a-f]{6}")
# A palette's name is also an Emacs theme and a file name
NAME = re.compile(r"[a-z][a-z0-9-]*")
PALETTES_DIR = THEME_DIR / "palettes"
TOP_LEVEL = (
    "description",
    "accent",
    "neutral",
    "hue",
    "bright",
    "syntax",
    "contrast",
    "style",
)
# A palette's optional [style]: the weight and slant of the syntax roles and
# comments, as Emacs face attributes, and the hue of the cursor and of
# search matches. A palette without one keeps doom-themes' own.
TYPOGRAPHY = {
    "normal": ":weight 'normal :slant 'normal",
    "italic": ":slant 'italic",
    "semi-bold": ":weight 'semi-bold",
    "bold": ":weight 'bold",
    "semi-bold italic": ":weight 'semi-bold :slant 'italic",
    "bold italic": ":weight 'bold :slant 'italic",
}
STYLE_TYPE = (*SYNTAX, "comment")
STYLE_HUE = ("cursor", "search")


class ThemeError(Exception):
    """A palette or accent that can't be built from; the message says why."""


@dataclass(frozen=True)
class Palette:
    """The checked contents of a palette file."""

    description: str
    accent: str
    neutral: dict[str, str]
    hue: dict[str, str]
    bright: dict[str, str]
    syntax: dict[str, str]
    contrast: dict[str, float]
    style: dict[str, str] = field(default_factory=dict)

    def syntax_hex(self, role: str) -> str:
        """The hex colour of a syntax role, e.g. "#c374d5" for "keyword".

        A role names a hue ("magenta"), a bright one ("bright.red"), or is
        its own "#rrggbb", for a colour the terminal doesn't need.
        """
        spec = self.syntax[role]
        if spec.startswith("#"):
            return spec
        if spec.startswith("bright."):
            return self.bright[spec.removeprefix("bright.")]
        return self.hue[spec]


def _table(
    data: dict[str, object], name: str, keys: tuple[str, ...]
) -> dict[str, object]:
    """Return table NAME from DATA, which must hold exactly KEYS."""
    table = data.get(name)
    if not isinstance(table, dict):
        raise ThemeError(f"palette: missing table [{name}]")
    missing = [k for k in keys if k not in table]
    extra = [k for k in table if k not in keys]
    if missing or extra:
        raise ThemeError(
            f"palette: [{name}] must have exactly {', '.join(keys)}"
            + (f"; missing {', '.join(missing)}" if missing else "")
            + (f"; unknown {', '.join(extra)}" if extra else "")
        )
    return table


def _colours(
    data: dict[str, object], name: str, keys: tuple[str, ...]
) -> dict[str, str]:
    """Return table NAME as lowercase #rrggbb colours."""
    colours = {}
    for key, value in _table(data, name, keys).items():
        if not (isinstance(value, str) and HEX.fullmatch(value.lower())):
            raise ThemeError(
                f"palette: [{name}] {key} = {value!r} isn't a #rrggbb colour"
            )
        colours[key] = value.lower()
    return colours


def _style(data: dict[str, object]) -> dict[str, str]:
    """Return the optional [style] table of DATA, checked, or {} without one."""
    table = data.get("style", {})
    if not isinstance(table, dict):
        raise ThemeError("palette: [style] must be a table")
    style = {}
    for key, value in table.items():
        if key in STYLE_TYPE:
            allowed: tuple[str, ...] = tuple(TYPOGRAPHY)
        elif key in STYLE_HUE:
            allowed = HUES
        else:
            raise ThemeError(
                f"palette: [style] has an unknown key {key!r};"
                f" it takes {', '.join(STYLE_TYPE + STYLE_HUE)}"
            )
        if value not in allowed:
            raise ThemeError(
                f"palette: [style] {key} = {value!r} isn't one of {', '.join(allowed)}"
            )
        style[key] = str(value)
    return style


def parse_palette(text: str) -> Palette:
    """Parse and validate a palette file's TEXT (contrast is checked separately)."""
    try:
        data = tomllib.loads(text)
    except tomllib.TOMLDecodeError as err:
        raise ThemeError(f"palette: {err}") from err
    if unknown := [k for k in data if k not in TOP_LEVEL]:
        raise ThemeError(f"palette: unknown key(s) {', '.join(unknown)}")
    description = data.get("description")
    if not (isinstance(description, str) and description.strip()):
        raise ThemeError("palette: needs a description, a one-line string")
    accent = data.get("accent")
    if accent not in HUES:
        raise ThemeError(f"palette: accent = {accent!r} isn't one of {', '.join(HUES)}")
    syntax = {}
    for role, spec in _table(data, "syntax", SYNTAX).items():
        if not isinstance(spec, str) or not (
            spec in HUES
            or spec.removeprefix("bright.") in HUES
            or HEX.fullmatch(spec.lower())
        ):
            raise ThemeError(
                f"palette: [syntax] {role} = {spec!r} isn't one of {', '.join(HUES)},"
                " bright.<hue> or a #rrggbb colour"
            )
        syntax[role] = spec.lower()
    contrast = {}
    for key, value in _table(data, "contrast", CONTRAST).items():
        if not (isinstance(value, (int, float)) and 1 <= value <= 21):
            raise ThemeError(
                f"palette: [contrast] {key} = {value!r} isn't a ratio from 1 to 21"
            )
        contrast[key] = float(value)
    return Palette(
        description=description.strip(),
        accent=str(accent),
        neutral=_colours(data, "neutral", NEUTRALS),
        hue=_colours(data, "hue", HUES),
        bright=_colours(data, "bright", HUES),
        syntax=syntax,
        contrast=contrast,
        style=_style(data),
    )


def relative_luminance(colour: str) -> float:
    """WCAG 2 relative luminance of a #rrggbb colour, from 0 to 1."""

    def linear(channel: int) -> float:
        c = channel / 255
        return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4

    r, g, b = (int(colour[i : i + 2], 16) for i in (1, 3, 5))
    return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)


def contrast_ratio(a: str, b: str) -> float:
    """WCAG 2 contrast ratio between two #rrggbb colours, from 1 to 21."""
    light, dark = sorted((relative_luminance(a), relative_luminance(b)), reverse=True)
    return (light + 0.05) / (dark + 0.05)


def contrast_misses(palette: Palette) -> list[str]:
    """Each colour below its contrast target against bg, as a message."""
    bg = palette.neutral["bg"]
    checks = [
        (key, palette.neutral[key], palette.contrast[key])
        for key in ("fg", "comment", "fg_dim")
    ]
    checks += [(f"hue.{k}", v, palette.contrast["hue"]) for k, v in palette.hue.items()]
    checks += [
        (f"bright.{k}", v, palette.contrast["hue"]) for k, v in palette.bright.items()
    ]
    checks += [
        (f"syntax.{k}", v, palette.contrast["hue"])
        for k, v in palette.syntax.items()
        if v.startswith("#")
    ]
    return [
        f"{name} {colour} is {ratio:.2f}:1 against bg, below {target:g}:1"
        for name, colour, target in checks
        if (ratio := contrast_ratio(colour, bg)) < target
    ]


def palette_names(directory: Path = PALETTES_DIR) -> list[str]:
    """The palettes in DIRECTORY, by name, sorted."""
    names = sorted(path.stem for path in directory.glob("*.toml"))
    if bad := [n for n in names if not NAME.fullmatch(n)]:
        raise ThemeError(
            f"palette name(s) {', '.join(bad)}: use lowercase letters, digits and -"
        )
    if not names:
        raise ThemeError(f"no palette in {directory}")
    return names


def load_palette(path: Path) -> Palette:
    """Read the palette at PATH and check its contrast targets."""
    try:
        palette = parse_palette(path.read_text())
        if misses := contrast_misses(palette):
            raise ThemeError("contrast:\n  " + "\n  ".join(misses))
    except ThemeError as err:
        raise ThemeError(f"{path.name}: {err}") from err
    return palette


def parse_active(text: str, names: list[str], where: str = "theme/theme") -> str:
    """The palette WHERE's TEXT names: its one line that isn't a comment."""
    lines = [
        line.strip()
        for line in text.splitlines()
        if line.strip() and not line.lstrip().startswith("#")
    ]
    if len(lines) != 1:
        raise ThemeError(
            f"{where} must name exactly one palette, it has {len(lines)} lines"
        )
    if lines[0] not in names:
        raise ThemeError(
            f"{where} names {lines[0]!r}, which isn't in theme/palettes;"
            f" pick one of: {' '.join(names)}"
        )
    return lines[0]


# ─── Colour helpers ──────────────────────────────────────────────────────────


def mix(a: str, b: str, t: float) -> str:
    """The #rrggbb colour T of the way from A to B (0 is A, 1 is B), in sRGB."""
    channels = (
        round(int(a[i : i + 2], 16) * (1 - t) + int(b[i : i + 2], 16) * t)
        for i in (1, 3, 5)
    )
    return "#" + "".join(f"{c:02x}" for c in channels)


def bare(colour: str) -> str:
    """A #rrggbb colour without its #, Hyprland's form."""
    return colour[1:]


@dataclass(frozen=True)
class Theme:
    """A palette with its name: everything one theme's outputs are written from."""

    palette: Palette
    name: str

    @property
    def n(self) -> dict[str, str]:
        return self.palette.neutral

    @property
    def accent(self) -> str:
        return self.palette.hue[self.palette.accent]

    @property
    def generated(self) -> str:
        """The header line every output starts with."""
        return f"Generated by theme/build.py from theme/palettes/{self.name}.toml: edit that"

    def terminal16(self) -> dict[str, str]:
        """The terminal's 16 colours, by name (bright ones prefixed).

        Black is the border grey, so text in "black" still shows; bright black,
        which zsh's autosuggestions use, is fg_dim.
        """
        p = self.palette
        normal = {"black": self.n["border"]} | {k: p.hue[k] for k in ANSI_HUES}
        normal["white"] = mix(self.n["comment"], self.n["fg"], 0.6)
        bright = {"black": self.n["fg_dim"]} | {k: p.bright[k] for k in ANSI_HUES}
        bright["white"] = self.n["fg"]
        return normal | {f"bright_{k}": v for k, v in bright.items()}


# ─── Whole files ─────────────────────────────────────────────────────────────


def ghostty(theme: Theme) -> str:
    n, t16 = theme.n, theme.terminal16()
    style, h = theme.palette.style, theme.palette.hue
    cursor = h[style["cursor"]] if "cursor" in style else n["fg"]
    search = h[style.get("search", "yellow")]
    # Ghostty numbers the 16: the normal 8 in ANSI order, then the bright 8
    order = ["black", *ANSI_HUES, "white"]
    numbered = order + [f"bright_{k}" for k in order]
    palette = "\n".join(f"palette = {i}={t16[k]}" for i, k in enumerate(numbered))
    return f"""# {theme.generated}.
background = {n["bg"]}
foreground = {n["fg"]}
cursor-color = {cursor}
cursor-text = {n["bg"]}
selection-background = {n["surface"]}
selection-foreground = {n["fg"]}
search-background = {n["comment"]}
search-foreground = {n["bg"]}
search-selected-background = {search}
search-selected-foreground = {n["bg"]}
{palette}
"""


def waybar(theme: Theme) -> str:
    p = theme.palette
    lines = [f"@define-color {k} {v};" for k, v in p.neutral.items()]
    lines += [f"@define-color {k} {v};" for k, v in p.hue.items()]
    lines += [f"@define-color bright_{k} {v};" for k, v in p.bright.items()]
    lines.append(f"@define-color accent {theme.accent};")
    return f"/* {theme.generated}. */\n" + "\n".join(lines) + "\n"


def hyprlock(theme: Theme) -> str:
    n, h = theme.n, theme.palette.hue
    return f"""# {theme.generated}.
$accent = rgba({bare(theme.accent)}ff)
$bg_translucent = rgba({bare(n["bg"])}dd)
$fg = rgba({bare(n["fg"])}ff)
$comment_translucent = rgba({bare(n["comment"])}cc)
$blue = rgba({bare(h["blue"])}ff)
$red = rgba({bare(h["red"])}ff)
$yellow = rgba({bare(h["yellow"])}ff)
"""


def hyprland(theme: Theme) -> str:
    return f"""-- {theme.generated}.
return {{
    active_border = "rgba({bare(theme.accent)}ff)",
    inactive_border = "rgba({bare(theme.n["border"])}cc)",
    error = "rgba({bare(theme.palette.hue["red"])}ff)",
}}
"""


def _css_variables(variables: dict[str, str]) -> str:
    """VARIABLES as custom properties of a :root rule, one per line."""
    # !important: a theme add-on writes its own values into the style attribute
    return "\n".join(f"  --{k}: {v} !important;" for k, v in variables.items())


def firefox_tokens(theme: Theme) -> dict[str, str]:
    """The design tokens Firefox's windows and its own pages both draw from."""
    n, bright = theme.n, theme.palette.bright[theme.palette.accent]
    return {
        "background-color-canvas": n["bg"],
        "background-color-box": n["bg_alt"],
        "card-background-color": n["bg_alt"],
        "border-color": n["border"],
        "text-color": n["fg"],
        "text-color-deemphasized": n["comment"],
        "color-accent-primary": theme.accent,
        "color-accent-primary-hover": bright,
        "color-accent-primary-active": bright,
        "color-accent-primary-selected": theme.accent,
        "text-color-accent-primary-selected": n["bg"],
        "button-text-color-primary": n["bg"],
        "button-text-color-primary-hover": n["bg"],
        "button-text-color-primary-active": n["bg"],
        "focus-outline-color": theme.accent,
        "link-color": theme.palette.hue["blue"],
        "link-color-hover": theme.palette.bright["blue"],
        "link-color-active": theme.palette.bright["blue"],
    }


def firefox_chrome(theme: Theme) -> str:
    """Firefox's windows: tabs, toolbars, address bar, menus and sidebar."""
    n = theme.n
    variables = firefox_tokens(theme) | {
        "lwt-accent-color": n["bg_alt"],
        "lwt-text-color": n["fg"],
        "toolbox-background-color": n["bg_alt"],
        "toolbox-background-color-inactive": n["bg_alt"],
        "toolbox-text-color": n["fg"],
        "toolbox-text-color-inactive": n["comment"],
        "tab-background-color-selected": n["surface"],
        "tab-text-color-selected": n["fg"],
        "lwt-tab-line-color": theme.accent,
        "tab-icon-fill-loading": theme.accent,
        "toolbar-background-color": n["bg"],
        "toolbar-text-color": n["fg"],
        "toolbarbutton-icon-fill": n["fg"],
        "toolbarbutton-icon-fill-attention": theme.accent,
        "toolbar-field-background-color": n["surface"],
        "toolbar-field-text-color": n["fg"],
        "toolbar-field-border-color": "transparent",
        "toolbar-field-background-color-focus": n["bg_alt"],
        "toolbar-field-text-color-focus": n["fg"],
        "toolbar-field-border-color-focus": theme.accent,
        "lwt-toolbar-field-highlight": theme.accent,
        "lwt-toolbar-field-highlight-text": n["bg"],
        "urlbarview-background-color-selected": n["surface"],
        "urlbarview-text-color-selected": n["fg"],
        "panel-background-color": n["bg_alt"],
        "panel-text-color": n["fg"],
        "panel-border-color": n["border"],
        "sidebar-background-color": n["bg_alt"],
        "sidebar-text-color": n["fg"],
        "sidebar-border-color": n["border"],
        "tabs-navbar-separator-color": "transparent",
        "chrome-content-separator-color": n["border"],
        # What shows before a page paints
        "tabpanel-background-color": n["bg"],
    }
    return f"""/* {theme.generated}. */
/* Private windows keep Firefox's own colours, to tell them apart */
:root:not([privatebrowsingmode]) {{
  color-scheme: dark !important;
{_css_variables(variables)}
}}
"""


def firefox_content(theme: Theme) -> str:
    """Firefox's own pages: new tab, settings, add-ons."""
    n = theme.n
    variables = firefox_tokens(theme) | {
        # The new tab page's own names, which a theme add-on sets too
        "newtab-background-color": n["bg"],
        "newtab-background-color-secondary": n["bg_alt"],
        "newtab-background-card": n["bg_alt"],
        "newtab-text-primary-color": n["fg"],
    }
    return f"""/* {theme.generated}. */
/* Not the reader, which has colours of its own to pick from, nor the page
   that says a window is private */
@-moz-document regexp("about:(?!reader|privatebrowsing|blank).*") {{
:root {{
  color-scheme: dark !important;
{_css_variables(variables)}
}}
}}
"""


def _rgb(colour: str) -> str:
    """A #rrggbb colour as KDE writes it: "12,15,18"."""
    return ",".join(str(int(colour[i : i + 2], 16)) for i in (1, 3, 5))


def _kde_section(name: str, colours: dict[str, str]) -> str:
    """A section of a KDE colour scheme, COLOURS by key."""
    return f"[{name}]\n" + "\n".join(f"{k}={_rgb(v)}" for k, v in colours.items())


def kde(theme: Theme) -> str:
    """A KDE Plasma colour scheme: its panels, windows and Qt applications."""
    n, h = theme.n, theme.palette.hue
    decoration = {"DecorationFocus": theme.accent, "DecorationHover": theme.accent}
    text = {
        "ForegroundActive": theme.accent,
        "ForegroundInactive": n["comment"],
        "ForegroundLink": h["blue"],
        "ForegroundNegative": h["red"],
        "ForegroundNeutral": h["orange"],
        "ForegroundNormal": n["fg"],
        "ForegroundPositive": h["green"],
        "ForegroundVisited": h["magenta"],
    }
    # The selection is the accent itself: only the background reads on it
    on_accent = dict.fromkeys(text, n["bg"])
    # Each set of colours: its background, the alternate one, its text
    sets = {
        "Button": (n["surface"], n["border"], text),
        "Complementary": (n["bg_alt"], n["surface"], text),
        "Header": (n["bg_alt"], n["bg"], text),
        "Header][Inactive": (n["bg_alt"], n["bg"], text),
        "Selection": (theme.accent, theme.accent, on_accent),
        "Tooltip": (n["bg_alt"], n["surface"], text),
        "View": (n["bg"], n["bg_alt"], text),
        "Window": (n["bg_alt"], n["bg"], text),
    }
    sections = [
        _kde_section(
            f"Colors:{name}",
            {"BackgroundNormal": bg, "BackgroundAlternate": alt} | decoration | fg,
        )
        for name, (bg, alt, fg) in sets.items()
    ]
    titlebar = {
        "activeBackground": n["bg_alt"],
        "activeBlend": n["fg"],
        "activeForeground": n["fg"],
        "inactiveBackground": n["bg_alt"],
        "inactiveBlend": n["comment"],
        "inactiveForeground": n["comment"],
    }
    # Disabled widgets fade as in Breeze, KDE's own scheme
    return (
        "\n\n".join(
            [
                f"# {theme.generated}.",
                f"""[ColorEffects:Disabled]
Color={_rgb(n["border"])}
ColorAmount=0
ColorEffect=0
ContrastAmount=0.65
ContrastEffect=1
IntensityAmount=0.1
IntensityEffect=2""",
                "[ColorEffects:Inactive]\nEnable=false",
                *sections,
                f"[General]\nColorScheme={theme.name}\nName={theme.name.capitalize()}",
                "[KDE]\ncontrast=4",
                _kde_section("WM", titlebar),
            ]
        )
        + "\n"
    )


# The faces a [style] syntax role or comments set
STYLE_FACES = {
    "keyword": "font-lock-keyword-face",
    "string": "font-lock-string-face",
    "function": "font-lock-function-name-face",
    "constant": "font-lock-constant-face",
    "type": "font-lock-type-face",
    "comment": "font-lock-comment-face",
}


def emacs_style(style: dict[str, str]) -> list[str]:
    """The face overrides a palette's [style] adds to its Emacs theme."""
    faces = [
        f"(({STYLE_FACES[role]} &override) {TYPOGRAPHY[spec]})"
        for role, spec in style.items()
        if role in STYLE_FACES
    ]
    if "function" in style:
        # Calls inherit the definitions' face: the weight marks definitions
        faces.append("((font-lock-function-call-face &override) :weight 'normal)")
    if hue := style.get("cursor"):
        faces.append(f"(cursor :background {hue})")
    if hue := style.get("search"):
        faces += [
            # Whole, not &override: doom-themes defines it per &dark/&light
            f"(lazy-highlight :background (doom-blend {hue} bg 0.3) :foreground fg :weight 'bold)",
            f"(isearch :background {hue} :foreground bg :weight 'bold)",
            f"((match &override) :foreground {hue})",
        ]
    return faces


def emacs(theme: Theme) -> str:
    n, h, b, p = theme.n, theme.palette.hue, theme.palette.bright, theme.palette

    def colour(name: str, hex_: str, tty: str) -> str:
        return f'   ({name:<12} \'("{hex_}" "{hex_}" "{tty}"))'

    palette_lines = [
        colour("bg", n["bg"], "black"),
        colour("fg", n["fg"], "brightwhite"),
        colour("bg-alt", n["bg_alt"], "black"),
        colour("fg-alt", n["fg_dim"], "white"),
        colour("base0", mix(n["bg"], "#000000", 0.3), "black"),
        colour("base1", n["bg_alt"], "brightblack"),
        colour("base2", mix(n["bg_alt"], n["surface"], 0.5), "brightblack"),
        colour("base3", n["surface"], "brightblack"),
        colour("base4", n["border"], "brightblack"),
        colour("base5", n["fg_dim"], "brightblack"),
        colour("base6", mix(n["fg_dim"], n["comment"], 0.5), "brightblack"),
        colour("base7", n["comment"], "brightblack"),
        colour("base8", mix(n["fg"], "#ffffff", 0.3), "white"),
        colour("red", h["red"], "red"),
        colour("orange", h["orange"], "brightred"),
        colour("green", h["green"], "green"),
        colour("teal", mix(h["cyan"], h["green"], 0.5), "brightgreen"),
        colour("yellow", h["yellow"], "yellow"),
        colour("blue", h["blue"], "brightblue"),
        colour("dark-blue", mix(h["blue"], n["bg"], 0.55), "blue"),
        colour("magenta", h["magenta"], "brightmagenta"),
        colour("violet", b["magenta"], "magenta"),
        colour("cyan", h["cyan"], "brightcyan"),
        colour("dark-cyan", mix(h["cyan"], n["bg"], 0.3), "cyan"),
        colour("accent", theme.accent, "brightred"),
        colour("region", mix(n["surface"], n["border"], 0.5), "brightblack"),
        colour("doc", mix(n["comment"], n["fg"], 0.3), "white"),
    ]
    # Syntax colours name a hue, which is also one of the variables above
    # A role naming a hue uses that variable; any other is spelled out
    syntax = {
        role: spec
        if spec in HUES
        else f'\'("{p.syntax_hex(role)}" "{p.syntax_hex(role)}" "white")'
        for role, spec in p.syntax.items()
    }
    ansi = "\n".join(
        f'   (ansi-color-{k.replace("_", "-")} :foreground "{v}" :background "{v}")'
        for k, v in theme.terminal16().items()
    )
    style_faces = emacs_style(p.style)
    style = (
        "\n   ;; The palette's [style]: type and the cursor and search hues\n"
        + "\n".join(f"   {face}" for face in style_faces)
        if style_faces
        else ""
    )
    return f""";;; {theme.name}-theme.el --- {theme.palette.description} -*- lexical-binding: t; no-byte-compile: t; -*-
;;
;; {theme.generated}.
;; Built on doom-themes like its doom-one: the variables below are its
;; palette, and doom-themes-base styles every package's faces from them.
;;
;;; Code:

(require 'doom-themes)

(def-doom-theme {theme.name}
  "{theme.palette.description}."
  :family '{theme.name}
  :background-mode 'dark

  ;; name          default   256       16
  ({chr(10).join(palette_lines).lstrip()}
   (grey         base4)

   (highlight    accent)
   (vertical-bar base4)
   (selection    base3)
   (builtin      {syntax["keyword"]})
   (comments     base7)
   (doc-comments doc)
   (constants    {syntax["constant"]})
   (functions    {syntax["function"]})
   (keywords     {syntax["keyword"]})
   (methods      {syntax["function"]})
   (operators    fg)
   (type         {syntax["type"]})
   (strings      {syntax["string"]})
   (variables    fg)
   (numbers      {syntax["constant"]})
   (error        red)
   (warning      yellow)
   (success      green)
   (vc-modified  orange)
   (vc-added     green)
   (vc-deleted   red)

   (modeline-fg          fg)
   (modeline-fg-alt      base5)
   (modeline-bg          bg-alt)
   (modeline-bg-inactive bg))

  ;;;; Base theme face overrides
  (((line-number &override) :foreground base5)
   ((line-number-current-line &override) :foreground fg)
   (mode-line :background modeline-bg :foreground modeline-fg)
   (mode-line-inactive :background modeline-bg-inactive :foreground modeline-fg-alt)
   (mode-line-emphasis :foreground highlight)
   (doom-modeline-bar :background highlight)
   (doom-modeline-buffer-file :inherit 'mode-line-buffer-id :weight 'bold)
   (doom-modeline-buffer-project-root :foreground green :weight 'bold)
   (solaire-mode-line-face :inherit 'mode-line :background modeline-bg)
   (solaire-mode-line-inactive-face :inherit 'mode-line-inactive :background modeline-bg-inactive)
   ;; ghostel draws with these: the terminal's 16, as in Ghostty
{ansi}{style})

  ;;;; Base theme variable overrides
  ())

;;; {theme.name}-theme.el ends here
"""


# ─── Blocks inside hand-written files ────────────────────────────────────────


def starship(theme: Theme) -> dict[str, str]:
    n, h, b = theme.n, theme.palette.hue, theme.palette.bright
    keys = {
        "background": n["bg"],
        "current_line": n["surface"],
        "foreground": n["fg"],
        "comment": n["comment"],
        "cyan": h["cyan"],
        "green": h["green"],
        "orange": h["orange"],
        "pink": b["magenta"],
        "purple": h["magenta"],
        "red": h["red"],
        "yellow": h["yellow"],
    }
    return {
        "palette": "[palettes.theme]\n"
        + "\n".join(f'{k} = "{v}"' for k, v in keys.items())
    }


def zsh(theme: Theme) -> str:
    n, h, s = theme.n, theme.palette.hue, theme.palette.syntax_hex
    roles = {
        "fg": n["fg"],
        "comment": n["comment"],
        "command": s("function"),
        "option": s("constant"),
        "substitution": s("keyword"),
        "separator": h["cyan"],
        "string": s("string"),
        "error": h["red"],
    }
    # Sourced inside zshrc's highlighting function, so these stay local to it
    lines = "\n".join(f"local {k}='{v}'" for k, v in roles.items())
    return f"# {theme.generated}.\n{lines}\n"


def mako(theme: Theme) -> dict[str, str]:
    n = theme.n
    return {
        "colours": f"background-color={n['bg_alt']}ee\ntext-color={n['fg']}\nborder-color={theme.accent}",
        "critical": f"border-color={theme.palette.hue['red']}",
    }


# The console (the login screen's): its colour 0 is the background, not
# the terminals' black, or the whole screen would be that grey
def vtrgb(theme: Theme) -> str:
    """The 16 console colours, as setvtrgb reads them: a line of reds, one
    of greens, one of blues, each 16 comma-separated decimals."""
    t16 = theme.terminal16()
    order = ["black", *ANSI_HUES, "white"]
    colours = [t16[k] for k in order] + [t16["bright_" + k] for k in order]
    colours[0] = theme.n["bg"]
    return (
        "\n".join(
            ",".join(str(int(c[i : i + 2], 16)) for c in colours) for i in (1, 3, 5)
        )
        + "\n"
    )


# The accent as the nearest of the console's colour names: tuigreet takes
# names only, which the console shows in vtrgb's colours
ANSI_ACCENT = {"orange": "yellow"}


def greetd(theme: Theme) -> str:
    accent = ANSI_ACCENT.get(theme.palette.accent, theme.palette.accent)
    colours = {
        "border": accent,
        "title": accent,
        "greet": accent,
        "button": accent,
        "time": "gray",
        "action": "gray",
        "text": "white",
        "prompt": "white",
        "input": "white",
    }
    theme_arg = ";".join(f"{k}={v}" for k, v in colours.items())
    return f"""# {theme.generated}.
# greetd's config, installed to /etc/greetd/config.toml by
# `./bootstrap.py --greeter` (docs/setup.org, "Login screen"): the greeter user
# can't read this repo, so it gets a copy. Rerun that after switching themes.
[terminal]
vt = 1

[default_session]
command = "tuigreet --time --remember --remember-user-session --sessions /usr/share/wayland-sessions --cmd /usr/bin/start-hyprland --theme '{theme_arg}'"
user = "greeter"
"""


WHOLE = {
    "terminal/ghostty/theme": ghostty,
    "desktop/greetd/vtrgb": vtrgb,
    "desktop/greetd/config.toml": greetd,
    "desktop/waybar/colors.css": waybar,
    "desktop/hypr/colors.conf": hyprlock,
    "desktop/hypr/colors.lua": hyprland,
    "terminal/zsh-theme.zsh": zsh,
    "firefox/userChrome.css": firefox_chrome,
    "firefox/userContent.css": firefox_content,
}
# Generated file: (its template, the blocks to fill in)
TEMPLATES = {
    "terminal/starship.toml": ("terminal/starship.toml.in", starship),
    "desktop/mako/config": ("desktop/mako/config.in", mako),
}
# The Linux desktop's outputs, which a Mac has no use for (README, "macOS")
LINUX_ONLY = frozenset(
    {
        "desktop/greetd/vtrgb",
        "desktop/greetd/config.toml",
        "desktop/waybar/colors.css",
        "desktop/hypr/colors.conf",
        "desktop/hypr/colors.lua",
        "desktop/mako/config",
    }
)
# The Emacs and KDE themes are committed, one per palette; the others depend
# on the machine's active palette, so they are gitignored
ACTIVE_FILES = ("theme.local", "theme")


def replace_blocks(text: str, blocks: dict[str, str], where: str) -> str:
    """TEXT with each `# BEGIN theme:NAME` … `# END theme:NAME` body set to BLOCKS[NAME].

    The body takes the BEGIN line's indentation. Every block must appear
    exactly once, and the file must have no block BLOCKS doesn't name.
    """
    found = set(re.findall(r"^[ \t]*# BEGIN theme:(\S+)", text, flags=re.M))
    if unknown := found - blocks.keys():
        raise ThemeError(f"{where}: unknown block(s) {', '.join(sorted(unknown))}")
    for name, body in blocks.items():
        pattern = re.compile(
            rf"^([ \t]*)(# BEGIN theme:{re.escape(name)}\b[^\n]*\n)(.*?)^[ \t]*# END theme:{re.escape(name)}$",
            flags=re.M | re.S,
        )
        matches = pattern.findall(text)
        if len(matches) != 1:
            raise ThemeError(
                f"{where}: expects one '# BEGIN theme:{name}' … '# END theme:{name}' block, found {len(matches)}"
            )

        def fill(m: re.Match[str], body: str = body, name: str = name) -> str:
            indent = m.group(1)
            lines = "".join(
                f"{indent}{line}\n" if line else "\n" for line in body.split("\n")
            )
            return f"{indent}{m.group(2)}{lines}{indent}# END theme:{name}"

        text = pattern.sub(fill, text)
    return text


def render(
    theme: Theme,
    every: list[Theme],
    repo: Path = REPO_DIR,
    system: str = platform.system(),
) -> dict[Path, str]:
    """Every output's full new content, by path: THEME's for the apps, and an
    Emacs and a KDE theme for each of EVERY. On SYSTEM Darwin, none of the Linux
    desktop's (LINUX_ONLY). Reads the templates; writes nothing."""
    out = {repo / path: make(theme) for path, make in WHOLE.items()}
    out |= {repo / f"doom/themes/{t.name}-theme.el": emacs(t) for t in every}
    out |= {repo / f"desktop/kde/{t.name}.colors": kde(t) for t in every}
    for path, (source, make_blocks) in TEMPLATES.items():
        header = (
            f"# Generated by theme/build.py from {source} and"
            f" theme/palettes/{theme.name}.toml: edit those.\n"
        )
        filled = replace_blocks((repo / source).read_text(), make_blocks(theme), source)
        out[repo / path] = header + filled
    if system == "Darwin":
        out = {
            p: t for p, t in out.items() if str(p.relative_to(repo)) not in LINUX_ONLY
        }
    return out


def active_file(theme_dir: Path = THEME_DIR) -> Path:
    """The file naming this machine's palette: theme.local (gitignored) if
    there is one, else the committed default, theme."""
    return next(
        (path for name in ACTIVE_FILES if (path := theme_dir / name).exists()),
        theme_dir / ACTIVE_FILES[-1],
    )


def stale(outputs: dict[Path, str]) -> list[Path]:
    """The outputs whose file is missing or differs from its new content."""
    return [
        path
        for path, text in outputs.items()
        if not path.exists() or path.read_text() != text
    ]


def write(path: Path, text: str) -> None:
    """Replace PATH with TEXT in one rename, so an app never reads half a file."""
    path.parent.mkdir(parents=True, exist_ok=True)
    # Named by process: two builds at once must not write the same one
    tmp = path.with_name(f".{path.name}.{os.getpid()}.tmp")
    tmp.write_text(text)
    tmp.replace(path)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--check",
        action="store_true",
        help="write nothing; fail if a generated file isn't what a build would write",
    )
    parser.add_argument("--verbose", action="store_true", help="name each file written")
    args = parser.parse_args(argv)
    try:
        names = palette_names()
        every = [Theme(load_palette(PALETTES_DIR / f"{n}.toml"), n) for n in names]
        path = active_file()
        path_name = f"theme/{path.name}"
        active = parse_active(path.read_text(), names, path_name)
        outputs = render(every[names.index(active)], every)
    except (ThemeError, OSError) as err:
        print(f"build.py: {err}", file=sys.stderr)
        return 1
    changed = stale(outputs)
    if args.check:
        for path in changed:
            print(f"build.py: stale: {path.relative_to(REPO_DIR)}", file=sys.stderr)
        return 1 if changed else 0
    # Silent on success when piped: hyprland.lua takes any output as an
    # error. In a terminal, say what happened, since silence read as failure.
    for path in changed:
        write(path, outputs[path])
        if args.verbose:
            print(f"wrote {path.relative_to(REPO_DIR)}")
    if sys.stdout.isatty():
        print(
            f"{active} ({path_name}): "
            + (f"{len(changed)} files written" if changed else "already up to date")
            + (
                "; restart Ghostty, Emacs and Firefox to apply it"
                if platform.system() == "Darwin"
                else "; `hyprctl reload` applies it to the desktop,"
                " a restart to Emacs and Firefox"
            )
        )
    return 0


if __name__ == "__main__":
    sys.exit(main())
