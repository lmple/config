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
if [[ ! -e "$ORG_DIR/.git" ]]; then
  log "$ORG_DIR is not a git repository: nothing to back up"
  exit 0
fi

cd "$ORG_DIR"
# One git can't read is an error: git fails, or finds the one around it
top="$(git rev-parse --show-toplevel 2>&1 || true)"
if [[ "$top" != "$(pwd -P)" ]]; then
  trap - ERR
  alert "$ORG_DIR/.git is broken, git says: $top"
  exit 1
fi

git add --all
# What is in secrets/ must be encrypted (doom/lisp/secrets.el). A file that
# isn't stays out of the commit; the rest is backed up before this fails.
# Through a file: git failing to list them must stop this, not look like none
listed="$(mktemp)"
trap 'rm -f "$listed"' EXIT
git ls-files -z -- secrets ':(exclude,glob)secrets/**/*.gpg' >"$listed"
plain=()
while IFS= read -r -d '' file; do
  plain+=("$file")
done <"$listed"
if ((${#plain[@]})); then
  git --literal-pathspecs reset --quiet -- "${plain[@]}"
fi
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

if ((${#plain[@]})); then
  trap - ERR
  alert "not encrypted, so not backed up: ${plain[*]}"
  exit 1
fi
