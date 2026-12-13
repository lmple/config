#!/usr/bin/env python3
"""Draw a project's architecture model as Graphviz diagrams.

The document-project skill (SKILL.md, next to this file) has the agent write
docs/architecture.json: the project's components, the modules in each, and
the links between them, each link with the file:line that shows it. This
script is the only thing that draws it, so the docs' SVGs and Emacs's
clickable map (doom/lisp/project-map.el) always show the same model. It
refuses a model that breaks the schema or points at code that isn't there,
and draws nothing then.

  render.py check MODEL                 check the model, report every error
  render.py docs MODEL                  write the docs' SVGs next to MODEL
  render.py draw MODEL --svg F --cmapx F [--component ID] [--color K=V ...]
                                        draw one view for Emacs, clickable
  render.py dot MODEL [--component ID]  print one view's Graphviz source

Paths in the model are relative to the project's root, the directory
holding docs/, unless --root names another.
"""

from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
from collections.abc import Iterable, Mapping, Sequence
from dataclasses import dataclass, replace
from pathlib import Path
from typing import Any

MAX_COMPONENTS = 12
KINDS = ("calls", "data", "events", "imports")
SLUG = re.compile(r"[a-z0-9][a-z0-9-]*")
EVIDENCE = re.compile(r"(?P<path>[^:]+):(?P<line>[1-9][0-9]*)")
COMMIT = re.compile(r"[0-9a-f]{7,40}")
# A role wraps in its box at this many characters
ROLE_WIDTH = 34

TOP_KEYS = {"project", "commit", "summary", "components", "links"}
COMPONENT_KEYS = {"id", "name", "role", "external", "entry", "modules"}
MODULE_KEYS = {"id", "path", "role"}
LINK_KEYS = {"from", "to", "kind", "evidence", "label"}


class ModelError(Exception):
    """A model that can't be drawn, with every reason why."""

    def __init__(self, errors: Sequence[str]) -> None:
        super().__init__("\n".join(errors))
        self.errors = list(errors)


@dataclass(frozen=True)
class Module:
    id: str
    path: str
    role: str


@dataclass(frozen=True)
class Component:
    id: str
    name: str
    role: str
    external: bool
    entry: bool
    modules: tuple[Module, ...]


@dataclass(frozen=True)
class Link:
    source: str  # "component" or "component/module"
    target: str
    kind: str
    evidence: str  # "path:line"
    label: str


@dataclass(frozen=True)
class Model:
    project: str
    commit: str
    summary: str
    components: tuple[Component, ...]
    links: tuple[Link, ...]

    def component(self, cid: str) -> Component:
        """Return the component CID; the model was checked, so it exists."""
        return next(c for c in self.components if c.id == cid)


# Reading and checking


def _keys(where: str, data: Any, required: set[str], allowed: set[str]) -> list[str]:
    """Return the errors of DATA as an object with REQUIRED and ALLOWED keys."""
    if not isinstance(data, dict):
        return [f"{where}: must be an object"]
    missing = sorted(required - data.keys())
    unknown = sorted(data.keys() - allowed)
    return [f"{where}: missing {k!r}" for k in missing] + [
        f"{where}: unknown key {k!r}" for k in unknown
    ]


def _str(where: str, data: Mapping[str, Any], key: str) -> list[str]:
    value = data.get(key)
    if key in data and not (isinstance(value, str) and value.strip()):
        return [f"{where}: {key!r} must be a non-empty string"]
    return []


def _check_evidence(where: str, evidence: Any, root: Path) -> list[str]:
    """Return the errors of EVIDENCE, a "path:line" inside ROOT's files."""
    if not isinstance(evidence, str) or not (m := EVIDENCE.fullmatch(evidence)):
        return [f"{where}: evidence {evidence!r} isn't path:line"]
    path = root / m["path"]
    if not path.is_file():
        return [f"{where}: evidence file {m['path']} doesn't exist"]
    lines = len(path.read_text(errors="replace").splitlines())
    if int(m["line"]) > lines:
        return [f"{where}: evidence {evidence} is past the end ({lines} lines)"]
    return []


