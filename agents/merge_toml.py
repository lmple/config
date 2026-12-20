#!/usr/bin/env python3
"""Merge one TOML file into another, the first one's values winning.

install.sh's merge_toml, for a file the app writes to as well (Codex's
config.toml), where a link would carry one machine's settings to the
others: merge_json does the same for JSON. Tables merge key by key,
anything else is replaced.

    merge_toml.py SRC DEST

The standard library reads TOML but doesn't write it, so DEST is written
whole from its parsed form, then read back to check: comments in it are
lost (Codex writes none).
"""

from __future__ import annotations

import datetime
import json
import math
import os
import re
import sys
import tempfile
import tomllib
from pathlib import Path
from typing import Any

Table = dict[str, Any]

_BARE_KEY = re.compile(r"[A-Za-z0-9_-]+")
# TOML refuses a raw DEL in a string, which JSON leaves as it is
_DEL_ESCAPE = "\\" + "u007f"


def expand_home(value: Any, home: str) -> Any:
    """Return VALUE with a leading "~/" in its keys and strings made HOME/.

    Codex wants absolute paths in its permission rules, and the repo is the
    same on every machine.
    """
    if isinstance(value, dict):
        return {expand_home(k, home): expand_home(v, home) for k, v in value.items()}
    if isinstance(value, list):
        return [expand_home(v, home) for v in value]
    if isinstance(value, str) and value.startswith("~/"):
        return home + value[1:]
    return value


def merge(base: Table, over: Table) -> Table:
    """Return BASE with OVER's values, tables merged key by key."""
    merged = dict(base)
    for key, value in over.items():
        old = merged.get(key)
        if isinstance(old, dict) and isinstance(value, dict):
            merged[key] = merge(old, value)
        else:
            merged[key] = value
    return merged


def _key(key: str) -> str:
    return key if _BARE_KEY.fullmatch(key) else _string(key)


def _string(text: str) -> str:
    # JSON's escapes are TOML's
    return json.dumps(text, ensure_ascii=False).replace("\x7f", _DEL_ESCAPE)


def _value(value: Any) -> str:
    """VALUE as an inline TOML value."""
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, str):
        return _string(value)
    if isinstance(value, int):
        return str(value)
    if isinstance(value, float):
        if math.isnan(value):
            return "nan"
        if math.isinf(value):
            return "inf" if value > 0 else "-inf"
        return repr(value)
    if isinstance(value, (datetime.datetime, datetime.date, datetime.time)):
        return value.isoformat()
    if isinstance(value, list):
        return "[" + ", ".join(_value(v) for v in value) + "]"
    if isinstance(value, dict):
        pairs = ", ".join(f"{_key(k)} = {_value(v)}" for k, v in value.items())
        return "{" + pairs + "}"
    raise TypeError(f"no TOML form for {value!r}")


def _array_of_tables(value: Any) -> bool:
    return (
        isinstance(value, list)
        and bool(value)
        and all(isinstance(v, dict) for v in value)
    )


def dumps(table: Table) -> str:
    """Return TABLE as TOML: each table's plain keys, then its subtables,
    then its arrays of tables."""
    lines: list[str] = []
    _dump(table, [], lines, array=False)
    return "\n".join(lines) + "\n" if lines else ""


def _dump(table: Table, path: list[str], lines: list[str], *, array: bool) -> None:
    plain = [
        (k, v)
        for k, v in table.items()
        if not isinstance(v, dict) and not _array_of_tables(v)
    ]
    tables = [(k, v) for k, v in table.items() if isinstance(v, dict)]
    arrays = [(k, v) for k, v in table.items() if _array_of_tables(v)]
    # A table holding only tables needs no header of its own, an empty one
    # does, or it would be lost
    if array or (path and (plain or not (tables or arrays))):
        if lines:
            lines.append("")
        header = ".".join(_key(k) for k in path)
        lines.append(f"[[{header}]]" if array else f"[{header}]")
    lines.extend(f"{_key(k)} = {_value(v)}" for k, v in plain)
    for key, sub in tables:
        _dump(sub, [*path, key], lines, array=False)
    for key, items in arrays:
        for item in items:
            _dump(item, [*path, key], lines, array=True)


def merge_file(src: Path, dest: Path, home: str) -> None:
    """Merge the TOML file SRC into DEST, which is written whole, at once."""
    over = expand_home(tomllib.loads(src.read_text(encoding="utf-8")), home)
    base = tomllib.loads(dest.read_text(encoding="utf-8")) if dest.exists() else {}
    merged = merge(base, over)
    text = dumps(merged)
    if tomllib.loads(text) != merged:
        raise ValueError(f"{dest}: the merged TOML doesn't read back the same")
    dest.parent.mkdir(parents=True, exist_ok=True)
    mode = dest.stat().st_mode & 0o7777 if dest.exists() else 0o644
    fd, tmp = tempfile.mkstemp(dir=dest.parent, prefix=dest.name + ".")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as out:
            out.write(text)
        os.chmod(tmp, mode)
        os.replace(tmp, dest)
    except BaseException:
        Path(tmp).unlink(missing_ok=True)
        raise


def main(argv: list[str]) -> int:
    """Run as merge_toml.py SRC DEST."""
    if len(argv) != 3:
        print("usage: merge_toml.py SRC DEST", file=sys.stderr)
        return 2
    merge_file(Path(argv[1]), Path(argv[2]), str(Path.home()))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
