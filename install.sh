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

link zshrc "$HOME/.zshrc"
link starship.toml "$HOME/.config/starship.toml"
link zellij "$HOME/.config/zellij"
# The whole directory: Ghostty reads config.ghostty and the generated theme
# next to it
link ghostty "$HOME/.config/ghostty"
# On a Mac, config.ghostty's os.ghostty is macOS's settings (README, "macOS")
if [[ "$(uname -s)" == Darwin ]]; then
  link ghostty/macos.ghostty "$REPO_DIR/ghostty/os.ghostty"
fi
link doom "$HOME/.config/doom"

# The Linux desktop and the local model's systemd services: macOS has
# neither (README, "macOS")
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
fi
# pi on that server: its launcher and guard, and the provider in pi's own
# directory, linked as a file since ~/.pi/agent also holds pi's logins
link pi "$HOME/.config/pi"
link pi/models.json "$HOME/.pi/agent/models.json"
# What brings pi close to Claude Code (README, "pi on a cloud model"): the
# extensions every pi loads, the subagents' definitions and their workflows.
# Whole directories: pi keeps nothing else in them.
link pi/extensions "$HOME/.pi/agent/extensions"
link pi/agents "$HOME/.pi/agent/agents"
link pi/prompts "$HOME/.pi/agent/prompts"
# Shift+Tab switches plan and work mode, as in Claude Code: thinking-level
# cycling, which pi binds to it, moves to Alt+T (README, "pi on a cloud model")
link pi/keybindings.json "$HOME/.pi/agent/keybindings.json"
# The orchestrator's rules for handing tasks to the worker subagent
link pi/APPEND_SYSTEM.md "$HOME/.pi/agent/APPEND_SYSTEM.md"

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
# holds only feature switches, such as Code Mode's); those go in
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
# Skills shared by both agents (README, "Project docs and map"): Claude Code
# reads ~/.claude/skills, pi ~/.agents/skills
link agents/skills/document-project "$HOME/.claude/skills/document-project"
link agents/skills/document-project "$HOME/.agents/skills/document-project"

# Encrypted notes, for the local model only (README, "Secrets"). Both
# directories are created 0700 first: gpg warns about a ~/.gnupg others can
# read, and link's mkdir -p would make it 0755.
install -d -m 700 "$HOME/.gnupg" "$HOME/org/secrets"
link gnupg/gpg-agent.conf "$HOME/.gnupg/gpg-agent.conf"
# A running agent rereads its cache times; with none running, this is a no-op
gpgconf --reload gpg-agent

# Every app's colours from the active theme (theme/theme, or this machine's
# theme/theme.local): they are gitignored, so a new clone has none until
# this runs. hyprland.lua runs it on every load too
"$REPO_DIR/theme/build.py" --verbose
link agents/AGENTS.md "$HOME/.pi/agent/AGENTS.md"