def check(data: Any, root: Path) -> list[str]:
    """Return every error of DATA as a model of the project at ROOT."""
    errors = _keys("model", data, TOP_KEYS, TOP_KEYS)
    if errors:
        return errors
    for key in ("project", "summary"):
        errors += _str("model", data, key)
    if not (isinstance(data["commit"], str) and COMMIT.fullmatch(data["commit"])):
        errors.append("model: 'commit' must be a git commit hash")
    components = data["components"]
    if not isinstance(components, list) or not components:
        return [*errors, "model: 'components' must be a non-empty list"]
    if len(components) > MAX_COMPONENTS:
        errors.append(
            f"model: {len(components)} components, more than {MAX_COMPONENTS}: "
            "group them"
        )
    endpoints: set[str] = set()
    for i, comp in enumerate(components):
        where = f"components[{i}]"
        comp_errors = _keys(where, comp, {"id", "name", "role"}, COMPONENT_KEYS)
        if comp_errors:
            errors += comp_errors
            continue
        cid = comp["id"]
        if not (isinstance(cid, str) and SLUG.fullmatch(cid)):
            errors.append(f"{where}: id {cid!r} must be lowercase, digits and -")
            continue
        where = f"component {cid}"
        if cid in endpoints:
            errors.append(f"{where}: defined twice")
        endpoints.add(cid)
        errors += _str(where, comp, "name") + _str(where, comp, "role")
        for flag in ("external", "entry"):
            if flag in comp and not isinstance(comp[flag], bool):
                errors.append(f"{where}: {flag!r} must be true or false")
        modules = comp.get("modules", [])
        if not isinstance(modules, list):
            errors.append(f"{where}: 'modules' must be a list")
            continue
        if comp.get("external") and modules:
            errors.append(f"{where}: an external component has no modules")
        if not comp.get("external") and not modules:
            errors.append(f"{where}: needs at least one module")
        seen: set[str] = set()
        for j, mod in enumerate(modules):
            mwhere = f"{where}, modules[{j}]"
            mod_errors = _keys(mwhere, mod, MODULE_KEYS, MODULE_KEYS)
            if mod_errors:
                errors += mod_errors
                continue
            mid = mod["id"]
            if not (isinstance(mid, str) and SLUG.fullmatch(mid)):
                errors.append(f"{mwhere}: id {mid!r} must be lowercase, digits and -")
                continue
            if mid in seen:
                errors.append(f"{where}: module {mid} defined twice")
            seen.add(mid)
            endpoints.add(f"{cid}/{mid}")
            errors += _str(mwhere, mod, "role") + _str(mwhere, mod, "path")
            if isinstance(mod["path"], str) and not (root / mod["path"]).exists():
                errors.append(f"{where}/{mid}: path {mod['path']} doesn't exist")
    links = data["links"]
    if not isinstance(links, list):
        return [*errors, "model: 'links' must be a list"]
    for i, link in enumerate(links):
        where = f"links[{i}]"
        link_errors = _keys(where, link, LINK_KEYS - {"label"}, LINK_KEYS)
        if link_errors:
            errors += link_errors
            continue
        where = f"link {link['from']} -> {link['to']}"
        for end in ("from", "to"):
            if link[end] not in endpoints:
                errors.append(f"{where}: {link[end]!r} isn't a component or module")
        if link["from"] == link["to"]:
            errors.append(f"{where}: links a thing to itself")
        if link["kind"] not in KINDS:
            errors.append(f"{where}: kind {link['kind']!r} isn't one of {KINDS}")
        errors += _str(where, link, "label")
        errors += _check_evidence(where, link["evidence"], root)
    return errors


def parse(data: Any, root: Path) -> Model:
    """Return DATA as a model of the project at ROOT, or raise ModelError."""
    if errors := check(data, root):
        raise ModelError(errors)
    return Model(
        project=data["project"],
        commit=data["commit"],
        summary=data["summary"],
        components=tuple(
            Component(
                id=c["id"],
                name=c["name"],
                role=c["role"],
                external=c.get("external", False),
                entry=c.get("entry", False),
                modules=tuple(
                    Module(m["id"], m["path"], m["role"]) for m in c.get("modules", [])
                ),
            )
            for c in data["components"]
        ),
        links=tuple(
            Link(x["from"], x["to"], x["kind"], x["evidence"], x.get("label", ""))
            for x in data["links"]
        ),
    )


