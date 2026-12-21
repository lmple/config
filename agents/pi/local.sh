#!/usr/bin/env bash
# Starts pi on the local llama-server (llama/llama-server@.service): a shortcut
# for `pi` and picking the model in `/model`, which also waits for the
# server. Run by zshrc's `pi-local`; arguments go to pi.
#
# pi's built-in llama.cpp provider counts as set up once LLAMA_BASE_URL is
# set; its key comes from agents/pi/models.json (linked into ~/.pi/agent by
# bootstrap.py), which reads the key file, so the key is never in the
# environment. A `/login llama.cpp` in pi would store a key that wins over
# the file, so don't. This also picks the model, as gptel does
# (my/gptel-llama-server-models in doom/lisp/llm.el): a preset, the loaded one
# first, since the router also lists every GGUF in the Hugging Face cache
# without the presets' flags.
set -euo pipefail

readonly HOST=127.0.0.1:9091 # llama/llama-server@.service
readonly KEY_FILE="$HOME/.config/llama-server/api-key"
readonly WAIT_SECONDS=60

die() {
  printf 'pi-local: %s\n' "$*" >&2
  exit 1
}

[[ -r "$KEY_FILE" ]] || die "no llama-server API key in $KEY_FILE (see README)"

# The key goes to curl as a header file, so it never shows in a process's
# arguments, which any local user can list
models() {
  curl -fsS --max-time 2 \
    -H @<(printf 'Authorization: Bearer %s\n' "$(<"$KEY_FILE")") \
    "http://$HOST/v1/models"
}

# At login the main session starts with the desktop, and the service may
# not be listening yet
json=""
for ((waited = 0; waited < WAIT_SECONDS; waited += 2)); do
  if json="$(models 2>/dev/null)"; then
    break
  fi
  json=""
  ((waited > 0)) || printf 'Waiting for llama-server at %s...\n' "$HOST" >&2
  sleep 2
done
[[ -n "$json" ]] ||
  die "llama-server isn't reachable at $HOST; see: systemctl --user status 'llama-server@*'"

# A server started on a single model has no "source": count it as a preset
model="$(jq -r '
  [.data[] | select((.source // "preset") == "preset")]
  | (map(select((.status // {}).value == "loaded")) + .)
  | .[0].id // empty' <<<"$json")"
[[ -n "$model" ]] || die "llama-server at $HOST has no preset model"

# What the local model may do and is told, and that its sessions stay on this
# machine, is up to agents/pi/extensions/local-model.ts, which every pi loads. No
# MCP: that extension refuses its tools anyway.
export LLAMA_BASE_URL="http://$HOST"
exec pi --provider llama.cpp --model "$model" --no-mcp "$@"
