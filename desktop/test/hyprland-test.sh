#!/usr/bin/env bash
# Tests for desktop/hypr/hyprland.lua: that the volume keys are bound, and its
# end, which loads the machine's own extra_config.lua. Against a stand-in for
# Hyprland's `hl`.
#   bash desktop/test/hyprland-test.sh
set -euo pipefail

if ! command -v lua >/dev/null; then
  echo "skipped: no lua here (Hyprland is for Arch only)"
  exit 0
fi

HERE="$(cd "$(dirname "$0")" && pwd)"
readonly CONFIG="$HERE/../hypr/hyprland.lua"
home="$(mktemp -d)"
trap 'rm -rf "$home"' EXIT
mkdir -p "$home/.config/hypr"
echo 'return {}' >"$home/.config/hypr/colors.lua"

# Every field of hl is a function returning hl again; binds are counted (their
# keys printed too when SHOW_KEYS is set) and notifications printed. No theme
# build, no signal to the running bar.
cat >"$home/run.lua" <<'EOF'
local binds = 0
hl = setmetatable({}, { __index = function(t) return t end, __call = function(t) return t end })
rawset(hl, "bind", function(keys)
    binds = binds + 1
    if os.getenv("SHOW_KEYS") then print("bound: " .. keys) end
end)
rawset(hl, "notification", { create = function(n) print("notified: " .. n.text) end })
io.popen = function() return nil end
os.execute = function() end
dofile(arg[1])
print("binds: " .. (binds > 20 and "all" or binds))
EOF
load() { HOME="$home" lua "$home/run.lua" "$CONFIG" 2>&1 | grep --invert-match "Theme not applied" || true; }

failures=0
check() { # NAME PATTERN OUTPUT
  if grep --quiet -- "$2" <<<"$3"; then
    printf 'ok   %s\n' "$1"
  else
    printf 'FAIL %s\n%s\n' "$1" "$3"
    failures=$((failures + 1))
  fi
}
extra="$home/.config/hypr/extra_config.lua"

# On one line, so that anything said besides the keys' count shows
check "none: nothing said" '^binds: all $' "$(load | tr '\n' ' ')"
keys="$(SHOW_KEYS=1 load)"
for key in XF86AudioRaiseVolume XF86AudioLowerVolume XF86AudioMute; do
  check "bound: $key" "^bound: $key\$" "$keys"
done
echo 'print("extra ran")' >"$extra"
check "one: loaded" '^extra ran$' "$(load)"
echo 'error("a mistake")' >"$extra"
out="$(load)"
check "a mistake in it: reported" '^notified: extra_config.lua: .*a mistake' "$out"
check "a mistake in it: the keys still work" '^binds: all$' "$out"

exit "$((failures > 0))"