def load(path: Path, root: Path | None = None) -> Model:
    """Read the model at PATH, of the project at ROOT (PATH's grandparent)."""
    try:
        data = json.loads(path.read_text())
    except json.JSONDecodeError as err:
        raise ModelError([f"{path}: not JSON: {err}"]) from err
    return parse(data, root or path.resolve().parent.parent)


# Views: what one diagram shows


@dataclass(frozen=True)
class Node:
    id: str
    title: str
    role: str
    note: str  # a third line: a component's module count, a module's path
    url: str
    external: bool = False
    entry: bool = False


@dataclass(frozen=True)
class Edge:
    source: str
    target: str
    kind: str
    label: str
    evidence: str


@dataclass(frozen=True)
class View:
    name: str
    nodes: tuple[Node, ...]
    edges: tuple[Edge, ...]
    # The component whose modules are shown, drawn as a frame around them
    focus: Component | None = None


def _component_node(comp: Component) -> Node:
    count = len(comp.modules)
    return Node(
        id=comp.id,
        title=comp.name,
        role=comp.role,
        note="external" if comp.external else f"{count} module{'s' * (count != 1)}",
        url=f"component:{comp.id}",
        external=comp.external,
        entry=comp.entry,
    )


def _dedupe(edges: Iterable[Edge]) -> tuple[Edge, ...]:
    """Return EDGES without repeats of the same ends and kind, firsts kept."""
    seen: dict[tuple[str, str, str], Edge] = {}
    for edge in edges:
        seen.setdefault((edge.source, edge.target, edge.kind), edge)
    return tuple(seen.values())


def overview(model: Model) -> View:
    """Return the components and their links, module links lifted to them.

    A link between modules of two components shows as one between the
    components; a link the model states between components wins over it.
    """
    owner = {
        end: end.split("/")[0]
        for link in model.links
        for end in (link.source, link.target)
    }
    stated = [x for x in model.links if "/" not in x.source and "/" not in x.target]
    lifted = [
        x
        for x in model.links
        if ("/" in x.source or "/" in x.target) and owner[x.source] != owner[x.target]
    ]
    return View(
        name="architecture",
        nodes=tuple(_component_node(c) for c in model.components),
        edges=_dedupe(
            Edge(owner[x.source], owner[x.target], x.kind, x.label, x.evidence)
            for x in (*stated, *lifted)
        ),
    )


def component_view(model: Model, cid: str) -> View:
    """Return CID's modules, the components they link with, and the links.

    A link to or from CID itself is drawn from its frame, a link to another
    component's module to that component.
    """
    comp = model.component(cid)

    def place(end: str) -> str:
        owner, _, module = end.partition("/")
        if owner != cid:
            return owner
        return end if module else f"{cid}/"  # the frame

    edges = _dedupe(
        Edge(place(x.source), place(x.target), x.kind, x.label, x.evidence)
        for x in model.links
        if cid in (x.source.split("/")[0], x.target.split("/")[0])
        and place(x.source) != place(x.target)
    )
    neighbours = {e for edge in edges for e in (edge.source, edge.target)} - {
        f"{cid}/",
        *(f"{cid}/{m.id}" for m in comp.modules),
    }
    return View(
        name=f"architecture-{cid}",
        nodes=(
            *(
                Node(
                    id=f"{cid}/{m.id}",
                    title=m.id,
                    role=m.role,
                    note=m.path,
                    url=f"file:{m.path}",
                )
                for m in comp.modules
            ),
            *(_component_node(c) for c in model.components if c.id in neighbours),
        ),
        edges=edges,
        focus=comp,
    )


# Graphviz


@dataclass(frozen=True)
class Style:
    """The colours and font of a diagram."""

    bg: str
    fg: str
    dim: str
    line: str
    border: str
    surface: str
    accent: str
    font: str


