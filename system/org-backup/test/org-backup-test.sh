#!/usr/bin/env bash
# Tests for system/org-backup/org-backup.sh, against temporary repositories:
#   system/org-backup/test/org-backup-test.sh
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
readonly SCRIPT="$HERE/../org-backup.sh"

TMP="$(mktemp -d)"
readonly TMP
trap 'rm -rf "$TMP"' EXIT

# Git without the user's config (signing, hooks, default branch), and a
# notify-send that records what it was asked to show
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid
mkdir "$TMP/bin"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >>"%s/notified"\n' "$TMP" >"$TMP/bin/notify-send"
chmod +x "$TMP/bin/notify-send"
export PATH="$TMP/bin:$PATH"

failures=0
pass() { printf 'ok   %s\n' "$1"; }
fail() {
  printf 'FAIL %s\n' "$1"
  failures=$((failures + 1))
}
check() {
  local name="$1"
  shift
  if "$@"; then pass "$name"; else fail "$name"; fi
}

# Run the backup on DIR; its output in $out, its exit status in $status
backup() {
  status=0
  out="$(ORG_BACKUP_DIR="$1" "$SCRIPT" 2>&1)" || status=$?
}

commits() { git -C "$1" rev-list --count --all; }

# A notes repository at $TMP/org pushing to the bare $TMP/remote.git
git init --quiet --bare "$TMP/remote.git"
git init --quiet --initial-branch=main "$TMP/org"
echo '* first' >"$TMP/org/today.org"
git -C "$TMP/org" add --all
git -C "$TMP/org" commit --quiet --message=start
git -C "$TMP/org" remote add origin "$TMP/remote.git"
git -C "$TMP/org" push --quiet --set-upstream origin main

# Not a repository of its own: nothing happens, successfully
mkdir "$TMP/plain"
echo '* note' >"$TMP/plain/note.org"
backup "$TMP/plain"
check 'no repository: exits 0' test "$status" -eq 0
check 'no repository: says so' grep --quiet 'not a git repository' <<<"$out"
check 'no repository: none made' test ! -e "$TMP/plain/.git"

git init --quiet --initial-branch=main "$TMP/outer"
mkdir "$TMP/outer/org"
echo '* note' >"$TMP/outer/org/note.org"
backup "$TMP/outer/org"
check 'inside another repository: exits 0' test "$status" -eq 0
check 'inside another repository: it gets nothing' test "$(git -C "$TMP/outer" rev-list --count --all)" -eq 0

backup "$TMP/missing"
check 'missing directory: exits 0' test "$status" -eq 0

# A change is committed and pushed
echo '* second' >>"$TMP/org/today.org"
mkdir "$TMP/org/roam"
echo '#+title: New' >"$TMP/org/roam/new.org"
backup "$TMP/org"
check 'change: exits 0' test "$status" -eq 0
check 'change: committed' test "$(commits "$TMP/org")" -eq 2
check 'change: pushed' test "$(git -C "$TMP/remote.git" rev-parse main)" = "$(git -C "$TMP/org" rev-parse main)"
check 'change: new files included' git -C "$TMP/remote.git" cat-file -e main:roam/new.org

# Nothing changed: no empty commit
backup "$TMP/org"
check 'no change: exits 0' test "$status" -eq 0
check 'no change: no commit' test "$(commits "$TMP/org")" -eq 2

# The push fails: committed anyway, and the failure is shown
mv "$TMP/remote.git" "$TMP/remote-away.git"
echo '* third' >>"$TMP/org/today.org"
backup "$TMP/org"
check 'push fails: exits 1' test "$status" -eq 1
check 'push fails: committed locally' test "$(commits "$TMP/org")" -eq 3
check 'push fails: notified' grep --quiet 'push failed' "$TMP/notified"

# Back online: the next run pushes what the failed one couldn't
mv "$TMP/remote-away.git" "$TMP/remote.git"
backup "$TMP/org"
check 'back online: exits 0' test "$status" -eq 0
check 'back online: caught up' test "$(git -C "$TMP/remote.git" rev-parse main)" = "$(git -C "$TMP/org" rev-parse main)"

# Any other failure is shown too
rm -f "$TMP/notified"
touch "$TMP/org/.git/index.lock"
echo '* fourth' >>"$TMP/org/today.org"
backup "$TMP/org"
rm "$TMP/org/.git/index.lock"
check 'git fails: exits non-zero' test "$status" -ne 0
check 'git fails: notified' grep --quiet 'failed at line' "$TMP/notified"

# A repository git can't read isn't an opt-out
rm -f "$TMP/notified"
mkdir -p "$TMP/broken/.git"
backup "$TMP/broken"
check 'broken repository: exits non-zero' test "$status" -ne 0
check 'broken repository: notified, once' test "$(grep --count 'Notes backup failed' "$TMP/notified")" -eq 1
rm -f "$TMP/notified"
mkdir -p "$TMP/outer/broken/.git"
backup "$TMP/outer/broken"
check 'broken, inside another one: exits non-zero' test "$status" -ne 0
check 'broken, inside another one: notified' grep --quiet 'broken' "$TMP/notified"
check 'broken, inside another one: that one gets nothing' test "$(git -C "$TMP/outer" rev-list --count --all)" -eq 0

# An unencrypted file among the secrets stays here; the rest is backed up
rm -f "$TMP/notified"
mkdir -p "$TMP/org/secrets/sub"
echo cipher >"$TMP/org/secrets/ok.org.gpg"
echo cipher >"$TMP/org/secrets/sub/deep.org.gpg"
echo plain >"$TMP/org/secrets/oops one.org"
echo plain >"$TMP/org/secrets/sub/oops.org"
echo '* fifth' >>"$TMP/org/today.org"
backup "$TMP/org"
in_remote() { git -C "$TMP/remote.git" cat-file -e "main:$1" 2>/dev/null; }
not_in_remote() { ! in_remote "$1"; }
check 'plain secret: exits 1' test "$status" -eq 1
check 'plain secret: notified by name' grep --quiet 'secrets/oops one.org' "$TMP/notified"
check 'plain secret: not pushed' not_in_remote 'secrets/oops one.org'
check 'plain secret, deeper: not pushed' not_in_remote 'secrets/sub/oops.org'
check 'plain secret: encrypted ones pushed' in_remote 'secrets/ok.org.gpg'
check 'plain secret: encrypted, deeper, pushed' in_remote 'secrets/sub/deep.org.gpg'
check 'plain secret: the rest pushed' test "$(git -C "$TMP/remote.git" show main:today.org | tail -n 1)" = '* fifth'

# When git can't list them, nothing goes out
mkdir "$TMP/no-list"
cat >"$TMP/no-list/git" <<EOF
#!/usr/bin/env bash
[[ "\$1" != ls-files ]] || exit 1
exec "$(command -v git)" "\$@"
EOF
chmod +x "$TMP/no-list/git"
before="$(git -C "$TMP/remote.git" rev-parse main)"
echo '* sixth' >>"$TMP/org/today.org"
PATH="$TMP/no-list:$PATH" backup "$TMP/org"
check 'secrets not listed: exits non-zero' test "$status" -ne 0
check 'secrets not listed: nothing pushed' test "$(git -C "$TMP/remote.git" rev-parse main)" = "$before"

rm "$TMP/org/secrets/oops one.org" "$TMP/org/secrets/sub/oops.org"
backup "$TMP/org"
check 'plain secret gone: exits 0' test "$status" -eq 0

if ((failures == 0)); then echo "all passed"; else exit 1; fi
