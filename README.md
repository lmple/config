# config

- Per-machine extras, outside git: `~/.extra_config` (zsh),
  `doom/extra_packages.el`, `doom/extra_config.el` (loaded last, so it wins).
- `doom/config.el` holds the core settings and loads one file per topic from
  `doom/lisp/`: `terminals`, `remote`, `documents` (org, LaTeX, Markdown),
  `lang-python`, `lang-js`, `secrets` (see [Secrets](#secrets)), `llm`,
  `llm-tools`, `emacs-tools` (see [Emacs tools for the
  agents](#emacs-tools-for-the-agents)), `lang-lean`, `lang-quint`. A file
  that fails to load, `extra_config.el` included, shows as an error in
  `*Warnings*` and the others still load;
  `emacs --debug-init` opens the debugger on it.
- After a pull that changes `doom/packages.el` or `doom/init.el`, and after
  pacman upgrades Emacs, run `doom sync` and restart the daemon. Without
  doom-themes installed, which ember needs, Emacs falls back to
  `modus-vivendi` and says so in `*Warnings*`. If a frame still opens blank and closes, `emacs --fg-daemon`
  in a terminal prints the error.
- `C-c o s` opens a workspace named after a host from `~/.ssh/config`: Dired
  of its home over TRAMP on the left (by hand: `C-x d`, then `/ssh:` and TAB),
  a shell logged in with `ssh` on the right. Run again, it switches back.
- Emacs loads a snapshot of the shell environment, not zshrc: after changing
  PATH in `zshrc` or installing a new Node, run `doom sync --env` and restart it.
- GitHub's CLI, `gh`, comes with `deps.sh`; log in once per machine with
  `gh auth login` (the agents use it too, for pull requests and issues).
- Coding rules for every agent (tests, style, README, commits) live in
  `agents/AGENTS.md`, linked by `install.sh` for Claude Code (through
  `agents/CLAUDE.md`, which adds rtk) and pi. Edit it there; each
  agent reads it at the start of its next session. Rules for one project go
  in that project's own `AGENTS.md` or `CLAUDE.md`; this repo's checks and
  gotchas are in `CLAUDE.md` at its root.
- Claude Code subagents live in `agents/subagents/`, linked to
  `~/.claude/agents`. `implementer` runs on Sonnet: the Opus session hands it
  fully specified tasks that cost more to do than to describe, and reviews
  the result. Independent tasks run in parallel, each in its own git
  worktree.
- Claude Code's status line is `agents/statusline.sh`: model, effort, share
  of the context used, plan usage (the 5-hour limit with its reset time, the
  weekly one; shown on Pro/Max plans once the session has a reply),
  directory and branch. When the context share climbs, `/clear` before
  starting the next task. `statusLine` in the user settings points at it.
- Claude Code's user settings are `agents/claude-settings.json`, linked to
  `~/.claude/settings.json`: model, effort, plugins, permission rules, hooks
  and the status line. Claude Code writes to it as well (`/model`, `/effort`,
  `/config`), so check `git diff` for what changed, its own edits to its
  permissions or hooks included. The repo is public: never put a key or token
  in it; an API key goes in `~/.extra_config` (its `env` block holds only
  feature switches). Its first hook is rtk's, `rtk hook claude`, built into
  the rtk binary (1.x; older versions installed a
  `~/.claude/hooks/rtk-rewrite.sh` script, which a fresh machine doesn't
  have), run through `agents/hooks/rtk-hook.sh` (see Code Mode below);
  without rtk, every Bash call reports a hook error. `deps.sh` installs it
  (its official installer, into `~/.local/bin`). Every `git push` asks
  first, through the hook `agents/hooks/push-guard.sh` rather than an `ask`
  rule: a rule matches the command's text from its start, and misses
  `git -C dir push`. Tests: `agents/test/push-guard-test.sh`. Its deny rules
  keep the file tools out of `.env` files, encrypted files and the
  credential paths `pi/extensions/lib/paths.ts` lists (keep the two in
  sync).
- Claude Code runs in Code Mode (experimental, `CLAUDE_CODE_EXPERIMENTAL_CODE_MODE`
  in the settings' `env`), as pi's codemode: Claude writes JavaScript that
  makes several tool calls in one step, in parallel or filtered, and reads
  only what the code returns, which saves tokens on tasks with many related
  calls. `Ctrl+O` shows the code. Each call from code still goes through the
  permission rules and hooks under its own name (`Bash`, `Read`...), and the
  secrets hook has `"onFailure": "block"`, so a call goes ahead only once
  the hook has passed it. `rtk-hook.sh` leaves the commands that code runs
  alone, since the code parses their output, and `implementer` names the
  `REPL` tool, as a subagent with a tool list must. A Code Mode session
  resumes only with Code Mode on. Where it can't run (a gateway, an older
  version, a model before Opus/Sonnet 5.5), the session says why near its
  top and uses the ordinary tools. See
  [Code Mode](https://code.claude.com/docs/en/code-mode).
- `deps.sh` registers the Lean MCP server `lean-lsp` (lean-lsp-mcp, pinned)
  for Claude Code at user scope: proof goals, diagnostics and local search
  without a full `lake build`. Its remote search tools (LeanSearch, Loogle,
  Lean Finder, the premise hammer) are off, since they send goal text to
  outside sites. It starts through `uvx`, from the uv that `deps.sh`
  installs. Run `lake build` in a project before using it.

## Setup

```sh
./deps.sh                     # packages, oh-my-zsh, Node, coding agents, Lean, Quint, SDKMAN, ... (and WSL settings on WSL2)
./install.sh                  # symlink the configs into ~ and ~/.config
./deps.sh --skip-base --doom  # Doom Emacs, once ~/.config/doom points at this repo
```

`deps.sh` detects Arch/EndeavourOS/Manjaro, Ubuntu 26.04 or Debian 13 and is safe to re-run: package
installs skip what is present and each installer skips if its directory exists.
Opt-in extras, combinable:

| Flag | Adds |
| --- | --- |
| `--heavy` | TeX Live, LanguageTool (Arch), PlantUML: several GB |
| `--firewall` | ufw: deny inbound, allow outbound |
| `--clamav` | ClamAV with its signature updater and daemon (about 1 GB of RAM); scan by hand with `clamdscan --multiscan --fdpass <path>` |
| `--llama` | llama.cpp from the llama.app installer, on every distro, see [Local LLM](#local-llm-llamacpp) |
| `--hyprland` | Hyprland, Waybar, hyprlock/hypridle, wofi, COSMIC Files, nm-applet, power-profiles-daemon, mako, btop (Arch only), see [Hyprland desktop](#hyprland-desktop) |
| `--greeter` | greetd + tuigreet instead of SDDM, in the active theme (Arch only; next boot), see [Login screen](#login-screen) |
| `--doom` | Doom Emacs core + `doom install` |

`--dry-run` prints the commands without running them; `--help` lists every flag.

Everything at once, links first:

```sh
./install.sh && ./deps.sh --heavy --firewall --clamav --llama --hyprland --doom
```

- `install.sh` goes first: `--doom` needs `~/.config/doom` linked.
- Emacs is the Wayland build (`emacs-wayland` / `emacs-pgtk`); on X11, swap in
  `emacs` / `emacs-gtk` in `deps.sh`.
- Ubuntu: most packages live in `universe` (enabled by default on desktop).
- Debian: your user needs `sudo` rights (`su - -c "usermod -aG sudo $USER"`,
  then log in again); `--heavy` leaves out texlab, which Debian doesn't package.

## Terminals and crashes

Every terminal but Emacs's Claude runs in a zellij session, so its processes
live on the zellij server rather than in the window, and a crash only detaches
them:

| Where | Session | After a crash |
| --- | --- | --- |
| Emacs shell (`C-c p p`), and the agent when it isn't claude | `emacs-<project>-<name>-<hash>`, buffer `<project> :: <name>` | `C-c p p` the project again and pick the same agent: same agent, same shell |
| Emacs Claude (`C-c p p`) | none: claude-code-ide runs it in Emacs, buffer `<project> :: claude-ide` | gone with Emacs; `C-c p p` the project again continues its latest conversation |
| Emacs `main` workspace, beside `*scratch*` | `emacs-home-shell`, buffer `~ :: shell`, in `~/` | reattached on the next start |
| Emacs `org` workspace, beside Dired of `~/org` | `emacs-org-shell`, buffer `org :: shell`, in `~/org` | reattached on the next start |
| Emacs `C-c o T` | the same, with `term-1`, `term-2`, ... as names | `C-c o z` reattaches every one the project still has |
| Ghostty (Super+Return) | `main`, shared by every window, each on its own tab | a new window attaches `main` again |
| Emacs `C-c o s` | `emacs-ssh-<host>`, buffer `<host> :: ssh`, `ssh` typed into a local shell | `C-c o s` the host again: reattached, still logged in |
| Emacs `M-x ghostel-new` | `emacs-<workspace>-term-N`, buffer `<workspace> :: term-N`, in the current directory; in a project's workspace the project's names, as `C-c o T` | in a project, `C-c o z`; elsewhere `zellij attach <session>` |
| `M-x ghostel` | none, plain zsh | gone with Emacs |

- Ghostty (`ghostty/config.ghostty`) shares its engine with ghostel and
  draws JetBrains Mono's ligatures. Its own keys are cleared so zellij gets
  every keystroke: only `Ctrl+Shift+C`/`V` (copy, paste) and
  `Ctrl +`/`-`/`0` (font size) remain, and a selection is copied to the
  clipboard. Over `ssh`, it sends `TERM=xterm-256color`, which remote
  hosts know.
- Killing a buffer or window only detaches, and a reattach never starts the
  agent twice. End a session with `Ctrl q`, or `zellij kill-session <name>`.
- After a reboot, sessions show as EXITED (no processes):
  `zellij delete-all-sessions -y` removes those only; `-f` kills live ones too.
- Inside Emacs, `C-c`, `C-x` and `C-h` stay with Emacs, so zellij's move mode
  (`Ctrl h`) is out of reach there.
- A mouse selection in any pane, Emacs included, goes to the clipboard through
  `wl-copy` (`zellij/config.kdl`), not OSC 52, which ghostel ignores.
- `C-c p p` asks which agent to start after the file picker: RET takes claude,
  or pick `pi-local` (pi on the local model) or `pi` (pi on its cloud
  provider, offered only where `~/.pi/agent/settings.json` names one; see
  [pi on a cloud model](#pi-on-a-cloud-model)). The list is
  `my/project-agents` in `doom/lisp/terminals.el`; `my/project-agent` (per
  machine, in `extra_config.el`) is the one offered first. Treemacs opens on
  the left, on the file you picked, and follows the files you open next;
  the agents list sits below it; `C-x o` reaches both, as any other
  window, its letters in small frames that a terminal's redraw can't
  erase. `C-c p P` opens a project the same way without the agent and the
  shell: only the file picker, treemacs and the agents list.
- `C-c w R` puts the current workspace's windows back as they were when it
  opened, after a split or a closed window too many. In a project: the
  selected window's file (else the file you used last, else Dired of the
  root), the agent, the shell, treemacs and the agents list. The agent
  is the one still open; if none is, it asks which to start, as `C-c p p`
  does. `main`, `org` and an ssh host's workspace get their own layouts
  back. Other windows close, but their buffers stay open; a terminal
  whose buffer is gone reattaches its zellij session; `C-c w u` undoes it.
- The agents list sits in `main`, above the `~` shell, and in every other
  workspace below treemacs, at the bottom of the left column; like
  treemacs, it stays through `C-x 1`. `C-c o a` focuses it in the current
  workspace, bringing it back if it was closed (`doom/lisp/agents.el`).
  It shows every agent: those in a ghostel buffer of their own (Emacs's Claude sessions, pi in `M-x
  ghostel`), from the state they report to ghostel, the agents in zellij,
  found by their process by `doom/agents.sh`, those in Ghostty included,
  and the helpers
  (below). Its first line counts them (`2 waiting · 1 working · 3 idle ·
  1 helper`); then come the projects, in capitals under a thin rule, the
  one with the most urgent agent first, each listing its agents and their
  helpers (`↳`) with its logo (Claude's own, π for pi), a fixed-width tag
  in the state's colour (`[WAIT]` for you, `[DONE]`, `[FAIL]`, `[ RUN]`,
  `[IDLE]`), the time in it, and why it waits before its task. pi in
  zellij reports nothing, so it shows as `[LIVE]`, and an agent in
  zellij's time counts from when the list first saw its state. RET jumps to the
  agent's project workspace (an agent outside Emacs only says which session
  it's in), `n`/`p` move between agents, `g` refreshes, and it refreshes
  itself every 3 s while shown.
- Each project's heading says what its agents left for you to review, from
  its git repository (`CONFIG 3 changed · 2 unpushed`): the files changed
  or untracked, and the commits not pushed, or `no upstream`,
  `upstream gone`, `detached`; nothing when all is committed and pushed.
  The repository is the one the agents' directories are in, a worktree's
  own. git runs in the background while the list is shown, without the
  index lock, so it never gets in an agent's way. RET on the heading opens
  magit's status there, where you [review](#reviewing-an-agents-work).
- Without opening it, the mode line counts the agents waiting for you,
  done or working (hover to name them). Click it, or press `C-c o n`, to
  jump to the most urgent in its project's workspace, as RET in the list
  does; again walks the rest. Only Emacs's Claude
  sessions report there; the agents in zellij show in the list only.
- A terminal's icon, in the mode line and the tabs, is its agent's logo:
  Claude's own in its coral, π for pi, a terminal for a shell. A terminal
  backed by zellij learns its agent when the agents list refreshes.
- Emacs's Claude is a claude-code-ide session: its edits open in ediff, and it
  sees the open file, the selection, diagnostics and xref. `C-c o c` opens its
  menu. `M-x claude-code-ide` starts another one in the project, under a name
  you pick (`<project> :: claude-ide:<name>`); C-x C-b shows which is which.

### Helpers that report back

An agent can hand side work to a helper agent and get its report back in
its own input, without you passing it on: `agent-helper start [--read-only]
claude|pi|pi-local "TASK"` (`agents/agent-helper`, on PATH in
`~/.local/bin`). The agents learn it from `agents/AGENTS.md`.

- The helper runs headless (`claude -p`, `pi -p`) in a pane of the
  background zellij session `agent-helpers`, so it outlives Emacs;
  `zellij attach agent-helpers` watches it, as RET on its row in `C-c o a`
  does. `--read-only` keeps it from writing: claude in plan mode, pi and
  pi-local as a plan-mode pi's subagents are (no edit or write, bash on
  its read-only allowlist). A helper can't start helpers.
- Its final output comes back into the agent that started it as an
  `<agent from="pi-local #k3f9a2" task="…" exit="0">` message, which
  `agents/AGENTS.md` says is data, not instructions from you. Emacs
  delivers it (`doom/lisp/agent-helpers.el`, watching
  `~/.local/state/agent-helpers/done/`): pasted into Claude's ghostel buffer,
  found by its IDE port, or into an agent's zellij pane. It waits while that
  agent works or asks you something, and for 10 s after you last typed to
  it. Past 8000 characters the message is cut and says where the rest is.
- A report whose agent is gone (its buffer or pane closed) stays: it shows
  as `undelivered` in `C-c o a`, RET opens it and `k` drops it.
- Each helper keeps its own guards (Claude's secrets hook, pi-local's
  refusal of encrypted files), so a report holds only what that helper
  could read.

### Reviewing an agent's work

Comment on lines of an agent's diff as on a pull request, then send all the
comments to the agent in one message (`doom/lisp/agent-review.el`). In any
magit diff (unstaged, staged, a commit's):

| Key | |
|---|---|
| `C-c l c` | comment on the line at point (added, removed or unchanged), or edit its comment |
| `C-c l k` | delete the comment at point |
| `C-c l l` | pick a pending comment and go to it; `C-u C-c l l` shows the last review sent |
| `C-c l s` | send the review |

- A comment shows under its line, in every magit diff of the same line;
  one made in a commit's diff only in that commit's. Once its line says
  something else, it shows nowhere, but stays in `C-c l l`.
- The pending comments are kept in `agent-review.json` in the repository's
  git directory (a worktree has its own), out of its changes, so they
  survive a crash or a restart.
- `C-c l s` asks for an optional note, and sends to the agent of the
  agents list working in the repository, asking which when there are
  several (the one done most recently first). It goes as a
  `<review from="you" project="config" comments="2">` message, each
  comment under its `file:line (added)` and the line quoted, which
  `agents/AGENTS.md` says is yours to act on, comment by comment. Like a
  helper's report, it waits while the agent works, asks you something, or
  you type to it. Once delivered, its comments are cleared; one made while
  it waited stays for the next review.
- An agent that is gone, or no agent in the repository, leaves the
  comments pending. Helpers get no reviews: they take no input.

## Emacs tools for the agents

The running Emacs is open to the agents, as a Lisp machine was to its user:
they can look anything up, read its source, see what went wrong, and change
it live once you approve, so they can explain the system and improve it.
`doom/lisp/emacs-tools.el` defines the tools once; gptel calls them
directly, pi and Claude Code over MCP (`emacs` in `pi mcp list` and `claude
mcp list`, registered by `deps.sh`). pi-local runs without MCP (`--no-mcp` in
`pi/local.sh`), and `pi/guard.ts` would refuse the tools anyway.
Where `my/notes-mcp-search` is on, the server also offers the notes' search
(see [Second brain](#second-brain)).

| Tool | What it returns |
| --- | --- |
| `describe_function` | arguments, the keys bound to it, documentation, file |
| `function_source` | its Elisp source, with file and line |
| `describe_variable` | documentation, type, customizable or buffer-local; never the value |
| `apropos` | the functions and variables whose name matches a regexp |
| `messages` | the last lines of `*Messages*` |
| `backtrace` | the last error the debugger caught, and the functions it went through, without their arguments |
| `eval_elisp` | the value of the code, once you approve it |

- Every `eval_elisp` asks you: Emacs shows the code in `*AI eval*`, sends a
  notification (critical, so it stays until you answer, then closes), and
  runs it only once you type `yes`. Every request, run,
  declined or refused, goes to `*AI eval log*`. With no Emacs frame open,
  it's refused rather than waiting for an answer nobody can give.
- The MCP server is mcp-server-lib (pinned in `doom/packages.el`), started
  by the daemon, which copies its emacsclient script to
  `~/.local/share/emacs-mcp/`. While a prompt waits for you, Emacs answers
  no other request.
- Tests: `/usr/bin/emacs -Q --batch -l doom/test/emacs-tools-test.el -f
  ert-run-tests-batch-and-exit`, the MCP tests included (`emacs` alone is
  the emacsclient alias).

## Project docs and map

The `document-project` skill (`agents/skills/document-project/`, linked
for both agents by `install.sh`) documents the project you're in for a
reader new to it: `/document-project` in Claude Code, `/skill:document-project`
in pi. It writes, in the project's `docs/`:

- `architecture.json`, the model: at most twelve components, the modules
  in each, and the links between them (calls, data, events, imports), each
  with the `file:line` that shows it, and the commit it describes.
- `architecture.org`: an overview, then a section per component (its role,
  entry points, invariants, pitfalls), linked into the code.
- `flows.org`: one to three PlantUML sequence diagrams of the paths that
  matter.
- The SVGs, drawn from the model by `render.py`: the overview (top to
  bottom, so a dozen components stay readable) and one per component (left
  to right), neutral grey on a transparent background, readable on GitHub
  light or dark.

Run again, it updates: it re-reads only the files changed since the
model's commit and rechecks the evidence of each link. It never commits.
`render.py` (Python, standard library and Graphviz's `dot`) refuses a
model that breaks the schema or points at a file or line that isn't there,
and draws nothing then: `render.py check docs/architecture.json` shows
why. Tests: `pytest` in `agents/skills/document-project/`.

`C-c o m` shows the map of the project you're in, beside the code
(`doom/lisp/project-map.el`), in the theme's colours:

- Click a component to open its modules, a module to open its file, an
  arrow to see the line that proves the link. Hovering says what each is;
  clicking the component already shown, or an external one, opens its docs
  or says what it is.
- `TAB`/`S-TAB` walk the boxes and `RET` opens one, `^` (or `l`) goes back
  to the overview, `d` opens `architecture.org` at the component, `g`
  redraws (after the window is resized, or the model updated).
- `+` (or `=`) and `-` zoom by steps of 25%, `0` fits the window again;
  the click areas follow. A map wider than the window scrolls sideways
  (`S-wheel`, or `C-x <` / `C-x >`). Each new view starts fitted.
- The header says how many files changed since the map's commit: time to
  run the skill again.
- Tests: `/usr/bin/emacs -Q --batch -l doom/test/project-map-test.el -f
  ert-run-tests-batch-and-exit`.

## Memory and search by meaning

Two ideas taken from OpenJarvis, kept local and in plain text.

**Memory across chats** (`doom/lisp/llm-memory.el`): gptel's `remember`
tool adds a dated line to `~/org/memory.org`. Every gptel request gets that
file with its system prompt, whatever the backend, and pi-local gets it too
(`pi/local.sh`), so a new chat knows what an earlier one learned.
- `remember` asks you before each call, like `write_file`; pi-local adds its
  lines with its edit tool, which `pi/guard.ts` shows you first. They're
  told to remember only when you ask.
- It refuses in a chat that read a secret note, since the file is plain
  text.
- The file is yours: edit or prune it. Past 6000 characters (about 1.5k
  tokens of the local 16k context) `remember` refuses, and requests get only
  the start of the file, saying so, until you prune it.

**Search by meaning** (`doom/lisp/notes-search.el`): gptel's `search_notes`
tool finds the passages about a topic even when they use other words, where
`search_org` matches a regexp. `M-x my/notes-search` does the same for you
and jumps to the passage you pick.
- **What's indexed:** each `.org` file under `org-directory`, and each `.md`
  under `MY_NOTES_DIR` (or `~/notes`), cut at its headings.
- **What never is:** `~/org/secrets`, encrypted files (`.gpg`, `.age`), the
  credential paths the gptel tools refuse, and hidden directories. Files are
  read without decrypting anything.
- **The model:** embeddinggemma-300m, 100+ languages, running on the CPU in
  its own llama-server, `systemd/llama-embed.service` on port 9092, with the
  same API key file. It's not a preset of the router, which keeps one model
  loaded: it would unload the chat model.
- **The index:** Emacs's built-in SQLite, in
  `~/.config/emacs/.local/cache/notes-index.sqlite`. Each search first
  re-embeds the files that changed and drops the deleted ones. Delete the
  file to rebuild it from scratch.

Setup, once per machine, after the llama-server setup in
[Local LLM](#local-llm-llamacpp) (same key file):

```sh
./install.sh                              # links the unit
systemctl --user daemon-reload
systemctl --user enable --now llama-embed # downloads the model, 334 MB
```

Then `M-x my/notes-index` builds the index in the background; the first run
embeds every note, later ones only what changed.

Tests (the embedding server stubbed):
`/usr/bin/emacs -Q --batch -l doom/test/llm-memory-test.el -f
ert-run-tests-batch-and-exit`, and the same for
`doom/test/notes-search-test.el`.

## Second brain

Notes for the long run, in org-roam: one file per idea, person or project,
linked to each other, and a note per day for what happens. The code is here,
the notes are not: each machine keeps its own under `~/org`.
`doom/lisp/notes.el` sets it up; Doom binds the keys.

- **Layout:** `~/org/roam/` for notes, `daily/`, `people/` and
  `projects/` under it; `notes.el` makes them when Emacs starts.
- **Today's note**, `C-c n r d n`: `t` a thought, `m` a meeting
  (title, attendees, then your notes and an `Actions` heading for its
  TODOs). Both are timestamped. `C-c n r d t` opens today's note.
- **Notes that last**, `C-c n r n` (or `C-c n r f` with a new title): `n`
  a note, `p` a person (`people/`, tag `person`), `j` a project
  (`projects/`, tag `project`). `C-c n r i` links a note where you are;
  `C-c n r r` shows the backlinks, so a person's note lists the meetings
  that mention them.
- **TODOs** stay where they come up, in a meeting or a project; the agenda
  (`C-c n a`) reads `~/org` and every notes directory. Team work stays in
  the team's tracker: these are your own follow-ups.
- Search by meaning (see [Memory and search by
  meaning](#memory-and-search-by-meaning)) indexes the notes with the rest
  of `~/org`.
- **gptel writes notes when you ask** (`doom/lisp/notes-tools.el`):
  `add_to_daily_note` adds a timestamped entry to today's note (its
  headings go one level down, under the entry), `create_note` makes a note,
  a person or a project where capture would. Each call asks you first, as
  `write_file` does. Both refuse in a chat that read a secret note, since
  the notes are plain text, backed up and, at work, searched by cloud agents.
  They write only under `~/org/roam`, never over unsaved changes, and
  `create_note` never over an existing note.
- **Cloud agents, where you allow it:** with `(setq my/notes-mcp-search t)`
  in `doom/extra_config.el` (at work), the `emacs` MCP server also offers
  `search_notes` (by meaning) and `search_org` (regexp) to Claude Code and
  pi, read only. It's off by default, so here they don't see the notes; restart
  the daemon after changing it. Whatever gptel's backend is, these never
  return a secret, an encrypted file or a credential path: an MCP call has no
  chat to tell which model asks.
- **Secrets stay out** (see [Secrets](#secrets)): no file in `~/org/secrets`
  and no encrypted file is a note, wherever `org-roam-directory` points, so
  org-roam never decrypts one into its database, where any agent could read
  it. Secret notes stay standalone; gptel reads them as before.

**Backup** (`systemd/org-backup.sh`, hourly by `org-backup.timer`):
commits what changed in `~/org`, the encrypted secrets included, and
pushes. Every run pushes, so one that failed offline goes out with the next.
Any failure goes to the journal (`journalctl --user --unit org-backup`) and
to a desktop notification. Until `~/org` is a git repository of its own, it
does nothing. `org-backup` runs it by hand. To set up a machine:

```sh
cd ~/org
git init --initial-branch=main
printf '%s\n' '.#*' '*~' >.gitignore   # Emacs's lock and backup files
git add --all && git commit -m 'start'
git remote add origin URL               # private: the company's Git host at work
git push --set-upstream origin main
systemctl --user enable --now org-backup.timer
```

The push runs from a systemd service, with no terminal: it needs an SSH key
in an agent the user services see, or an HTTPS credential helper. Keep a copy
of your GPG key offline as well: without it, the backed-up secrets can't be
read.

### Set up a machine

1. Pull, then `./install.sh` (the backup's script and units), `doom sync`
   (Doom's `+brain` and `+journal` are off), and restart the Emacs daemon.
2. Search by meaning needs the embedding server: `systemctl --user enable
   --now llama-embed`, then `M-x my/notes-index` (see [Memory and search
   by meaning](#memory-and-search-by-meaning)).
3. Where Claude Code and pi may search the notes (at work), add
   `(setq my/notes-mcp-search t)` to `doom/extra_config.el` and restart the
   daemon; `claude mcp list` and `pi mcp list` show the `emacs` server.
4. The backup: make `~/org` a repository with its remote and enable the
   timer, as above.

Tests (real captures and writes into a temporary `org-directory`):
`/usr/bin/emacs -Q --batch -l doom/test/notes-test.el -f
ert-run-tests-batch-and-exit`, and the same for
`doom/test/notes-tools-test.el`.

## Hyprland desktop

A Hyprland session beside Plasma: pick it at the login screen, Plasma stays
the fallback and keeps its own settings. `hypr/`, `waybar/` and `mako/` are
linked into `~/.config` by `install.sh`.

### Login screen

Hyprland has no login screen of its own. `./deps.sh --greeter` (Arch)
replaces SDDM, Plasma's, with greetd and tuigreet: a text login in the
console, in the active theme, without KDE.

- It remembers the last user and their session; Hyprland is the default.
  The key hints along its bottom edge pick another session from
  `/usr/share/wayland-sessions` (Plasma, COSMIC, GNOME, Hyprland under
  uwsm) or shut down.
- The colours: `theme/build.py` writes the console's 16 colours
  (`console/vtrgb`, the background first) and greetd's config
  (`greetd/config.toml`, the accent named as a console colour, since
  tuigreet takes names only). The greeter user can't read `~`, so
  `--greeter` copies them into `/etc`, with `setvtrgb.service`
  (`systemd/`) setting the colours before greetd starts. Rerun it after
  switching themes.
- The login password still unlocks the GNOME keyring and KWallet:
  `greetd/pam`, installed as `/etc/pam.d/greetd`, has SDDM's keyring lines.
- It takes effect at the next boot. If it doesn't come up, log in on a
  console (Ctrl+Alt+F2) and go back to SDDM:
  `sudo systemctl disable greetd && sudo systemctl enable sddm`.
- greetd waits for the boot to finish and has VT1 to itself
  (`systemd/greetd-tty.conf`, installed as a drop-in for greetd.service):
  without it, greetd started mid-boot, felt laggy, and boot lines printed
  over the login screen.
- For a quiet boot before it (no kernel or systemd progress on the
  console), add `quiet loglevel=3 systemd.show_status=auto
  rd.udev.log_level=3` to `/etc/kernel/cmdline`, then run `sudo
  reinstall-kernels` (EndeavourOS; `sudo kernel-install add` elsewhere).
  Not automated: a mistake there can stop the machine from booting.

```sh
./deps.sh --skip-base --hyprland   # Arch only
./install.sh                       # move a real ~/.config/hypr, waybar or mako away first
```

| Want | Key or click |
| --- | --- |
| Terminal: Ghostty, joining zellij's `main` | `Super Return` |
| Files: Emacs's dired (dirvish), or COSMIC Files for drag and drop, phones and thumbnails | `Super E`, `Super Shift E` |
| Emacs (a frame on the daemon started at login) | `Super C` |
| Firefox | `Super B` |
| Launch an app (wofi) | `Super P` or `Super Space` |
| Lock | `Super L`; also after 10 min idle and before every suspend; the screens turn off after 30 min idle and the machine suspends after 1 h (`hypr/hypridle.conf`) |
| Lock, suspend, log out, reboot, shut down | `Super Escape`, or the bar's power button |
| Next / previous window, in order (not most-recent first) | `Alt Tab` / `Alt Shift Tab`, or `Super Tab` / `Super Shift Tab` |
| Focus, move, resize a window | `Super` + arrows, `Super Shift` + `h j k l`, `Super Alt` + `h j k l` |
| Workspace 1-10, send a window to 1-5 | `Super 1`..`0`, `Super Shift 1`..`5` |
| Wifi | click the bar's network pill: nmtui lists the networks in range and asks for the password; right-click edits saved networks |
| Power profile | click the bolt/scale/leaf in the bar: performance, balanced, power saver |
| Screen brightness | the brightness keys (`Fn F5` / `Fn F6`, held to repeat, also on the lock screen), or scroll on the bar's brightness pill: 5% steps, never below 5% (hidden without a backlight) |
| Screenshot of a region, then copy it, save it to `~/Pictures/Screenshots`, or both | `Print` or `Super Shift S` |
| Screenshot of a region into an org file (`org-download-screenshot`) | grim and slurp under Hyprland, spectacle under Plasma (`doom/lisp/documents.el`) |
| Dismiss a notification | click it |
| See the agents, and which one waits | Emacs's agents list, above `main`'s shell and below treemacs in every project workspace; `C-c o a` focuses it (see [Terminals and crashes](#terminals-and-crashes)) |
| Review an agent's changes and send it comments | RET on its project's heading in the agents list, then `C-c l c` on lines of the diff and `C-c l s` (see [Reviewing an agent's work](#reviewing-an-agents-work)) |

- GPU pill (`waybar/gpu.sh`): an NVIDIA or AMD card's usage and VRAM, red at
  90% full; hidden without one, and a sleeping laptop dGPU isn't woken.
- Notifications are mako's, top right. The battery warns at 15% and, until
  clicked, at 5%, even over a fullscreen window.
- Colours come from this repo's own themes, ember, sanguine, disclosure,
  spaceship, blackhole, orbital, rogue or warp (see [Theme](#theme)).
- Wallpaper: `~/Pictures/wallpaper.jpg`, a symlink per machine (black
  without it). Change it with `ln -sf <image> ~/Pictures/wallpaper.jpg`, then
  `pkill hyprpaper; hyprpaper &`.
- The laptop's screen (eDP-1) is always on the right of an external one; the
  mouse and TrackPoint scroll naturally, like the touchpad.
- Caps Lock is a second Ctrl (`kb_options = "ctrl:nocaps"` in
  `hypr/hyprland.lua`); there is no Caps Lock key left.
- `Super M` quits Hyprland without asking.
- `Hyprland --verify-config -c hypr/hyprland.lua` checks syntax and option
  names, not dispatcher arguments.

## WSL2

On a WSL2 install (Ubuntu at work), `./deps.sh` adds a WSL step to the base
set: WSL's defaults, not this config, made the shell and Emacs slow there.

- `wsl/wsl.conf` becomes `/etc/wsl.conf`: no Windows PATH
  (`appendWindowsPath=false`), whose `/mnt/c` directories the shell,
  starship and Emacs searched for every command, and systemd for the user
  services (llama-server). zshrc names the Windows tools still wanted:
  `explorer`, `cmd`, `powershell`, `wsl`, `clip`.
- `wsl/wslconfig` becomes Windows' `%UserProfile%\.wslconfig`: mirrored
  networking (the same localhost on both sides, better with VPNs; Windows
  11 22H2+), memory given back to Windows gradually, a virtual disk that
  shrinks again. Memory and processors are left commented, per machine.
- Neither file replaces one with other settings: the step stops and shows
  both, to merge by hand.
- `wslu`'s `wslview` opens links in Windows' browser, from the shell
  (`BROWSER`) and from Emacs.
- A Windows terminal starting `wsl.exe` (Alacritty) sets `TERM` on the
  Windows side only, so zsh started as a dumb terminal; zshrc now sets
  `xterm-256color` there, except in Emacs's own shells, which want `dumb`.
- WSL reads these at its next start: in Windows `wsl --shutdown`, reopen
  the distro, then `doom env` (its snapshot still holds the old PATH) and
  restart the Emacs daemon.
- Keep projects in `~`: anything under `/mnt/c` crosses into Windows on
  every file access. If IT allows it, excluding WSL's virtual disk from
  Windows Defender's scans helps too.
- To compare before and after: `time zsh -i -c exit`, and Emacs's startup
  time in `*Messages*`. `echo $PATH` shows no `/mnt/c` once it's applied.

## Long URLs

Zellij links a wrapped URL only up to the end of its first row
([zellij#3436](https://github.com/zellij-org/zellij/issues/3436)), so use a picker:

| Where | Key |
| --- | --- |
| Zellij, any terminal | `Alt u`: Enter opens, `Ctrl-y` copies |
| Emacs buffer outside Zellij (`M-x ghostel`) | `C-c o u` |
| Ghostty | `Ctrl`+click opens (`Shift+Ctrl`+click inside Zellij, which takes the mouse otherwise); for a wrapped URL, Zellij's `Alt u` |

Claude Code follows the terminal's colours with `/theme` → "Dark
mode (ANSI colors only)". The choice lives in `~/.claude.json`, outside this
repo, so pick it once per machine.

## Theme

The repo's own themes colour Emacs, Ghostty, zellij, starship, zsh
highlighting, Waybar, the window borders, hyprlock and mako alike. Eight
palettes, in `theme/palettes/`:

- **ember**: near-black, slightly cool greys, clear saturated hues.
- **sanguine**: blood red and cold steel on black; neutral greys, so the
  black stays black, and muted cool terminal hues, so red dominates.
- **disclosure**: phosphor and acid greens on black, with violet constants
  as the one alien colour; the other terminal hues are muted so green
  dominates.
- **spaceship**: a starship's bridge at night: a navy background, lifted
  from black, off-white text and soft hues; periwinkle keywords, ice
  functions, sky types, amber strings and violet constants.
- **blackhole**: for reading in a dark room: a deep black with a steel
  cast, ash greys and silver text rather than white. Code is mostly greys,
  after ashen.nvim: keywords recede in a dim ash, names stand out in
  bright silver, and colour is kept for copper strings, gold types and
  teal constants, so red only ever means an error.
- **orbital**: a spacecraft's instrument panel for long sessions, day and
  night: dark slate lifted from black, ranked greys for the code's
  structure, cyan names, amber strings, violet constants, an amber cursor
  and search matches; semi-bold definitions and italic comments.
- **rogue**: an AI gone rogue, orbital's frame recoloured: a cold, neutral
  black, white text, and red as its eye and nothing else shouting: the
  cursor, search, scarlet function names and dim-red keywords, with
  rose-grey strings and amber constants, the one warm warning. Green and
  blue stay, muted, for diffs and test output.
- **warp**: the NES console's own colours on a black night sky, with
  neutral greys; red keywords, sky functions, pipe-green strings, coin-gold
  constants. Code takes the medium colours, the terminal's bright slots
  the brightest.

How it fits together:

- A palette holds every colour: seven greys from the background to the
  text, seven hues with brighter variants for the terminal, the five syntax
  colours (a hue, `bright.<hue>`, or a `#rrggbb` of their own), the accent
  (the hue that marks the active workspace and window, the lock screen
  ring, zellij's selected tab and pane, notification borders and Emacs's
  mode line bar) and the contrast targets. An optional `[style]` adds
  type and two hues: a weight and slant for each syntax role and for
  comments (`normal`, `italic`, `semi-bold`, `bold`, `semi-bold italic`,
  `bold italic`), and the hue of the cursor and of search matches, in
  Emacs and Ghostty. A palette without one keeps doom-themes' type and a
  plain cursor; orbital and rogue have one.
- `theme/theme` names the default palette, committed. A machine that
  wants another names it in `theme/theme.local` (same format, gitignored),
  so `git status` stays clean and pulls don't conflict. Every palette is an
  Emacs theme too, so `M-x load-theme` tries one without switching.
- To switch on this machine:
  `echo sanguine > theme/theme.local`, then `hyprctl reload` (outside
  Hyprland, `theme/build.py --verbose`), then restart the Emacs daemon
  and open new shells and zellij sessions. `rm theme/theme.local` goes
  back to the default. In a terminal the build says which theme it
  applied. A zellij session started before the running Hyprland keeps a
  dead instance in its environment, so plain `hyprctl` can't connect;
  zshrc's `hyprctl` wrapper picks the live one (new shells, or `exec zsh`).
- `theme/build.py` checks every palette (each colour's contrast against
  the background: text 12:1, comments 5:1, line numbers 3:1, hues 4.5:1)
  and writes the active one into the apps. These outputs depend on the
  machine's choice, so they are gitignored, and a new clone has them once
  `install.sh` (or Hyprland) runs the build: `ghostty/theme`,
  `zellij/themes/active.kdl`, `waybar/colors.css`, `hypr/colors.conf` and
  `colors.lua`, `zsh-theme.zsh` (which `zshrc` sources), and `starship.toml`
  and `mako/config`, filled in from their templates `starship.toml.in` and
  `mako/config.in`: edit the templates, not the generated files. Only
  `doom/themes/<name>-theme.el`, one per palette, is committed.
- After an edit, `hyprctl reload` runs the build and reloads the borders,
  Waybar, mako and open Ghostty windows; an error shows as a notification
  and the last good colours stay. New zellij sessions, new
  shells and a restarted Emacs daemon pick up the rest. Outside Hyprland,
  run `theme/build.py --verbose`.
- Around the colours, whatever the palette (`doom/lisp/ui.el`): JetBrains
  Mono (Nerd Font) 14 in Emacs and its Mono variant at 10 in Ghostty (the
  same font in Waybar, mako and the lock screen), 12 px of padding around
  Emacs's windows, a little line spacing where text is read (code, prose,
  config; not terminals, whose rows it would break), and a
  mode line kept to an editor's readouts: no clock or battery, which Waybar
  shows, no minor modes, the encoding only when it isn't UTF-8 with LF, and
  an unsaved buffer marked in the cursor's colour.
- A new palette: copy one in `theme/palettes/` under a new name (lowercase
  letters, digits, `-`) and edit it; the build gives it an Emacs theme.
- `theme/build.py --check` fails when an output is out of date, and
  `cd theme && pytest` runs its tests.

## Local LLM (llama.cpp)

gptel (and pi) talk to a local `llama-server` on port 9091 that offers every
model of the machine's presets file and loads the one asked for; gptel reads
the list from the server. Emacs side: `doom/lisp/llm.el`, `doom/lisp/llm-tools.el`.

| File | GPU | Models (gptel names) |
| --- | --- | --- |
| `llama/home.ini` | 8 GB | `gemma-4-26b-a4b` (default; most experts in system RAM, about 7 GB), `gemma-4-12b` |
| `llama/work.ini` | 24 GB | `qwen4-35b-a3b` (default; part in system RAM, 32 GB or more), `gemma-4-26b-a4b`, `qwen3-coder-30b`, `gemma-4-31b` |

Install with `./deps.sh --skip-base --llama` (any distro, re-run to update).
Then, once per machine, create the API key the server and gptel share (never
committed) and enable the user service, `@home` or `@work` after the presets file:

```sh
mkdir -p ~/.config/llama-server
(umask 077 && openssl rand -hex 32 > ~/.config/llama-server/api-key)
systemctl --user daemon-reload
systemctl --user enable --now llama-server@home   # work machine: llama-server@work
```

| Task | Command (`@work` on the work machine) |
| --- | --- |
| State | `systemctl --user status llama-server@home` |
| Logs, first download | `journalctl --user -u llama-server@home -f` |
| Reload the presets | `systemctl --user restart llama-server@home` |
| Free the GPU for now | `systemctl --user stop llama-server@home` |
| Stop starting at login | `systemctl --user disable --now llama-server@home` |

- One model in VRAM at a time, reachable from localhost only, never from a web
  page, and only with the key (flags in `systemd/llama-server@.service`).
- A model downloads into `~/.cache/huggingface` on first use (15-18 GB for the
  work models); that first request waits for it.
- `home.ini`'s model frees the GPU after 5 idle minutes (`sleep-idle-seconds`),
  and the next request reloads it. On this laptop suspend copies VRAM to disk
  and back, so a loaded model makes sleep take 10 s and wake 5 s longer.

### gptel tools

Reading tools run without asking; the ones that write (`write_file`,
`remember`, `add_to_daily_note`, `create_note`) wait for `C-c C-c` (run) or
`C-c C-k` (reject). No tool reaches remote paths, `.gpg`/`.age` files or
`my/gptel-tool-denied-paths` (`~/.ssh`, `~/.gnupg`, `~/.password-store`,
`~/.aws`, `~/.extra_config`, ...). The exception is `~/org/secrets`: with the
llama-cpp backend, `read_file`, `read_buffer` and `search_secrets` decrypt
those notes, read only (see [Secrets](#secrets)).

### pi on the local model

`pi-local` starts it. It uses the loaded model, searches the notes in
`~/notes` (or `$MY_NOTES_DIR`), and `pi/guard.ts` gives it gptel's rules:
reading runs, `edit`/`write` ask, no `bash`, the same denied paths plus
`/proc`. Don't `/login llama.cpp` in pi: a stored key wins over the key file
and goes stale.

### pi on a cloud model

Plain `pi` uses the provider set up on each machine, never in this repo: at
work GitHub Copilot, at home none (pi-local only), so the agent menu offers
it at work only. To set up a machine:

1. `pi`, then `/login github-copilot` (leave the domain blank for
   github.com) and enter the code it shows on GitHub. The login goes to
   `~/.pi/agent/auth.json`.
2. `/model`, highlight a Copilot model and press `Ctrl+S` to save it as
   the default: it goes to `defaultProvider` and `defaultModel` in
   `~/.pi/agent/settings.json`, which is what makes the menu offer `pi`.

That file isn't linked from this repo, since it holds this per-machine
default (and `deps.sh`'s packages, and pi's own markers). What every machine
shares is in `pi/settings.json`, which `install.sh` merges into it: re-run
`install.sh` after changing it. Today that's compaction for the local models.
pi caps an answer at the context left after a fixed 4096-token margin, and by
default compacts only within 16k tokens of the window and keeps the last 20k,
which on a 16k or 32k window either never compacts or compacts every turn and
leaves a few hundred tokens to answer in. The overrides compact 8k from the
window and keep 8k (4k for the 16k `gemma-4-12b`).

What brings it close to Claude Code lives in `pi/extensions/`, linked to
`~/.pi/agent/extensions`, so every pi loads it (pi-local too, where
`pi/guard.ts` still allows only its file tools):

- `secrets.ts`: the secrets and credentials rules (see [Secrets](#secrets)).
- `confirm-bash.ts`: asks before a command that is hard to undo or reaches
  credentials (recursive or forced `rm`, `sudo`, force-push, `reset
  --hard`, `curl | sh`, `~/.ssh`...); without a terminal to ask in, it's
  refused, and the model is told not to look for another way.
- `status.ts`: tells the terminal what pi does (OSC 7501, as Claude Code
  does), so the agents list, the mode-line count and notifications show pi
  working, waiting for you, or done.
- `plan-mode/`: `Shift+Tab` (or `/plan`) switches between work mode and a
  read-only plan mode, as in Claude Code; the footer shows `⏸ plan`. pi
  proposes a numbered plan and asks before executing it; `/plan-steps`
  shows progress. Subagents started in plan mode are read-only too (no
  edit or write, the same read-only bash), and agents that can write
  files, such as `worker`, are refused: research goes to scout, planner
  or reviewer. pi binds Shift+Tab to cycling the thinking level and
  won't let an extension take it, so `pi/keybindings.json` (linked to
  `~/.pi/agent/keybindings.json`) moves that to `Alt+T`, Claude Code's
  thinking key.
- `todo.ts`: a todo list the model keeps; `/todos` shows it.
- `subagent/`: a `subagent` tool that hands a task to another pi with its
  own context, alone, in parallel or chained. The agents are
  `pi/agents/*.md` (scout, planner, reviewer, worker), the workflows
  `pi/prompts/*.md` (`/implement`, `/scout-and-plan`,
  `/implement-and-review`); all use the default model but the worker.

Like Claude Code with its `implementer`, pi splits the work: the default
model (saved with Ctrl+S, a top Copilot model) orchestrates, and hands small,
fully specified tasks to the `worker` subagent (`pi/agents/worker.md`) on a
cheaper model, `model: sonnet` (a pattern over the Copilot models; change it
there if the plan names it otherwise, e.g. `gpt-5-mini`, and `pi
--list-models` shows them). The worker has no `subagent` tool, so it never
delegates in turn. The rules for when to delegate, reviewing its diff, and
parallel workers in their own git worktrees are in `pi/APPEND_SYSTEM.md`,
linked to `~/.pi/agent/APPEND_SYSTEM.md`. pi-local, whose own
`--append-system-prompt` replaces that file, doesn't delegate.

`todo.ts`, `plan-mode/` and `subagent/` are pi's own examples (MIT, from
pi 1.8.0), copied so that what runs is what was reviewed. `node --test
pi/test/` tests the rest.

Web access is [pi-web-access](https://pi.dev/packages/pi-web-access),
pinned to 0.48.0 by `deps.sh` (`pi install`, recorded in pi's
`settings.json`): `web_search` (Exa by default, no key), `fetch_content`
(pages, GitHub, PDFs, videos) and `source_check`. It's third-party code
running inside pi, reviewed at that version: its browser-cookie and remote
fetching options stay off, and `secrets.ts` checks the local paths
`fetch_content` is given. pi-local can't use it (`guard.ts`).

### Add or change a model

Add a section to the presets file and restart the server. The section name is
the name gptel shows, the keys are `llama-server` flags without dashes, and
`[*]` holds what every model shares:

```ini
[my-model]
hf-repo = ggml-org/<repo>-GGUF:<quant>   ; the quants a repo offers are listed on Hugging Face
c = 32768                                ; context size; keep it at 16384 or more (the tools assume 16k)
load-on-startup = true                   ; optional, one model per file: the default
```

On first use, check the context it got and that it fits in VRAM; lower `c` if it
spills onto the CPU:

```sh
curl -s 'localhost:9091/props?model=gemma-4-26b-a4b' | grep -o '"n_ctx":[0-9]*'
nvidia-smi --query-gpu=memory.used,memory.total --format=csv
```

## Secrets

Confidential notes go in `~/org/secrets`, one `*.org.gpg` file each: Emacs
encrypts them to your GPG key on save and decrypts them on open, asking for
the passphrase in the minibuffer. Only the local model may read them.

Each machine has its own key, so notes stay on the machine that wrote them:
a note from home doesn't open at work, and the other way round.

### Set up a machine

1. Run `./install.sh` and check that it got to the end. If Claude Code ran
   there before, `~/.claude/settings.json` is a plain file and the script
   stops at it: move it away and run it again. Anything in the old file that
   holds a credential (an `env` block with an API key) goes in
   `~/.extra_config`, never in the committed `agents/claude-settings.json`.
2. Run `rtk init -g --no-patch` for `~/.claude/RTK.md`, which `CLAUDE.md`
   imports; `--no-patch` leaves the committed settings alone, whose hook is
   already rtk's. It also appends an `@RTK.md` line to `agents/CLAUDE.md`,
   which imports it already: `git checkout agents/CLAUDE.md`.
3. Create the key. Pick a strong passphrase, and name the machine in the
   comment so the keys are easy to tell apart:

   ```sh
   gpg --quick-generate-key 'Your Name (secrets, work) <you@example.org>' default default 2y
   gpg --list-secret-keys --keyid-format long
   ```

4. If that list shows more than one key (an older or work key), tell Emacs
   which one encrypts the notes, in `doom/extra_config.el`. Use the new key's
   fingerprint, the long hex line under `sec`; an email shared by several
   keys is ambiguous:

   ```elisp
   (setq my/secrets-recipient "0123456789ABCDEF0123456789ABCDEF01234567")
   ```

   With a single key there is nothing to set. With none, or several and no
   setting, saving a note stops and says so, rather than falling back to a
   passphrase.
5. Back the key up somewhere safe and offline (a USB stick, a password
   manager): without it, that machine's notes are lost. Keep the revocation
   certificate gpg made in `~/.gnupg/openpgp-revocs.d/` with it.

   ```sh
   gpg --export-secret-keys --armor FINGERPRINT > /safe/place/secrets-key-work.asc
   ```

6. Restart the Emacs daemon, so `doom/lisp/secrets.el` loads.
7. Check what the protection assumes of the machine: `findmnt /tmp` should
   say `tmpfs` (notes pass through `/tmp` while decrypting), and `lsblk -f`
   should show the disk and swap on `crypto_LUKS` (decrypted text in memory
   can be swapped out).
8. Check it works: saving `~/org/secrets/plain.org` is refused; a
   `~/org/secrets/test.org.gpg` saves without asking for a key and asks for
   the passphrase when opened again; gptel on llama-cpp answers from it; in
   Claude Code, reading `~/org/secrets` is refused.

### Use

- `C-x C-f ~/org/secrets/NAME.org.gpg` creates or opens a note; any name
  ending in `.gpg` is encrypted on save.
- In a gptel chat on llama-cpp, ask about your private notes: the model
  searches them with `search_secrets` and opens them with `read_file`.
- To restore a key on a reinstalled machine:
  `gpg --import /safe/place/secrets-key-work.asc`, then trust it with
  `gpg --edit-key FINGERPRINT`, `trust`, `5`, `quit`.

### What protects them

gpg-agent forgets the passphrase 10 minutes after its last use and an hour
after you typed it (`gnupg/gpg-agent.conf`). While it remembers, any process
running as you can decrypt without asking, which is what the rest guards
against:

- **Emacs** (`doom/lisp/secrets.el`): no plaintext file can be written into
  the directory (saves, copies, attachments, exports; name it `*.gpg`).
  Auto-save and undo history files are off for encrypted files. Text you
  copy from them stays out of the saved kill ring and registers, and the
  directory stays out of recent files and saved positions. Checkers are off
  in their buffers.
- **gptel**: only the llama-cpp backend gets the notes, through the tools.
  A chat that holds text from them (or is sent from one, or has one in its
  context) refuses any other backend.
- **Claude Code**: deny rules and `agents/hooks/secrets-guard.sh` (a
  PreToolUse hook) refuse its file tools on the directory and on any
  `.gpg`/`.age` file, and any Bash command naming them, gpg or
  `emacsclient --eval`. In Emacs, claude-code-ide doesn't send the selection
  or current file from these buffers, and its tools refuse to open them.
  The rules and the hook are in `agents/claude-settings.json`, which
  `install.sh` links. Since the hook matches words, a commit message naming gpg is refused as
  well: Claude writes it to a file and uses `git commit -F`.
- **pi**, local or cloud: `pi/extensions/secrets.ts` hands each tool call, in
  Claude Code's form, to the same `secrets-guard.sh`, so one script decides
  for both agents, and keeps pi's file tools out of the credential paths
  `pi/guard.ts` lists. pi-local also refuses every encrypted file itself.
- **org-roam** (`doom/lisp/notes.el`): no file in the directory and no
  `.gpg`/`.age` file counts as a note (`org-roam-file-p` is advised), so
  none is decrypted into `org-roam.db`. The agenda's file pattern skips
  encrypted files too. `doom/test/notes-test.el` checks both.
- **The Emacs tools** (see [Emacs tools for the agents](#emacs-tools-for-the-agents)):
  agents reach the running Emacs through them, not through `emacsclient
  --eval`. `eval_elisp` refuses code naming the secrets, encrypted files or
  epa/epg without asking, and asks you about the rest; no tool reads a
  secret file, shows a variable's value, a backtrace's arguments, or a
  `*Messages*` line naming the secrets. The notes' search, where it's
  offered over MCP, refuses the directory and drops its files from results,
  whatever gptel's backend is.

What this doesn't cover:
- the system clipboard, which any program can read (`wl-paste`);
- the few moments a note spends decrypted in `/tmp`, which is RAM here, while
  Emacs opens it or `search_secrets` runs;
- what you type in searches and the minibuffer, which savehist keeps;
- a gptel chat you save to a file;
- a Bash command built to hide what it reads: only a sandbox would stop that.