# For the docs: no background, mid greys, readable on GitHub light and dark
DOCS_STYLE = Style(
    bg="transparent",
    fg="#768390",
    dim="#8b949e",
    line="#8b949e",
    border="#8b949e",
    surface="transparent",
    accent="#d0614c",
    font="Helvetica,Arial,sans-serif",
)

EDGE_STYLE = {
    "calls": "style=solid penwidth=1.3",
    "data": "style=dashed penwidth=1.3",
    "events": "style=dotted penwidth=1.6",
    "imports": "style=solid penwidth=0.7 arrowsize=0.6",
}


def _q(text: str) -> str:
    """Return TEXT as a quoted Graphviz string."""
    return '"' + text.replace("\\", "\\\\").replace('"', '\\"') + '"'


def _html(text: str) -> str:
    """Return TEXT escaped for a Graphviz HTML label."""
    return (
        text.replace("&", "&amp;")
        .replace("<", "&lt;")
        .replace(">", "&gt;")
        .replace('"', "&quot;")
    )


def _wrap(text: str, width: int = ROLE_WIDTH) -> list[str]:
    lines: list[str] = []
    for word in text.split():
        if lines and len(lines[-1]) + 1 + len(word) <= width:
            lines[-1] += " " + word
        else:
            lines.append(word)
    return lines


def _label(node: Node, style: Style) -> str:
    small = f'<font point-size="9" color="{style.dim}">'
    role = "<br/>".join(small + _html(line) + "</font>" for line in _wrap(node.role))
    return (
        f"<<b>{_html(node.title)}</b><br/>{role}<br/>"
        f'<font point-size="8" color="{style.dim}"><i>{_html(node.note)}</i></font>>'
    )


def to_dot(view: View, style: Style, clickable: bool) -> str:
    """Return VIEW as Graphviz source in STYLE, with links when CLICKABLE."""

    def attrs(*parts: str) -> str:
        return " ".join(p for p in parts if p)

    def link(url: str) -> str:
        return f"URL={_q(url)}" if clickable else ""

    out = [
        f"digraph {_q(view.name)} {{",
        # The overview top to bottom: a dozen components side by side make a
        # strip too long to read; a component's few modules read left to right
        f"  graph [rankdir={'LR' if view.focus else 'TB'} bgcolor={_q(style.bg)}"
        f" fontname={_q(style.font)}"
        f" fontcolor={_q(style.fg)} nodesep=0.35 ranksep=0.7 pad=0.2"
        f" compound=true]",
        f'  node [shape=box style="rounded,filled" fontname={_q(style.font)}'
        f" fontsize=11 fontcolor={_q(style.fg)} color={_q(style.border)}"
        f' fillcolor={_q(style.surface)} margin="0.15,0.08"]',
        f"  edge [fontname={_q(style.font)} fontsize=9 fontcolor={_q(style.dim)}"
        f" color={_q(style.line)} arrowsize=0.7]",
    ]
    focus_ids = (
        {f"{view.focus.id}/{m.id}" for m in view.focus.modules} if view.focus else set()
    )

    def node_line(node: Node) -> str:
        if node.external:
            look = f'style="rounded,dashed" color={_q(style.dim)} fontcolor={_q(style.dim)}'
        elif node.entry:
            look = f"penwidth=2.5 color={_q(style.accent)}"
        else:
            look = ""
        return (
            f"  {_q(node.id)} ["
            + attrs(
                f"label={_label(node, style)}",
                look,
                link(node.url),
                f"tooltip={_q(node.role)}",
            )
            + "]"
        )

    if view.focus:
        out += [
            f"  subgraph {_q('cluster_' + view.focus.id)} {{",
            f"    graph [label={_q(view.focus.name)} style=rounded color={_q(style.accent)}"
            f" fontsize=12 {link('component:' + view.focus.id)}"
            f" tooltip={_q(view.focus.role)}]",
        ]
        out += ["  " + node_line(n) for n in view.nodes if n.id in focus_ids]
        out.append("  }")
    out += [node_line(n) for n in view.nodes if n.id not in focus_ids]

    anchor = next(iter(sorted(focus_ids)), "")
    for edge in view.edges:
        ends = []
        source, target = edge.source, edge.target
        # The focus component's own links leave or reach its frame
        if view.focus and source == f"{view.focus.id}/":
            source, ends = anchor, [f"ltail={_q('cluster_' + view.focus.id)}"]
        if view.focus and target == f"{view.focus.id}/":
            target, ends = anchor, [*ends, f"lhead={_q('cluster_' + view.focus.id)}"]
        colour = f"color={_q(style.dim)}" if edge.kind == "imports" else ""
        out.append(
            f"  {_q(source)} -> {_q(target)} ["
            + attrs(
                EDGE_STYLE[edge.kind],
                colour,
                f"label={_q(edge.label)}" if edge.label else "",
                link("evidence:" + edge.evidence),
                f"tooltip={_q(f'{edge.kind}: {edge.label or edge.evidence} ({edge.evidence})')}",
                *ends,
            )
            + "]"
        )
    out.append("}")
    return "\n".join(out) + "\n"


