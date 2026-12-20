#!/usr/bin/env bash
# Symlink the configs into ~ and ~/.config. Safe to re-run, from any directory.
set -euo pipefail

# The repo is where this script lives, not the caller's directory: with
# $(pwd), running it from elsewhere linked to files that don't exist.
REPO_DIR="$(dirname "$(realpath "$0")")"
readonly REPO_DIR

# Point DEST at SRC (relative to the repo). An existing symlink is replaced,
# so a re-run is a no-op; a real file or directory stops the script instead,
# since `ln -sfn` would put the link inside a directory or a plain `ln -s`
# would fail halfway.
link() {
  local src="$REPO_DIR/$1" dest="$2"
  if [[ -e "$dest" && ! -L "$dest" ]]; then
    printf 'error: %s exists and is not a symlink; move it away and re-run\n' "$dest" >&2
    exit 1
  fi
  mkdir -p "$(dirname "$dest")"
  ln -sfn "$src" "$dest"
  printf '%s -> %s\n' "$dest" "$src"
}

# Merge SRC (relative to the repo) into the JSON file DEST, SRC's values
# winning; objects merge key by key, anything else is replaced. For a file the
# app also writes to, where a link would carry one machine's settings to the
# others.
merge_json() {
  local src="$REPO_DIR/$1" dest="$2" tmp
  if [[ ! -e "$dest" ]]; then
    # mkdir, then install: macOS's install has no -D
    mkdir -p "$(dirname "$dest")"
    install -m 644 "$src" "$dest"
  else
    tmp="$(mktemp "$dest.XXXXXX")"
    jq --slurp '.[0] * .[1]' "$dest" "$src" >"$tmp" || {
      rm -f "$tmp"
      exit 1
    }
    chmod --reference="$dest" "$tmp"
    mv "$tmp" "$dest"
  fi
  printf '%s <- %s (merged)\n' "$dest" "$src"
}

link zshrc "$HOME/.zshrc"
link starship.toml "$HOME/.config/starship.toml"
# The whole directory: Ghostty reads config.ghostty and the generated theme
# next to it
link ghostty "$HOME/.config/ghostty"
# On a Mac, config.ghostty's os.ghostty is macOS's settings (README, "macOS")
if [[ "$(uname -s)" == Darwin ]]; then
  link ghostty/macos.ghostty "$REPO_DIR/ghostty/os.ghostty"
fi
link doom "$HOME/.config/doom"
# The Linux desktop, the systemd services (the local model's, the notes'
# backup) and the desktop's link handler: macOS has none of them (README,
# "macOS")
if [[ "$(uname -s)" != Darwin ]]; then
  # Hyprland session (picked at the login screen; Plasma stays the fallback)
  link hypr "$HOME/.config/hypr"
  link waybar "$HOME/.config/waybar"
  link mako "$HOME/.config/mako"

  # llama-server presets and its user service (enable it per machine, see README)
  link llama "$HOME/.config/llama"
  link systemd/llama-server@.service "$HOME/.config/systemd/user/llama-server@.service"
  # The embedding server for Emacs's notes search (README, "Memory and search
  # by meaning"); enable it once per machine
  link systemd/llama-embed.service "$HOME/.config/systemd/user/llama-embed.service"
  # The notes' backup (README, "Second brain"): hourly, once ~/org is a git
  # repository with a remote; enable the timer once per machine
  link systemd/org-backup.sh "$HOME/.local/bin/org-backup"
  link systemd/org-backup.service "$HOME/.config/systemd/user/org-backup.service"
  link systemd/org-backup.timer "$HOME/.config/systemd/user/org-backup.timer"
  # org-protocol links (Firefox's capture bookmarks, README "Second brain") go
  # to the Emacs daemon; xdg-mime records the choice in ~/.config/mimeapps.list
  link doom/org-protocol.desktop "$HOME/.local/share/applications/org-protocol.desktop"
  # deps.sh installs xdg-utils: on a fresh system, install.sh's second run
  # does this (README, "Setup")
  if command -v xdg-mime >/dev/null; then
    xdg-mime default org-protocol.desktop x-scheme-handler/org-protocol
  else
    echo "xdg-mime isn't installed yet: re-run install.sh after deps.sh for org-protocol links"
  fi
fi
# Firefox's preferences (README, "Firefox"), in the profile it opens. Firefox
# makes its profile on first start, so a fresh machine links it on a re-run.
firefox_profile="$("$REPO_DIR/firefox/profile.sh")"
if [[ -n "$firefox_profile" ]]; then
  link firefox/user.js "$firefox_profile/user.js"
else
  echo "Firefox has no profile yet: start it once, then re-run install.sh"
fi
# pi on that server: its launcher and guard, and the provider in pi's own
# directory, linked as a file since ~/.pi/agent also holds pi's logins
link pi "$HOME/.config/pi"
link pi/models.json "$HOME/.pi/agent/models.json"
# What brings pi close to Claude Code (README, "pi"): the
# extensions every pi loads, the subagents' definitions and their workflows.
# Whole directories: pi keeps nothing else in them.
link pi/extensions "$HOME/.pi/agent/extensions"
link pi/agents "$HOME/.pi/agent/agents"
link pi/prompts "$HOME/.pi/agent/prompts"
# Shift+Tab switches plan and work mode, as in Claude Code: thinking-level
# cycling, which pi binds to it, moves to Alt+T (README, "pi")
link pi/keybindings.json "$HOME/.pi/agent/keybindings.json"
# The orchestrator's rules for handing tasks to the worker subagent
link pi/APPEND_SYSTEM.md "$HOME/.pi/agent/APPEND_SYSTEM.md"
# The same for a TOML file, keeping the file's mode (agents/merge_toml.py)
merge_toml() {
  python3 "$REPO_DIR/agents/merge_toml.py" "$REPO_DIR/$1" "$2"
  printf '%s <- %s (merged)\n' "$2" "$1"
}

