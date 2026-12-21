#!/usr/bin/env bash
# Back up the notes: commit what changed in ~/org and push it to the remote
# this machine set (README, "Second brain"). system/org-backup/org-backup.timer runs it
# hourly; by hand it's org-backup (linked by bootstrap.py). Without a git
# repository of its own at ~/org it does nothing: a machine opts in with git
# init and a remote. ORG_BACKUP_DIR names another directory, for the tests.
set -Eeuo pipefail

readonly ORG_DIR="${ORG_BACKUP_DIR:-$HOME/org}"

log() { printf 'org-backup: %s\n' "$*" >&2; }

# A failed backup must not go unseen: the error goes to the journal, and to
# the desktop when there is one to notify (not always under WSL)
alert() {
  log "$1"
  if command -v notify-send >/dev/null; then
    notify-send --app-name='org backup' --urgency=critical 'Notes backup failed' "$1" ||
      log 'notify-send failed too'
  fi
}
trap 'alert "failed at line $LINENO (exit $?); journalctl --user --unit org-backup"' ERR

# ORG_DIR's own repository only: one around it (a dotfiles repo in ~, say)
# must not take the notes. Not being one is the opt-out, not an error.
if [[ ! -d "$ORG_DIR" ]] ||
  [[ "$(git -C "$ORG_DIR" rev-parse --show-toplevel 2>/dev/null || true)" != "$(realpath "$ORG_DIR")" ]]; then
  log "$ORG_DIR is not a git repository: nothing to back up"
  exit 0
fi

cd "$ORG_DIR"
git add --all
if git diff --cached --quiet; then
  log 'nothing changed'
else
  # date's format and uname -n: macOS's have no --iso-8601 or --nodename
  git commit --quiet --message="backup $(date +%Y-%m-%dT%H:%M%z) from $(uname -n)"
  log 'committed'
fi

# Every run, not only after a commit: a push that failed earlier (offline, no
# VPN) goes out with this one
if ! output="$(git push --quiet 2>&1)"; then
  trap - ERR
  alert "push failed: $output"
  exit 1
fi
log 'pushed'
