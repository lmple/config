# config

One person's machine as code: Hyprland, the terminal (Ghostty, zsh),
Doom Emacs as the dashboard for coding agents (Claude Code, pi, Codex), and one
palette for all of it. Written for me. How it fits together:
[docs/architecture.org](docs/architecture.org); one-time setup:
[docs/setup.org](docs/setup.org).

## Setup

```sh
./install.sh                  # symlink the configs into ~ and ~/.config
./deps.sh                     # packages, Node, coding agents, Lean, Quint, ... (WSL settings on WSL2)
./deps.sh --skip-base --doom  # Doom Emacs, once ~/.config/doom points here
```

`deps.sh` knows Arch/EndeavourOS/Manjaro, Ubuntu 26.04, Debian 13 and macOS
([macOS](#macos)), and is safe to re-run. `--dry-run` prints the commands,
`--help` lists the flags:

| Flag | Adds |
| --- | --- |
| `--heavy` | TeX Live, LanguageTool (Arch), PlantUML: several GB |
| `--firewall` | ufw: deny inbound, allow outbound (Linux) |
| `--clamav` | ClamAV (about 1 GB of RAM); `clamdscan --multiscan --fdpass <path>` (Linux) |
| `--llama` | llama.cpp, see [Local LLM](#local-llm) (Linux) |
| `--hyprland` | Hyprland, Waybar, hyprlock/hypridle, wofi, mako… (Arch) |
| `--greeter` | greetd + tuigreet instead of SDDM (Arch), see [docs/setup.org](docs/setup.org#login-screen) |
| `--doom` | Doom Emacs + `doom install` |

Then the per-machine steps in [docs/setup.org](docs/setup.org): Claude Code,
pi's Copilot login, Codex's login, the local LLM, the second brain, secrets,
WSL2.

## Emacs

- Per-machine extras, outside git: `~/.extra_config` (zsh),
  `doom/extra_packages.el`, `doom/extra_config.el` (loaded last).
- After a pull that changes `doom/packages.el` or `doom/init.el`, or an
  Emacs upgrade: `doom sync`, then restart the daemon. After a PATH change:
  `doom sync --env`.
- A file of `doom/lisp/` that fails to load shows in `*Warnings*`; the
  others still load. A frame that opens blank and closes:
  `emacs --fg-daemon` in a terminal prints why.
- `C-c o s`: a workspace for a host of `~/.ssh/config`, Dired over TRAMP
  and a logged-in shell.

## Agents in Emacs

| Key | Does |
| --- | --- |
| `C-c p p` | open a project: file picker, then the agent to start (RET: claude; or pi-local, pi, codex: those two where they have a login), a shell, treemacs and the agents list |
| `C-c p P` | the same without the agent and the shell |
| `C-c w R` | put the workspace's windows back as they were (`C-c w u` undoes) |
| `C-c o a` | the agents list (also below treemacs in every workspace) |
| `C-c o n`, or a click on the mode-line count | jump to the next agent that waits for you |
| `C-c o c` | Claude's claude-code-ide menu; `M-x claude-code-ide` starts another Claude |
| `C-c o T` | a new project terminal |

In the agents list: RET jumps to an agent (on a project's heading, opens magit
there), `n`/`p` move, `g` refreshes, `k` drops an undelivered helper report.
Tags: `[WAIT]` for you, `[DONE]`, `[FAIL]`, `[ RUN]`, `[IDLE]`. A project's
heading shows what is left to review: `CONFIG 3 changed · 2 unpushed`.

Under its summary, the plans' usage, with when the 5-hour window resets:
`Claude 5h 34% ↻21:40 · 7d 12%   Codex 5h 77% ↻01:41 · 7d 12%` (Claude's
once a session has replied). The mode line shows each agent's fullest
window, `C 34% X 77%`: orange above 80%, red above 95%, and a popup when a
window passes 90%.

An agent that waits for you, finishes or fails while you look elsewhere
raises a desktop popup for 5 s (on macOS too, not on WSL); a click opens
its buffer. An agent's Elisp waiting for your approval keeps its popup
until you answer.

The agent menu is `my/project-agents` (`doom/lisp/terminals.el`); the one
offered first is `my/project-agent`, per machine in `extra_config.el`.

### Reviewing an agent's work

In any magit diff (unstaged, staged, a commit's), comment on lines as on a
pull request, then send the comments to the agent in one message:

| Key | |
|---|---|
| `C-c l c` | comment on the line at point, or edit its comment |
| `C-c l k` | delete the comment at point |
| `C-c l l` | go to a pending comment; `C-u C-c l l` shows the last review sent |
| `C-c l s` | send the review, with an optional note |

It goes to the agent working in the repository (asking which, if several),
and waits while it is busy. Pending comments survive a restart.

### Helpers that report back

`agent-helper start [--read-only] claude|pi|pi-local|codex "TASK"` hands a task to a
headless helper; its report comes back into the input of the agent that
started it. The agents know it from `agents/AGENTS.md`. Emacs runs the
helpers: RET on a helper's row shows its output, and a helper stops with
Emacs (`k` then drops it). Killing a workspace (`C-c w k`) stops and drops
its helpers; their reports that came back already stay.

### Emacs tools for the agents

Claude Code, pi and gptel can look up, read and debug the running Emacs
(`doom/lisp/emacs-tools.el`, MCP server `emacs`). `eval_elisp` shows the
code in `*AI eval*` and runs it only once you type `yes`; every request goes
to `*AI eval log*`.

## Agent setup

- Rules for every agent: `agents/AGENTS.md` (Claude reads it through
  `agents/CLAUDE.md`); `./check.sh` runs this repo's checks, listed in
  `CLAUDE.md`. A project's
  own rules go in its `AGENTS.md` or `CLAUDE.md`.
- Claude Code's settings are `agents/claude-settings.json`, which Claude
  Code writes to as well: check `git diff`. The repo is public: keys go in
  `~/.extra_config`.
- Every `git push` asks first; the secrets hook blocks `~/org/secrets`,
  encrypted files and credential paths.
- Codex: `agents/codex/config.toml`, merged into `~/.codex/config.toml` by
  `install.sh` (re-run it after a change), and its hooks in
  `agents/codex/hooks.json`: secrets, and its state for the agents list.
  Its sandbox can't read the credential paths; a push, which needs the
  network, asks first. Login:
  [setup](docs/setup.org#codex).
- No telemetry from any agent: Claude Code's metrics, error reports, surveys
  and `/feedback` (`env` in `agents/claude-settings.json`), pi's analytics
  (`pi/settings.json`), Codex's metrics, OpenTelemetry and `/feedback`
  (`agents/codex/config.toml`).
- `implementer` (`agents/subagents/`, on Sonnet) takes small, fully
  specified tasks from the main session.
- The status line (`agents/statusline.sh`) shows the context used and the
  plan's limits: `/clear` when the context climbs.
- `lean-lsp`: proof goals and diagnostics without a full `lake build`.

### Code Mode

Claude Code runs in Code Mode: it writes JavaScript that makes several tool
calls in one step, each still checked by the permission rules and hooks.
`Ctrl+O` shows the code. Where it can't run, the session says so and uses the
ordinary tools. See [Code Mode](https://code.claude.com/docs/en/code-mode).

## pi

| Command | Runs |
| --- | --- |
| `pi-local` | pi on the local model, file tools only, edits asked first (`pi/local.sh`, `pi/guard.ts`) |
| `pi` | pi on the machine's cloud provider: Copilot at work ([setup](docs/setup.org#pi-on-a-cloud-model)) |

| In pi | |
| --- | --- |
| `Shift+Tab`, `/plan` | read-only plan mode, then a numbered plan to approve; `/plan-steps` its progress |
| `Alt+T` | cycle the thinking level |
| `/todos` | the model's todo list |
| `/implement`, `/scout-and-plan`, `/implement-and-review` | workflows over the subagents (scout, planner, reviewer, worker) |

Every pi loads `pi/extensions/`: the secrets rules, a confirmation before
risky shell commands, status for the agents list, plan mode, todos, subagents.
The `worker` subagent runs on a cheaper model (`model:` in
`pi/agents/worker.md`). Web access is pi-web-access (`web_search`,
`fetch_content`), not in pi-local. Don't `/login llama.cpp`: a stored key
wins over the key file.

## macOS

Untested on a Mac so far. On Apple Silicon (macOS 15+), `./deps.sh` installs
Homebrew if it's missing, then the same base set as on Arch where macOS has
it. The Linux desktop (Hyprland, Waybar, mako, the login screen), the local
LLM, ufw, ClamAV and the notes' hourly backup stay Linux only: their flags
skip with a warning.

- Homebrew's installer asks for sudo and installs the Xcode Command Line
  Tools first.
- Emacs is emacs-plus's app (cask `emacs-plus-app`) in `/Applications`.
  Cmd is Super, the left Option Meta; the right Option types characters
  (`{ [ | ~` on a French keyboard).
- The agents' alerts are macOS notifications.
- Firefox comes from Homebrew. Its policies (the capture bookmarks) go
  inside `Firefox.app`: rerun `./deps.sh` if an update removes them.
- Ghostty also reads `ghostty/macos.ghostty`: font size 14, a title bar,
  the left Option as Alt.
- After switching palettes, restart Ghostty and Emacs.

## Local LLM

A `llama-server` on port 9091 serves the models of the machine's presets file,
one in VRAM at a time; gptel and pi-local use it.

| File | GPU | Models |
| --- | --- | --- |
| `llama/home.ini` | 8 GB | `gemma-4-26b-a4b` (default), `gemma-4-12b` |
| `llama/work.ini` | 24 GB | `qwen4-35b-a3b` (default), `gemma-4-26b-a4b`, `qwen3-coder-30b`, `gemma-4-31b` |

| Task | Command (`@work` at work) |
| --- | --- |
| State, logs | `systemctl --user status llama-server@home`, `journalctl --user -u llama-server@home -f` |
| Reload the presets | `systemctl --user restart llama-server@home` |
| Free the GPU | `systemctl --user stop llama-server@home` |

`home.ini`'s model frees the GPU after 5 idle minutes, so suspend stays fast;
the next request reloads it. Setup and adding a model:
[docs/setup.org](docs/setup.org#local-llm).

gptel's reading tools run without asking; the writing ones (`write_file`,
`remember`, `add_to_daily_note`, `create_note`) wait for `C-c C-c` or
`C-c C-k`. No tool reaches remote paths, encrypted files or credentials,
except the secrets, read by the local model only.

## Second brain

org-roam notes under `~/org/roam`, on each machine (`doom/lisp/notes.el`).

| Key | |
| --- | --- |
| `C-c n r d n` | today's note: `t` a thought, `m` a meeting (its actions are TODOs) |
| `C-c n r d t` | open today's note |
| `C-c n r n`, `C-c n r f` | capture or find a note: `n` note, `p` person, `j` project |
| `C-c n r i`, `C-c n r r` | link a note here; its backlinks |
| `C-c n a` | the agenda, over `~/org` and the notes |
| `M-x my/notes-search` | search the notes by meaning |
| Firefox bookmark "Note this page" | the page's own note, made the first time, the selection quoted |
| Firefox bookmark "Clip to today" | a link to the page in today's note, the selection quoted |

- gptel adds to today's note or creates one when asked, and remembers facts
  across chats in `~/org/memory.org` (yours to edit; past 6000 characters it
  stops remembering until you prune it).
- Search by meaning covers `~/org` and `MY_NOTES_DIR` (or `~/notes`), never
  the secrets; `M-x my/notes-index` updates the index, and deleting
  `~/.config/emacs/.local/cache/notes-index.sqlite` rebuilds it.
- `org-backup` commits and pushes `~/org`, hourly by a timer; failures go to
  `journalctl --user --unit org-backup` and a notification.
- At work, `(setq my/notes-mcp-search t)` in `doom/extra_config.el` lets
  Claude Code and pi search the notes, read only.

Setup: [docs/setup.org](docs/setup.org#second-brain).

## Secrets

Confidential notes go in `~/org/secrets`, one `NAME.org.gpg` each, encrypted
to the machine's key on save (`C-x C-f ~/org/secrets/NAME.org.gpg`). Only the
local model reads them: in a gptel chat on llama-cpp, ask about them.
Claude Code, cloud pi, Codex, org-roam and the Emacs tools are kept out. gpg-agent
forgets the passphrase 10 minutes after its last use.

Not covered: the system clipboard, a note's moments decrypted in `/tmp` (RAM
here), minibuffer history, a saved gptel chat, and a Bash command built to
hide what it reads.

Setup and restoring a key: [docs/setup.org](docs/setup.org#secrets).

## Project docs and map

`/document-project` (pi: `/skill:document-project`) writes or updates the
project's `docs/`: a model of its components, an overview and sequence
diagrams. It never commits. `C-c o m` shows the map beside the code:

| Key | |
| --- | --- |
| click, `TAB`/`S-TAB`, `RET` | open a component, a module's file, a link's line |
| `^` or `l`, `d`, `g` | back to the overview; its docs; redraw |
| `+`, `-`, `0` | zoom; fit the window |

Its header says how many files changed since the map: time to run the skill
again.

## Terminals and restarts

Emacs's terminals, and the agents in them, end with Emacs; the agents pick
up their conversations again. `C-c w l` (RET on the file it offers) opens
again the workspaces saved when Emacs last exited, with their terminals:
each agent on its latest conversation, ssh logged in again. It closes the
workspaces the file doesn't have.

| Where | After an Emacs restart |
| --- | --- |
| A project's agent and shell (`C-c p p`) | `C-c p p` again: the agent continues the project's latest conversation (Codex: its latest interactive one) |
| `main` and `org` shells | opened again at start |
| Ghostty (`Super Return`) | unaffected: it runs outside Emacs |
| `C-c o s` ssh shells | `C-c o s` again, a new login |

- `C-c w k` kills a workspace, its treemacs tree and the terminals opened in
  it, agents included; Emacs asks first for each agent still running.
- `C-c o u` picks a URL in the buffer, a wrapped one whole.
- Ghostty has its own tabs and splits; run `tmux` by hand for a session that
  must outlive its window. Inside Emacs, `C-c`, `C-x` and `C-h` stay with Emacs.

## Firefox

`firefox/user.js` turns off telemetry, studies, crash reports, Pocket,
sponsored content and recommendations. `install.sh` links it into the
profile Firefox opens; on a new machine, start Firefox once, then re-run
`install.sh`. A line taken out of `user.js` keeps its value until reset in
`about:config`.

## Hyprland desktop

A session beside Plasma, picked at the login screen.

| Want | Key or click |
| --- | --- |
| Terminal, files (dirvish), COSMIC Files | `Super Return`, `Super E`, `Super Shift E` |
| Emacs, Firefox, launcher | `Super C`, `Super B`, `Super P` or `Super Space` |
| Lock; power menu | `Super L` (also after 10 min idle); `Super Escape` |
| Next / previous window | `Alt Tab` / `Alt Shift Tab` |
| Focus, move, resize | `Super` + arrows, `Super Shift` + `hjkl`, `Super Alt` + `hjkl` |
| Workspace 1-10, send a window to 1-5 | `Super 1`..`0`, `Super Shift 1`..`5` |
| Wifi, power profile, brightness | click the bar's pills (brightness: also scroll, or `Fn F5`/`F6`) |
| Screenshot of a region | `Print` or `Super Shift S`; into an org file: `M-x org-download-screenshot` |
| Quit Hyprland, without asking | `Super M` |

- Wallpaper: `ln -sf <image> ~/Pictures/wallpaper.jpg`, then
  `pkill hyprpaper; hyprpaper &`.
- Caps Lock is a second Ctrl. The screens turn off after 30 min idle, the
  machine suspends after 1 h.
- `Hyprland --verify-config -c hypr/hyprland.lua` checks the config.

## Theme

One palette colours Emacs, Ghostty, starship, zsh, Waybar, Hyprland,
hyprlock and mako:

| Palette | Look |
| --- | --- |
| ember | near-black, cool greys, clear saturated hues |
| sanguine | blood red and cold steel on black |
| disclosure | phosphor greens on black, violet constants |
| spaceship | a bridge at night: navy, off-white, soft hues |
| blackhole | for a dark room: deep black, silver, mostly greys |
| orbital | an instrument panel: slate, cyan names, amber strings |
| rogue | orbital in red, the cursor as its eye |
| warp | NES colours on a black night sky |

- Switch on this machine: `echo sanguine > theme/theme.local`, then
  `hyprctl reload` (outside Hyprland: `theme/build.py --verbose`), restart the
  Emacs daemon, open new shells. `rm theme/theme.local` goes back to the
  default in `theme/theme`. `M-x load-theme` tries one in Emacs only.
- Edit a palette in `theme/palettes/` (its comments explain each key), then
  `hyprctl reload`; a new one is a copy under a new name. The generated
  files are gitignored: edit the templates (`starship.toml.in`,
  `mako/config.in`), never an output.