# pi's settings.json also holds what each machine sets for itself: the
# default provider and model (docs/setup.org, "pi on a cloud model"), deps.sh's
# packages and pi's changelog markers. So it isn't linked: pi/settings.json
# holds only what every machine shares, merged over the local file. A key
# taken out of pi/settings.json stays in the local file until removed there.
merge_json pi/settings.json "$HOME/.pi/agent/settings.json"

# One set of coding rules for every agent. Each reads its own global file, in
# a directory that also holds its logins and sessions, so the file is linked,
# not the directory. Claude Code doesn't read AGENTS.md: its CLAUDE.md imports
# it and adds what only Claude needs. Claude Code's subagents (pi's are
# above) are the only thing in ~/.claude/agents, so that directory is linked
# whole.
link agents/AGENTS.md "$HOME/.claude/AGENTS.md"
link agents/CLAUDE.md "$HOME/.claude/CLAUDE.md"
link agents/subagents "$HOME/.claude/agents"
link agents/statusline.sh "$HOME/.claude/statusline.sh"
# User settings: model, plugins, the deny rules and hooks. Claude Code writes
# to it too (/model, /effort, /config), so its changes show up as a diff to
# review. The repo is public: never put a key or token here (its env block
# holds only switches: Code Mode's, telemetry off); those go in
# ~/.extra_config.
link agents/claude-settings.json "$HOME/.claude/settings.json"
# Keeps Claude Code out of ~/org/secrets (README, "Secrets"); ~/.claude/hooks
# also holds rtk's own files, so the files are linked. rtk-hook.sh runs rtk's
# hook but leaves Code Mode's commands alone (README, "Code Mode").
link agents/hooks/secrets-guard.sh "$HOME/.claude/hooks/secrets-guard.sh"
link agents/hooks/rtk-hook.sh "$HOME/.claude/hooks/rtk-hook.sh"
# Asks before every git push, `git -C dir push` included, which an ask
# rule can't match (README, on Claude Code's user settings)
link agents/hooks/push-guard.sh "$HOME/.claude/hooks/push-guard.sh"
# Lets an agent hand a task to a helper agent and get its report back
# (README, "Helpers that report back")
link agents/agent-helper "$HOME/.local/bin/agent-helper"
# Skills shared by the agents (README, "Project docs and map"): Claude Code
# reads ~/.claude/skills, pi and Codex ~/.agents/skills
link agents/skills/document-project "$HOME/.claude/skills/document-project"
link agents/skills/document-project "$HOME/.agents/skills/document-project"

# Encrypted notes, for the local model only (README, "Secrets"). Both
# directories are created 0700 first: gpg warns about a ~/.gnupg others can
# read, and link's mkdir -p would make it 0755.
install -d -m 700 "$HOME/.gnupg" "$HOME/org/secrets"
link gnupg/gpg-agent.conf "$HOME/.gnupg/gpg-agent.conf"
# A running agent rereads its cache times; with none running, this is a no-op.
# Not installed yet (a fresh Mac, before deps.sh), no agent runs either.
if command -v gpgconf >/dev/null; then
  gpgconf --reload gpg-agent
fi

# Every app's colours from the active theme (theme/theme, or this machine's
# theme/theme.local): they are gitignored, so a new clone has none until
# this runs. hyprland.lua runs it on every load too
"$REPO_DIR/theme/build.py" --verbose
link agents/AGENTS.md "$HOME/.pi/agent/AGENTS.md"

# Codex (README, "Agent setup"): the shared rules, its hooks, and the
# settings every machine shares, merged into its config.toml, which Codex
# writes to as well. Its login stays in ~/.codex, per machine.
# push-guard isn't among its hooks: Codex refuses an "ask" from a hook, and
# its sandbox has no network, so a push stops for your approval anyway.
link agents/AGENTS.md "$HOME/.codex/AGENTS.md"
link agents/codex/hooks.json "$HOME/.codex/hooks.json"
link agents/hooks/secrets-guard.sh "$HOME/.codex/hooks/secrets-guard.sh"
# Tells the agents list what Codex is doing, as pi's status extension does
link agents/hooks/codex-status.sh "$HOME/.codex/hooks/codex-status.sh"
# agent-helper's read-only codex (codex exec -p read-only)
link agents/codex/read-only.config.toml "$HOME/.codex/read-only.config.toml"
merge_toml agents/codex/config.toml "$HOME/.codex/config.toml"
# Codex's sandbox already guards ~/.aws when it runs in ~, with a folder of its
# own there; the deny rule on a missing ~/.aws asks for a file in the same
# place, and the sandbox won't start. An empty folder keeps both happy
# (test_merge_toml.py checks every such path is made here).
install -d -m 700 "$HOME/.aws"
