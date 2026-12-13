"""Tests for render.py: the model's checks, its views and their drawing."""

from __future__ import annotations

import copy
import json
import shutil
from pathlib import Path
from typing import Any

import pytest

import render

# A small project: a CLI calling a core that writes to a database
FILES = {
    "src/cli.py": "import core\n\ncore.run()\n",
    "src/core.py": "def run():\n    save()\n\ndef save():\n    db.write()\n",
    "src/store.py": "class Store:\n    pass\n",
}

MODEL: dict[str, Any] = {
    "project": "demo",
    "commit": "abc1234",
    "summary": "A demo.",
    "components": [
        {
            "id": "cli",
            "name": "CLI",
            "role": "Parses the command line",
            "entry": True,
            "modules": [{"id": "main", "path": "src/cli.py", "role": "Entry point"}],
        },
        {
            "id": "core",
            "name": "Core",
            "role": "Does the work",
            "modules": [
                {"id": "run", "path": "src/core.py", "role": "The work"},
                {"id": "store", "path": "src/store.py", "role": "Keeps results"},
            ],
        },
        {"id": "db", "name": "Database", "role": "Postgres", "external": True},
    ],
    "links": [
        {
            "from": "cli/main",
            "to": "core/run",
            "kind": "calls",
            "evidence": "src/cli.py:3",
        },
        {
            "from": "core/run",
            "to": "core/store",
            "kind": "imports",
            "evidence": "src/core.py:1",
        },
        {
            "from": "core",
            "to": "db",
            "kind": "data",
            "label": "writes results",
            "evidence": "src/core.py:5",
        },
    ],
}


@pytest.fixture
def root(tmp_path: Path) -> Path:
    for name, text in FILES.items():
        path = tmp_path / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
    (tmp_path / "docs").mkdir()
    return tmp_path


def model(**changes: Any) -> dict[str, Any]:
    data = copy.deepcopy(MODEL)
    data.update(changes)
    return data


# Checking


def test_a_good_model_parses(root: Path) -> None:
    m = render.parse(MODEL, root)
    assert [c.id for c in m.components] == ["cli", "core", "db"]
    assert m.component("db").external and m.component("cli").entry
    assert m.links[2].label == "writes results"


def bad(data: Any, root: Path) -> list[str]:
    with pytest.raises(render.ModelError) as err:
        render.parse(data, root)
    return err.value.errors


def test_unknown_and_missing_keys(root: Path) -> None:
    data = model(extra=1)
    del data["summary"]
    assert bad(data, root) == ["model: missing 'summary'", "model: unknown key 'extra'"]


def test_every_error_is_reported_at_once(root: Path) -> None:
    data = model()
    data["components"][0]["modules"][0]["path"] = "src/gone.py"
    data["links"][0]["kind"] = "pokes"
    data["links"][1]["evidence"] = "src/core.py:99"
    data["links"][2]["to"] = "nowhere"
    errors = bad(data, root)
    assert "component cli/main: path src/gone.py doesn't exist" in errors
    assert any("kind 'pokes'" in e for e in errors)
    assert (
        "link core/run -> core/store: evidence src/core.py:99 is past the end (5 lines)"
        in errors
    )
    assert "link core -> nowhere: 'nowhere' isn't a component or module" in errors


@pytest.mark.parametrize(
    ("change", "error"),
    [
        (
            lambda d: d.update(commit="main"),
            "model: 'commit' must be a git commit hash",
        ),
        (
            lambda d: d["components"][2].update(
                modules=[{"id": "x", "path": "src/cli.py", "role": "r"}]
            ),
            "component db: an external component has no modules",
        ),
        (
            lambda d: d["components"][1].update(modules=[]),
            "component core: needs at least one module",
        ),
        (lambda d: d["components"][1].update(id="cli"), "component cli: defined twice"),
        (
            lambda d: d["components"][0].update(id="Bad Id"),
            "components[0]: id 'Bad Id' must be lowercase, digits and -",
        ),
        (
            lambda d: d["links"][0].update(to="cli/main"),
            "link cli/main -> cli/main: links a thing to itself",
        ),
        (
            lambda d: d["links"][0].update(evidence="src/cli.py"),
            "link cli/main -> core/run: evidence 'src/cli.py' isn't path:line",
        ),
        (
            lambda d: d["links"][0].update(evidence="src/nope.py:1"),
            "link cli/main -> core/run: evidence file src/nope.py doesn't exist",
        ),
        (
            lambda d: d["components"][0].update(entry="yes"),
            "component cli: 'entry' must be true or false",
        ),
    ],
)
def test_bad_models(root: Path, change: Any, error: str) -> None:
    data = model()
    change(data)
    assert error in bad(data, root)


def test_too_many_components(root: Path) -> None:
    data = model()
    data["components"] += [
        {"id": f"x{i}", "name": "X", "role": "r", "external": True} for i in range(10)
    ]
    assert "model: 13 components, more than 12: group them" in bad(data, root)


def test_load_reads_from_docs_and_rejects_bad_json(root: Path) -> None:
    path = root / "docs" / "architecture.json"
    path.write_text(json.dumps(MODEL))
    assert render.load(path).project == "demo"
    path.write_text("{")
    with pytest.raises(render.ModelError, match="not JSON"):
        render.load(path)


