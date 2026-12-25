# Config repo

`./bootstrap.py --links` links each part into place, so the files under `~/.config`,
`~/.claude` (settings, CLAUDE.md, AGENTS.md, hooks, skills, subagents),
`~/.pi` and `~/.codex` (AGENTS.md, hooks) are symlinks into this repo:
editing them edits the repo, and a change to `agents/claude-settings.json`
applies to Claude Code's running session. pi's settings.json and Codex's config.toml
are merged instead, from `agents/pi/settings.json` and `agents/codex/config.toml`:
re-run `./bootstrap.py --links` after changing those.

# Checks
`./check.sh` runs them all in parallel, in about a second: run it before
reporting a task done. While working, run the narrowest one:
- Emacs, one test file per run:
  `/usr/bin/emacs -Q --batch -l doom/test/<name>-test.el -f ert-run-tests-batch-and-exit`
- Shell tests: `bash agents/test/agent-helper-test.sh`,
  `bash agents/test/push-guard-test.sh`, `bash agents/test/secrets-guard-test.sh`,
  `bash agents/test/codex-status-test.sh`, `bash agents/test/emacs-mcp-test.sh`,
  `bash agents/test/statusline-test.sh`,
  `bash firefox/test/policies-test.sh`, `bash desktop/test/hyprland-test.sh`,
  `bash system/org-backup/test/org-backup-test.sh`;
  they also cover the macOS paths, by stubbing macOS's tools
- Shell lint: `git ls-files '*.sh' agents/agent-helper | xargs shellcheck`
- pi: `node --test agents/pi/test/`
- Theme, in `theme/`: `pytest`, `ruff check .`, `ruff format --check .`,
  `mypy build.py test_build.py`; `theme/build.py --check` fails when an
  output is out of date
- document-project skill: `pytest` in `agents/skills/document-project/`
- The installer (`bootstrap.py`, `installer/`, with the TOML merge and the
  Codex config's tests): `python3 -m pytest installer`,
  `ruff check` and `ruff format --check` on `bootstrap.py installer`,
  `mypy --strict bootstrap.py installer`
- The architecture model: `python3 agents/skills/document-project/render.py check docs/architecture.json`

# Gotchas
- `emacs` in the shell is oh-my-zsh's emacsclient alias: batch runs need
  `/usr/bin/emacs`
- The theme outputs listed in `.gitignore` are written by `theme/build.py`
  from `theme/palettes/`: change those, never an output
- secrets-guard refuses any Bash command naming gpg, a `.gpg`/`.age` file
  or `org/secrets`, commit messages included: write the message to a file
  and `git commit -F` it. It follows `cd` and `-C` too, so in `~/org` the bare
  word `secrets` is refused
- No `.venv` here: ruff, mypy and pytest are the system ones
