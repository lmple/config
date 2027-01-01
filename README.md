# config

My machine as code: Hyprland, Ghostty and zsh, Doom Emacs as the dashboard for
the coding agents (Claude Code, pi, Codex), one palette for all of it. How it
fits together: [docs/architecture.org](docs/architecture.org); one-time setup:
[docs/setup.org](docs/setup.org).

## Setup

On a new machine with git and Python 3.11+ (a Mac's older Python will do):

```sh
git clone https://github.com/lmple/config ~/sources/config && cd ~/sources/config && ./bootstrap.py
```

A menu picks the steps (↑↓, Space, Enter); it ticks the usual ones not done
yet and marks what's installed. Arch/EndeavourOS/Manjaro, Ubuntu 26.04,
Debian 13 and macOS ([macOS](#macos)).

| Command | |
| --- | --- |
| `./bootstrap.py --list` | what this system offers, and what's installed |
| `./bootstrap.py --links --doom …` | those steps, without the menu |
| `./bootstrap.py --dry-run` | print the commands instead |
| `./check.sh` | every check of this repo |

| Step | Adds |
| --- | --- |
| `--links` | link the configs into `~` and `~/.config` |
| `--base` | packages, oh-my-zsh, Node, the coding agents, Lean, Quint… |
| `--doom` | Doom Emacs + `doom install` |
| `--heavy` | TeX Live, LanguageTool (Arch), PlantUML: several GB |
| `--firewall` | ufw: deny inbound, allow outbound (Linux) |
| `--clamav` | ClamAV (about 1 GB of RAM); `clamdscan --multiscan --fdpass <path>` (Linux) |
| `--llama` | llama.cpp, see [Local LLM](#local-llm) (Linux) |
| `--hyprland` | Hyprland, Waybar, hyprlock/hypridle, wofi, mako… (Arch) |
| `--greeter` | greetd + tuigreet instead of SDDM (Arch) |

## macOS

Untested on a Mac so far. On Apple Silicon (macOS 15+), `./bootstrap.py` installs
Homebrew if it's missing, then the same base set as on Arch where macOS has
it. The Linux desktop (Hyprland, Waybar, mako, the login screen), the local
LLM, ufw, ClamAV and the notes' hourly backup stay Linux only: the menu
doesn't offer them.

- Homebrew's installer asks for sudo and installs the Xcode Command Line
  Tools first.
- Emacs is emacs-plus's app (cask `emacs-plus-app`) in `/Applications`.
  Cmd is Super, the left Option Meta; the right Option types characters
  (`{ [ | ~` on a French keyboard).
- The agents' alerts are macOS notifications.
- Firefox comes from Homebrew. Its policies (the capture bookmarks) go
  inside `Firefox.app`: `./bootstrap.py --base` again if an update removes them.
  The bookmarks reach Emacs through `/Applications/Emacs Client.app`, from the
  same cask.
- Ghostty also reads `terminal/ghostty/macos.ghostty`: font size 14, a title bar,
  the left Option as Alt.
- After switching palettes, restart Ghostty, Emacs and Firefox.

## Emacs

- Per-machine extras, outside git: `~/.extra_config` (zsh),
  `doom/extra_packages.el`, `doom/extra_config.el` (there `my/project-agent`,
  the agent `C-c p p` offers first), `desktop/hypr/extra_config.lua` (Hyprland).
- After a change to `doom/packages.el` or `doom/init.el`: `doom sync`,
  then restart the daemon; after a PATH change: `doom sync --env`.
- A `doom/lisp/` file that fails to load shows in `*Warnings*`. A frame
  that opens blank: `emacs --fg-daemon` in a terminal says why.
- `C-c o s`: a workspace on a host of `~/.ssh/config`.

## Agents in Emacs

| Key | Does |
| --- | --- |
| `C-c p p` | open a project: files, the agent you pick (gptel included), a shell, treemacs, the agents list |
| `C-c p P` | the same without the agent and the shell |
| `C-c o A` | another agent in the open project, gptel included, a tab beside the current one (quota used up) |
| `C-c o l l` | the workspace's gptel chat, the selection added (`C-u`: one you name); a tab beside the agents, a popup when none is on screen |
| `C-x ←` `C-x →` | the tab on the left, on the right |
| `RET`, double-click in treemacs | the file, over the code (`C-u`: stay in treemacs) |
| `C-c o a` | the agents list, gptel's chats included (also below treemacs) |
| `C-c o n`, or a click on the mode-line count | the next agent waiting for you |
| `C-c o c` | Claude's menu; `M-x claude-code-ide` starts another Claude |
| `C-c o T` | a new project terminal |
| `C-c o h` | hand a task to a helper (`C-u`: read-only); a popup when it's done |
| `C-c w R` | the workspace's windows as they were (`C-c w u` undoes) |
| `C-c w k` | kill a workspace, with its terminals and helpers |
| `C-c w l` | the workspaces of the last exit, terminals running again |

| In the agents list | |
| --- | --- |
| `RET` | jump to the agent; on a project's heading, magit |
| `z` | a Claude's or Codex's session, helpers included, as a live graph, a tab beside your code: subagents, tools, playback; `q` closes it, `?` its keys |
| `n` `p` `g` `k` | move; refresh; drop a helper's report, or remove a worktree (asks first) |
| `[WAIT]` `[DONE]` `[FAIL]` `[ RUN]` `[IDLE]` | waits for you (gptel: to approve a tool), finished, failed, working, idle |
| `CONFIG 3 changed · 2 unpushed` | what is left to review there |
| `↳ api [ RUN] 2 files · to merge` | an agent in a worktree of the project above; `[ -- ]`: nobody works in it |
| `⚠ api, docs: app.py` | a file changed in two worktrees |
| `Claude 5h 34% ↻21:40 · 7d 12%` | each plan's usage, a line each, and when the 5-hour window resets |

- The agents and gptel's chats share one window, a tab each; the shell and
  its like have their own tabs below.
- The mode line shows each agent's fullest window, `C 34% X 77%`: orange
  above 80%, red above 95%, a popup past 90%.
- An agent that waits, finishes or fails out of sight raises a desktop
  popup; a click opens it.
- After `C-c o A`, say `continue from HANDOFF.md` to go on with the task; nothing
  is sent for you.
- After an Emacs restart, `C-c p p` continues the project's latest
  conversation (Codex: its latest interactive one).

### Several agents on one task

Tell the agent you are talking to (Claude, Codex or pi) to split the task
between agents. It proposes the parts; once you agree:

| | |
|---|---|
| It opens | up to 3 worktrees, each a workspace `project/part` with its agent (`codex`, `pi`, `pi-local`, `claude`) at work; you stay where you are |
| You follow | in the agents list; `RET` goes to a part's workspace, where you can type to its agent |
| It merges | each part into your folder, uncommitted, then runs the tests |
| It closes | a merged part: workspace, folder and branch. Never one with changes not merged, unsaved files or something you left running |

- A part starts from your folder as it is, uncommitted changes included, in
  `<project>.worktrees/<part>`. Files git ignores aren't there:
  [a setup script](docs/setup.org#worktrees) can bring them.
- Codex asks once per project whether to trust it, in the part's terminal.
- After an Emacs restart the worktrees are still listed, `[ -- ]`; the lead can
  send their agents back to work.

### Reviewing an agent's work

In any magit diff, comment on lines, then send them as one review to the
agent working in that repository:

| Key | |
|---|---|
| `C-c l c` | comment on the line, or edit its comment |
| `C-c l k` | delete the comment |
| `C-c l l` | go to a pending comment; `C-u C-c l l` the last review sent |
| `C-c l s` | send the review, with an optional note |

### Pull requests and issues

Forge, in magit, with `gh`'s login: no token of its own.

| Key | |
|---|---|
| `C-c g '` | Forge's menu; `/ a` once per repository to track it, `f f` to fetch |
| `C-c g l p`, `C-c g l i` | list the pull requests, the issues |
| `C-c g f p` | open a pull request; `C-c g c p` create one |
| `c r` in Forge's menu | review a pull request, comments posted to GitHub |

### Subagents

Agents hand work that reads a lot, and specified parts of larger tasks, to
subagents, to spare tokens. Your selected model reviews the result. Say
`work without subagents` to keep a task with the main agent.

| Agent | Searches | Code |
|---|---|---|
| Claude Code | `Explore`, on Sonnet | `implementer`, on Sonnet |
| Codex, two at once | Luna 6 | Sol 6.2 |
| pi, not on the local model | `scout`, on Sonnet | `worker`, on Sonnet |

### Helpers that report back

`agent-helper start [--read-only] claude|pi|pi-local|codex "TASK"` hands a
task to a headless helper; its report comes back into the input of the agent
that asked, once what you typed there is sent or cleared (`C-c C-c`). Emacs
runs the helpers: `RET` on a helper's row shows its output.
One you start with `C-c o h` reports to you: `RET` on its row opens the
report and takes it off the list.

### Emacs tools for the agents

Claude Code, Codex, pi and gptel read the running Emacs through the MCP
server `emacs`. `eval_elisp` runs only once you type `yes` in `*AI eval*`.

A file an agent opens for you shows over your code in its project's workspace,
and the cursor stays where it is. It takes the window you are in only when you
can't type there (a picture, a PDF, a read-only buffer) and no other window will
do. If you are in another workspace, the echo area
says which one it waits in: it shows when you go there.

## Agent setup

| File | |
| --- | --- |
| `agents/AGENTS.md` | rules for every agent, in every project (Claude: through `agents/CLAUDE.md`) |
| `AGENTS.md` | this repo's own instructions, for every agent (Claude: through `CLAUDE.md`) |
| `HANDOFF.md`, in a project | the agents' notes on the task in progress, for the next agent; git ignores it |
| `agents/claude-settings.json` | Claude Code's settings; it writes there too: check `git diff` |
| `agents/codex/config.toml` | Codex's, merged into `~/.codex/config.toml`: `./bootstrap.py --links` |
| `agents/codex/requirements.toml` | the sites Codex's commands reach without asking; after a change: `sudo install -m 644 agents/codex/requirements.toml /etc/codex/` |
| `agents/codex/rules/push.rules` | Codex asks before `git push` and a `gh` command that changes something; its hook refuses them in any other form |
| `agents/subagents/` | `implementer`, on Sonnet, for small specified tasks |
| `agents/statusline.sh` | Claude's status line: context used, plan usage |

- Codex runs inline, like Claude Code: its conversation stays in the
  terminal's scrollback, to select and copy.
- Codex's commands reach GitHub and the package registries; for any other site
  it asks: once, for the session, or always. A Codex helper can't ask, so it is
  refused.
- Every `git push` asks first, and so does every `gh` command that changes
  something on GitHub (a PR, an issue, a comment, a gist, `gh api -X POST`) or
  shows its token. In Claude and pi, so does a `git` command that runs another
  one (`-c alias.x='!…'`, `rebase --exec`).
  `~/org/secrets`, encrypted files, `.env` files and credentials, the agents'
  own logins included, are off limits to every agent; so are pi's saved
  sessions, the logins of `gh`, npm, Docker, Kubernetes and the clouds
  ([details](docs/setup.org#work-logins)), and Windows' drive under WSL.
- Claude's shell commands run in a sandbox, except `git`, `gh`, `emacsclient`
  and `agent-helper`: `/sandbox` shows it and turns it off for a project. On
  Linux it needs `bubblewrap` and `socat`, which `--base` installs: without
  them Claude Code doesn't start.
- No telemetry from any agent. Keys go in `~/.extra_config`, never here:
  the repo is public. The commands agents run don't get them
  ([which ones](docs/setup.org#work-logins)).

### Code Mode

Claude Code writes JavaScript that makes several tool calls in one step;
`Ctrl+O` shows it. See [Code Mode](https://code.claude.com/docs/en/code-mode).

## pi

| Command | Runs |
| --- | --- |
| `pi-local` | the same pi, started on the local model |
| `pi` | pi on the machine's cloud provider: Copilot at work ([setup](docs/setup.org#pi-on-a-cloud-model)) |

| In pi | |
| --- | --- |
| `Shift+Tab`, `/plan` | plan mode, then a plan to approve; `/plan-steps` its progress; shell commands only if every one on the line just reads, no `$(…)` or `xargs` |
| `Alt+T` | cycle the thinking level |
| `/todos` | the model's todo list |
| `/implement`, `/scout-and-plan`, `/implement-and-review` | workflows over the subagents |

- Shell commands run in a sandbox with Claude's rules, except `git`, `gh` and
  `agent-helper`. pi asks before a command reaches a site that isn't on the
  list, runs outside the sandbox, or a file outside the project is edited. A
  machine's own sites: [`~/.pi/agent/sandbox.json`](docs/setup.org#work-logins).
- "The sandbox can't start": run the `npm ci` line it shows, or
  `pi --no-sandbox` to do without.
- On the local model, picked with `pi-local` or `/model`: file tools only,
  every edit asked first, no shell, web or MCP.
- A session the local model has worked in stays on this machine: a cloud model
  is refused there. `/new` starts one for it.

## Local LLM

`llama-server` on port 9091, one model in VRAM at a time, for gptel and
pi-local. [Setup and adding a model](docs/setup.org#local-llm).

| File | GPU | Models |
| --- | --- | --- |
| `llama/home.ini` | 8 GB | `gemma-4-26b-a4b` (default), `gemma-4-12b` |
| `llama/work.ini` | 24 GB | `qwen4-35b-a3b` (default), `gemma-4-26b-a4b`, `qwen3-coder-30b`, `gemma-4-31b` |

| Task | Command (`@work` at work) |
| --- | --- |
| State, logs | `systemctl --user status llama-server@home`, `journalctl --user -u llama-server@home -f` |
| Reload the presets | `systemctl --user restart llama-server@home` |
| Free the GPU | `systemctl --user stop llama-server@home` (home: after 5 idle minutes anyway) |

gptel's writing tools wait for `C-c C-c` or `C-c C-k`.

## Second brain

org-roam notes under `~/org/roam`. [Setup](docs/setup.org#second-brain).

| Key | |
| --- | --- |
| `C-c n r d n` | today's note: `t` a thought, `m` a meeting |
| `C-c n r d t` | open today's note |
| `C-c n r n`, `C-c n r f` | capture or find a note: `n` note, `p` person, `j` project |
| `C-c n r i`, `C-c n r r` | link a note here; its backlinks |
| `C-c n a` | the agenda |
| `M-x my/notes-search` | search the notes by meaning (`M-x my/notes-index` updates it) |
| Firefox bookmark "Note this page" | the page's own note, the selection quoted |
| Firefox bookmark "Clip to today" | a link in today's note, the selection quoted |

- gptel remembers facts across chats in `~/org/memory.org`, yours to edit;
  past 6000 characters it stops until you prune it.
- `org-backup` pushes `~/org` hourly; a failure notifies, and so does an
  unencrypted file in `~/org/secrets`, which it leaves out.
- At work, `(setq my/notes-mcp-search t)` in `doom/extra_config.el` lets
  Claude Code and pi search the notes.

## Secrets

One `~/org/secrets/NAME.org.gpg` per note, encrypted on save; only the local
model reads them, in a gptel chat on llama-cpp. Not covered: the clipboard,
minibuffer history, a saved gptel chat, a note's moments decrypted in `/tmp`,
a shell command built to hide what it reads. [Setup](docs/setup.org#secrets).

## Project docs and map

`/document-project` (pi: `/skill:document-project`) writes the project's
`docs/`; `C-c o m` shows its map beside the code:

| Key | |
| --- | --- |
| click, `TAB`/`S-TAB`, `RET` | open a component, a file, a link's line |
| `^` or `l`, `d`, `g` | the overview; its docs; redraw |
| `+`, `-`, `0` | zoom; fit the window |

## Terminals

- Ghostty (`Super Return`) has its own tabs and splits; `tmux` by hand for
  a session that must outlive its window.
- In Emacs's terminals, `C-c`, `C-x` and `C-h` stay with Emacs;
  `C-c o u` picks a URL.

## Firefox

`firefox/user.js`: no telemetry, studies, Pocket or sponsored content. Its
colours are the active palette's, over any theme add-on; private windows keep
Firefox's own. On a new machine, start Firefox once, then
`./bootstrap.py --links`.

## Hyprland desktop

A session beside Plasma, picked at the login screen.

| Want | Key or click |
| --- | --- |
| Terminal, files (dirvish), Dolphin | `Super Return`, `Super E`, `Super Shift E` |
| Emacs, Firefox, launcher | `Super C`, `Super B`, `Super P` or `Super Space` |
| Lock; power menu | `Super L`; `Super Escape` |
| Next / previous window | `Alt Tab` / `Alt Shift Tab` |
| Focus, move, resize | `Super` + arrows, `Super Shift` + `hjkl`, `Super Alt` + `hjkl` |
| Workspace 1-10, send a window to 1-5 | `Super 1`..`0`, `Super Shift 1`..`5` |
| Wifi, power profile, brightness | the bar's pills (brightness: also `Fn F5`/`F6`) |
| Volume | `Fn F2`/`F3`, `Fn F1` to mute, or scroll on the bar's pill (right-click: `pavucontrol`) |
| Screenshot of a region | `Print` or `Super Shift S` |
| Quit Hyprland | `Super M` |

- What only one machine needs (screens, keys, what opens at login and where):
  `desktop/hypr/extra_config.lua`. [Setup](docs/setup.org#hyprland-per-machine).
- Wallpaper: `ln -sf <image> ~/Pictures/wallpaper.jpg`, then
  `hyprctl hyprpaper wallpaper ",$HOME/Pictures/wallpaper.jpg,cover"`.
- Caps Lock is a second Ctrl. Locks after 10 idle minutes, screens off after
  30, suspends after 1 h.

## Theme

| Palette | Look |
| --- | --- |
| catppuccin (default) | soft pastels on a blue-violet night: [Catppuccin](https://catppuccin.com) Mocha, red accent |
| rogue | a cold black console, its red eye the cursor |
| disclosure | phosphor greens on black, violet constants |

| Switch to `rogue` | Commands |
| --- | --- |
| Hyprland | `echo rogue > theme/theme.local`, `hyprctl reload` |
| KDE Plasma | `echo rogue > theme/theme.local`, `theme/build.py --verbose`, `plasma-apply-colorscheme rogue`. [First time](docs/setup.org#kde-colours) |
| macOS, WSL | `echo rogue > theme/theme.local`, `theme/build.py --verbose` |

- Then restart the Emacs daemon and Firefox, and Ghostty outside Hyprland.
- KDE apps under Hyprland: `plasma-apply-colorscheme rogue` too.
- Edit a palette in `theme/palettes/`, then `hyprctl reload`. Never edit
  a generated file: its template (`*.in`) or palette.
