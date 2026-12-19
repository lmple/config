# Config repo

`install.sh` links each part into place, so the files under `~/.config`,
`~/.claude` (settings, CLAUDE.md, AGENTS.md, hooks, skills, subagents) and
`~/.pi` are symlinks into this repo: editing them edits the repo, and a
change to `agents/claude-settings.json` applies to the running session.

# Checks
- Emacs, one test file per run:
  `/usr/bin/emacs -Q --batch -l doom/test/<name>-test.el -f ert-run-tests-batch-and-exit`
- Shell tests: `bash doom/test/agents-sh-test.sh`, and each
  `agents/test/*-test.sh` and `zellij/test/*-test.sh`; they also cover the
  macOS paths, by stubbing macOS's tools
- Shell lint: `git ls-files '*.sh' agents/agent-helper | xargs shellcheck`
- pi: `node --test pi/test/`
- Theme, in `theme/`: `pytest`, `ruff check .`, `ruff format --check .`,
  `mypy build.py test_build.py`; `theme/build.py --check` fails when an
  output is out of date
- document-project skill: `pytest` in `agents/skills/document-project/`

# Gotchas
- `emacs` in the shell is oh-my-zsh's emacsclient alias: batch runs need
  `/usr/bin/emacs`
- The theme outputs listed in `.gitignore` are written by `theme/build.py`
  from `theme/palettes/`: change those, never an output
- secrets-guard refuses any Bash command naming gpg, a `.gpg`/`.age` file
  or `org/secrets`, commit messages included: write the message to a file
  and `git commit -F` it
- No `.venv` here: ruff, mypy and pytest are the system ones