# Views


def test_overview_lifts_module_links_to_components(root: Path) -> None:
    view = render.overview(render.parse(MODEL, root))
    assert [n.id for n in view.nodes] == ["cli", "core", "db"]
    # cli/main -> core/run lifts to cli -> core; core/run -> core/store is
    # inside core, so it isn't shown
    assert [(e.source, e.target, e.kind) for e in view.edges] == [
        ("core", "db", "data"),
        ("cli", "core", "calls"),
    ]
    assert view.nodes[1].note == "2 modules" and view.nodes[2].note == "external"


def test_a_stated_component_link_wins_over_a_lifted_one(root: Path) -> None:
    data = model()
    data["links"].append(
        {
            "from": "cli",
            "to": "core",
            "kind": "calls",
            "label": "runs",
            "evidence": "src/cli.py:3",
        }
    )
    view = render.overview(render.parse(data, root))
    assert [e.label for e in view.edges if e.source == "cli"] == ["runs"]


def test_component_view_shows_modules_and_neighbours(root: Path) -> None:
    view = render.component_view(render.parse(MODEL, root), "core")
    assert [n.id for n in view.nodes] == ["core/run", "core/store", "cli", "db"]
    assert view.nodes[0].url == "file:src/core.py"
    assert view.nodes[2].url == "component:cli"
    assert [(e.source, e.target) for e in view.edges] == [
        ("cli", "core/run"),
        ("core/run", "core/store"),
        ("core/", "db"),  # from the frame
    ]


# Drawing


def test_dot_styles_and_links(root: Path) -> None:
    m = render.parse(MODEL, root)
    dot = render.to_dot(render.overview(m), render.DOCS_STYLE, clickable=True)
    # Top to bottom: a dozen components side by side made a long thin strip
    assert "rankdir=TB" in dot
    assert '"cli" [' in dot and "penwidth=2.5" in dot  # the entry point
    assert 'style="rounded,dashed"' in dot  # the external database
    assert "style=dashed penwidth=1.3" in dot  # data
    assert 'URL="evidence:src/core.py:5"' in dot and 'URL="component:core"' in dot
    assert "URL=" not in render.to_dot(
        render.overview(m), render.DOCS_STYLE, clickable=False
    )


def test_labels_are_escaped(root: Path) -> None:
    data = model()
    data["components"][0]["role"] = 'Reads <args> & "flags"'
    dot = render.to_dot(
        render.overview(render.parse(data, root)), render.DOCS_STYLE, True
    )
    assert "Reads &lt;args&gt; &amp; &quot;flags&quot;" in dot
    assert r'tooltip="Reads <args> & \"flags\""' in dot


def test_component_dot_draws_a_frame(root: Path) -> None:
    view = render.component_view(render.parse(MODEL, root), "core")
    dot = render.to_dot(view, render.DOCS_STYLE, clickable=True)
    assert 'subgraph "cluster_core"' in dot
    # Left to right: a component's few modules read along the chain of calls
    assert "rankdir=LR" in dot
    assert 'ltail="cluster_core"' in dot


needs_dot = pytest.mark.skipif(shutil.which("dot") is None, reason="Graphviz missing")


@needs_dot
def test_docs_writes_every_view_and_removes_stale_ones(root: Path) -> None:
    docs = root / "docs"
    (docs / "architecture-gone.svg").write_text("<svg/>")
    written = render.write_docs(render.parse(MODEL, root), docs)
    assert sorted(p.name for p in written) == [
        "architecture-cli.svg",
        "architecture-core.svg",
        "architecture.svg",
    ]
    assert not (docs / "architecture-gone.svg").exists()
    assert "<svg" in (docs / "architecture.svg").read_text()


@needs_dot
def test_draw_makes_a_clickable_map(root: Path) -> None:
    path = root / "docs" / "architecture.json"
    path.write_text(json.dumps(MODEL))
    svg, cmapx = root / "map.svg", root / "map.cmapx"
    code = render.main(
        [
            "draw",
            str(path),
            "--component",
            "core",
            "--color",
            "bg=#000000",
            "--font",
            "Mono",
            "--svg",
            str(svg),
            "--cmapx",
            str(cmapx),
        ]
    )
    assert code == 0
    areas = cmapx.read_text()
    for href in ("file:src/core.py", "component:cli", "evidence:src/cli.py:3"):
        assert f'href="{href}"' in areas
    assert "#000000" in svg.read_text()


def test_check_reports_on_stderr(
    root: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    path = root / "docs" / "architecture.json"
    path.write_text(json.dumps(model(commit="main")))
    assert render.main(["check", str(path)]) == 1
    assert "'commit' must be a git commit hash" in capsys.readouterr().err


def test_unknown_component_and_bad_color(root: Path) -> None:
    path = root / "docs" / "architecture.json"
    path.write_text(json.dumps(MODEL))
    assert render.main(["dot", str(path), "--component", "nope"]) == 1
    with pytest.raises(SystemExit):
        render.main(["dot", str(path), "--color", "sparkle=#fff"])