def run_dot(source: str, outputs: Mapping[str, Path]) -> None:
    """Render SOURCE with Graphviz to each format -> path in OUTPUTS."""
    args = ["dot"]
    for fmt, path in outputs.items():
        args += [f"-T{fmt}", "-o", str(path)]
    subprocess.run(args, input=source, text=True, check=True)


def views(model: Model) -> list[View]:
    """Return every view of MODEL: the overview, then each component's."""
    return [overview(model)] + [
        component_view(model, c.id) for c in model.components if not c.external
    ]


def write_docs(model: Model, docs: Path) -> list[Path]:
    """Write every view of MODEL as an SVG in DOCS, and remove stale ones.

    Returns the files written.
    """
    written = []
    for view in views(model):
        path = docs / f"{view.name}.svg"
        run_dot(to_dot(view, DOCS_STYLE, clickable=False), {"svg": path})
        written.append(path)
    for stale in set(docs.glob("architecture-*.svg")) - set(written):
        stale.unlink()
    return written


def _style(colors: Sequence[str], font: str | None) -> Style:
    """Return DOCS_STYLE with COLORS ("key=value") and FONT over it."""
    fields = {}
    for pair in colors:
        key, sep, value = pair.partition("=")
        if not sep or key not in Style.__dataclass_fields__ or key == "font":
            raise SystemExit(f"render.py: bad --color {pair!r}")
        fields[key] = value
    if font:
        fields["font"] = font
    return replace(DOCS_STYLE, **fields)


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=(__doc__ or "").split("\n")[0])
    sub = parser.add_subparsers(dest="command", required=True)
    for name in ("check", "docs", "draw", "dot"):
        cmd = sub.add_parser(name)
        cmd.add_argument("model", type=Path)
        cmd.add_argument("--root", type=Path)
        if name in ("draw", "dot"):
            cmd.add_argument("--component")
            cmd.add_argument("--color", action="append", default=[])
            cmd.add_argument("--font")
        if name == "draw":
            cmd.add_argument("--svg", type=Path, required=True)
            cmd.add_argument("--cmapx", type=Path, required=True)
    args = parser.parse_args(argv)
    try:
        model = load(args.model, args.root)
    except ModelError as err:
        for error in err.errors:
            print(f"{args.model}: {error}", file=sys.stderr)
        return 1
    if args.command == "check":
        return 0
    if args.command == "docs":
        for path in write_docs(model, args.model.parent):
            print(path)
        return 0
    if args.component and args.component not in {c.id for c in model.components}:
        print(f"render.py: no component {args.component!r}", file=sys.stderr)
        return 1
    view = component_view(model, args.component) if args.component else overview(model)
    if args.command == "dot":
        print(to_dot(view, _style(args.color, args.font), clickable=True), end="")
        return 0
    run_dot(
        to_dot(view, _style(args.color, args.font), clickable=True),
        {"svg": args.svg, "cmapx": args.cmapx},
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
