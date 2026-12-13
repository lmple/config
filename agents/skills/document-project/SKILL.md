---
name: document-project
description: Document the project in the current directory for a reader new to it, as an architecture model (docs/architecture.json) drawn as clickable diagrams, an Org overview with a section per component, and sequence diagrams of the paths that matter. Use when the user asks to document a project, map its architecture, explain how it fits together, or update those docs after the code changed; or runs /document-project.
---

# Document a project

Write, or bring up to date, the docs that let someone understand a project
visually: what its parts are, how they connect, where to look in the code.
Everything goes in the project's `docs/›:

- `architecture.json›: the model. Components, the modules in each, the links
  between them with the line of code that proves each one. `render.py›
  (in this skill's directory) draws it: the SVGs below, and the clickable map
  in Emacs (`C-c o m›).
- `architecture.svg›, `architecture-<component>.svg›: drawn by `render.py›,
  never by hand.
- `architecture.org›: the overview, then a section per component.
- `flows.org› and its `flow-<name>.svg›: one to three sequence diagrams.

Never commit: end with the summary below, the user reviews and commits.
Don't touch other files in `docs/›. Docs aren't a behaviour change, so in a
project with `openspec/› they go in directly, with no OpenSpec change.

## 1. Full pass or update

Read `docs/architecture.json› if it exists.

- **No model**: a full pass, steps 2 to 6.
- **A model**: an update. List what changed since the commit it records,
  committed or not:

  ```sh
  git diff --name-only <commit>
  git ls-files --others --exclude-standard
  ```

  Re-read only those files, and the parts of the model and the docs they
  touch: a new or removed module, a link that appeared or went, evidence
  whose line moved. Then steps 4 to 6 for what changed. Nothing changed:
  say so and stop.

## 2. Read the project

Start from what it says about itself (README, the build file, the entry
points: `main›, the CLI, the server, the init file), then follow the code
from there. Read; don't guess from names. In a project with `openspec/›,
read `openspec/specs/›: the docs link to them, never restate them.

## 3. Decide the components

A component is a part a newcomer has to know about, with one role you can
say in one sentence. At most twelve: group smaller parts until it fits, a
map with thirty boxes explains nothing. Each internal component lists its
modules: the files or directories it is made of, each with its role.

Things the project uses but doesn't contain (a database, an API, another
program it drives) are **external** components: no modules. Mark the
components where execution starts (a CLI, a server, `main›) as **entry**.

## 4. Write the model

`docs/architecture.json›, exactly this shape (`render.py check› rejects any
other key):

```json
{
  "project": "demo",
  "commit": "<git rev-parse HEAD>",
  "summary": "One paragraph: what the project does, for whom.",
  "components": [
    {
      "id": "cli",
      "name": "CLI",
      "role": "Parses the command line and runs the work",
      "entry": true,
      "modules": [
        {"id": "main", "path": "src/cli.py", "role": "Entry point, flags"}
      ]
    },
    {"id": "db", "name": "Postgres", "role": "Stores results", "external": true}
  ],
  "links": [
    {"from": "cli/main", "to": "core/run", "kind": "calls",
     "evidence": "src/cli.py:42", "label": "runs a job"}
  ]
}
```

- `id›s: lowercase letters, digits and `-›. A link's end is a component
  (`core›) or a module (`core/run›). Link modules when you know which; a
  link between modules of two components also shows between the components.
- `kind›: `calls› (one runs the other), `data› (reads or writes the other's
  data, a file, a table), `events› (signals, hooks, messages, callbacks),
  `imports› (only depends on it). `label›: a few words, optional.
- `evidence›: `path:line› of the line that shows the link: the call, the
  import, the query, the hook added. **Open the file and read that line**
  before writing it down; a link without a line that proves it doesn't go
  in. Paths are relative to the project's root.
- `commit›: `git rev-parse HEAD›, even with uncommitted changes: the update
  diffs against it.

Then check it, and fix everything it reports until it passes:

```sh
<this skill's directory>/render.py check docs/architecture.json
```

## 5. Write the docs

**`docs/architecture.org›**:

```org
#+title: <Project>: architecture

<The summary, then how a request, a command or a build goes through the
parts, in a few sentences.>

[[file:architecture.svg]]

* <Component name>
:PROPERTIES:
:CUSTOM_ID: <component id>
:END:
[[file:architecture-<id>.svg]]

<Its role, then: where it starts (links), what it guarantees (invariants),
what surprises newcomers (pitfalls), the decisions behind it.>
```

- A section per internal component, in the model's order, with the
  `CUSTOM_ID› its id: the map in Emacs opens the docs there.
- Link code as `[[file:../src/cli.py::42][cli.py:42]]›, relative to `docs/›.
- Explain why, not what the code already says. No tutorial, no glossary,
  nothing the README covers: link it.
- A section longer than a screen moves to `docs/<id>.org›, linked from a
  short section that keeps the `CUSTOM_ID›.

**`docs/flows.org›**: the one to three paths that matter most (a request,
a command, a build, a save), each a heading with a sentence on when it
happens and a PlantUML sequence diagram whose participants are the model's
components:

```org
* Saving a result
#+begin_src plantuml :file flow-save.svg
skinparam backgroundColor transparent
skinparam defaultFontColor #768390
skinparam ArrowColor #8b949e
skinparam SequenceLifeLineBorderColor #8b949e
skinparam ParticipantBorderColor #8b949e
skinparam ParticipantBackgroundColor transparent
CLI -> Core: run(job)
Core -> Postgres: INSERT result
#+end_src

[[file:flow-save.svg]]
```

Render each one: pipe the block's body through `plantuml -tsvg -pipe› into
its `:file›, in `docs/›.

## 6. Draw, check, report

```sh
<this skill's directory>/render.py docs docs/architecture.json
```

It draws every SVG and removes those of components that are gone. Then end
with a summary for the user: full pass or update, the components (and what
changed in them), the files written, and anything you weren't sure of.
