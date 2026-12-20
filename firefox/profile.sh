#!/usr/bin/env bash
# Print the directory of the Firefox profile this machine opens, for
# install.sh to link user.js into; nothing when Firefox has never run.
#   firefox/profile.sh [FIREFOX_DIR]
# FIREFOX_DIR holds profiles.ini: ~/.config/mozilla/firefox since Firefox
# moved to XDG, ~/.mozilla/firefox before, ~/Library/Application
# Support/Firefox on macOS.
set -euo pipefail

die() {
  printf 'firefox/profile.sh: %s\n' "$*" >&2
  exit 1
}

root="${1:-}"
if [[ -z "$root" ]]; then
  root="${XDG_CONFIG_HOME:-$HOME/.config}/mozilla/firefox"
  [[ -f "$root/profiles.ini" ]] || root="$HOME/.mozilla/firefox"
  [[ -f "$root/profiles.ini" ]] || [[ "$(uname -s)" != Darwin ]] ||
    root="$HOME/Library/Application Support/Firefox"
fi
ini="$root/profiles.ini"
[[ -f "$ini" ]] || exit 0

# The profile an install opens is its [Install…] section's Default; a
# profile marked Default=1 is only the profile manager's choice, which an
# install overrides. Several installs with different profiles: which one is
# "the" browser is for you to say, so stop.
mapfile -t installs < <(awk -F= '
  /^\[/ { install = ($0 ~ /^\[Install/) }
  install && $1 == "Default" { print substr($0, 9) }
' "$ini" | sort -u)
case "${#installs[@]}" in
  0)
    path="$(awk -F= '
      /^\[/ { if (profile && chosen) { print (relative ? "rel:" : "abs:") path; exit }
              profile = ($0 ~ /^\[Profile/); chosen = 0; relative = 0; path = "" }
      profile && $1 == "Default" && $2 == "1" { chosen = 1 }
      profile && $1 == "IsRelative" { relative = ($2 == "1") }
      profile && $1 == "Path" { path = substr($0, 6) }
      END { if (profile && chosen) print (relative ? "rel:" : "abs:") path }
    ' "$ini" | head -n 1)"
    [[ -n "$path" ]] || die "no default profile in $ini"
    if [[ "$path" == rel:* ]]; then dir="$root/${path#rel:}"; else dir="${path#abs:}"; fi
    ;;
  1)
    if [[ "${installs[0]}" == /* ]]; then dir="${installs[0]}"; else dir="$root/${installs[0]}"; fi
    ;;
  *) die "several Firefox installs open different profiles in $ini: ${installs[*]}" ;;
esac
[[ -d "$dir" ]] || die "the profile in $ini is missing: $dir"
printf '%s\n' "$dir"
