#!/usr/bin/env bash
# Runs every check of this repo in parallel: one line per check, then the
# end of the output of each that failed. Exits non-zero when one did. Tests
# are found by name (doom/test/*-test.el, */test/*-test.sh), so a new one
# runs without being listed here, committed or not.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"
# Short options: macOS's mktemp, rm, xargs and tail have no long ones
logs="$(mktemp -d)"
trap 'rm -rf "$logs"' EXIT

names=()
pids=()

# run NAME DIR COMMAND...: COMMAND in DIR, in the background, its output
# kept for the summary
run() {
  local name="$1" dir="$2"
  shift 2
  (cd "$dir" && "$@") >"$logs/${#names[@]}.log" 2>&1 &
  names+=("$name")
  pids+=("$!")
}

# The repo's files, those not committed yet included, the ignored ones not
files() {
  git ls-files --cached --others --exclude-standard "$@"
}

shellcheck_all() {
  files -z '*.sh' agents/agent-helper | xargs -0 shellcheck
}

while IFS= read -r test; do
  run "$test" . emacs -Q --batch -l "$test" -f ert-run-tests-batch-and-exit
done < <(files 'doom/test/*-test.el')
while IFS= read -r test; do
  run "$test" . bash "$test"
done < <(files '*/test/*-test.sh')

run "shellcheck" . shellcheck_all
run "zsh -n zshrc" . zsh -n zshrc
run "pi tests" . node --test pi/test/
run "theme: pytest" theme pytest --quiet
run "theme: ruff" theme ruff check .
run "theme: ruff format" theme ruff format --check .
run "theme: mypy" theme mypy build.py test_build.py
run "theme: outputs up to date" theme ./build.py --check
run "document-project: pytest" agents/skills/document-project pytest --quiet
run "toml: pytest" agents pytest --quiet test_merge_toml.py
run "toml: ruff" agents ruff check merge_toml.py test_merge_toml.py
run "toml: ruff format" agents ruff format --check merge_toml.py test_merge_toml.py
run "toml: mypy" agents mypy --strict merge_toml.py test_merge_toml.py
run "installer: pytest" . python3 -m pytest --quiet installer
run "installer: ruff" . ruff check bootstrap.py installer
run "installer: ruff format" . ruff format --check bootstrap.py installer
run "installer: mypy" . mypy --strict bootstrap.py installer
run "architecture model" . python3 agents/skills/document-project/render.py check docs/architecture.json

failed=()
for i in "${!pids[@]}"; do
  if wait "${pids[$i]}"; then
    printf 'ok   %s\n' "${names[$i]}"
  else
    printf 'FAIL %s\n' "${names[$i]}"
    failed+=("$i")
  fi
done
for i in "${failed[@]}"; do
  printf '\n== %s ==\n' "${names[$i]}"
  tail -n 40 "$logs/$i.log"
done
printf '\n%d checks, %d failed\n' "${#names[@]}" "${#failed[@]}"
((${#failed[@]} == 0))
