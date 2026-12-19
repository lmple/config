#!/usr/bin/env bash
# Tests for zellij/url-picker.sh --list, with zellij stubbed and only the
# tools macOS has on PATH (no tac):
#   zellij/test/url-picker-test.sh
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
readonly PICKER="$HERE/../url-picker.sh"
WORK="$(mktemp -d)"
readonly WORK
trap 'rm -rf "$WORK"' EXIT

mkdir -p "$WORK/bin"
for tool in bash grep awk sed cat; do
  ln -s "$(command -v "$tool")" "$WORK/bin/$tool"
done
# dump-screen prints the pane: oldest line first
cat >"$WORK/bin/zellij" <<'EOF'
#!/usr/bin/env bash
cat <<'SCREEN'
see https://a.example/one and
(see https://b.example/two)
https://x.example/Foo_(bar), then
https://a.example/one.
SCREEN
EOF
chmod +x "$WORK/bin/zellij"

expected='https://a.example/one
https://x.example/Foo_(bar)
https://b.example/two'
actual="$(PATH="$WORK/bin" "$PICKER" --list terminal_1)"
if [[ "$actual" == "$expected" ]]; then
  echo "ok   URLs newest first, once each, closing parens and dots handled"
  echo "all passed"
else
  printf 'FAIL URLs newest first\n  expected: %s\n  actual:   %s\n' "$expected" "$actual"
  exit 1
fi
