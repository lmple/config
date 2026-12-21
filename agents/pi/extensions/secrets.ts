// pi extension, loaded by every pi (~/.pi/agent/extensions, linked by
// bootstrap.py): keeps it out of ~/org/secrets and encrypted files, which are
// for the local model through Emacs only (README, "Secrets"), and keeps its
// file tools out of the credential directories agents/pi/guard.ts lists.
//
// The secrets rules are Claude Code's own: each tool call goes, in Claude's
// form, to agents/hooks/secrets-guard.sh, so one script decides for both
// agents. A tool this file doesn't know (an MCP tool, pi-web-access's
// fetch_content, which opens local PDFs and videos too) has each argument
// that looks like a path checked as a read. Fails closed: if the script
// can't run, the call is refused.
// Only type imports from pi, so plain node can load this file to test it.

import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { spawnSync } from "node:child_process";
import { realpathSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { pathBlock } from "./lib/paths.ts";

// The repo's hook, found from this file's real path (the extensions
// directory is a link into the repo)
export const HOOK = join(dirname(realpathSync(fileURLToPath(import.meta.url))), "../../hooks/secrets-guard.sh");

type ClaudeCall = { tool_name: string; tool_input: Record<string, unknown> };

const str = (value: unknown): string | undefined => (typeof value === "string" && value !== "" ? value : undefined);

// Arguments of unknown tools that name something on disk
const PATH_LIKE = /^(~|\/|\.{1,2}\/|file:\/\/|@[~/.])/;

// TOOL's call as Claude Code would make it, one call per path for tools it
// has no equivalent of
export function asClaudeCalls(tool: string, input: Record<string, unknown>): ClaudeCall[] {
  switch (tool) {
    case "bash":
      return [{ tool_name: "Bash", tool_input: { command: str(input.command) ?? "" } }];
    case "read":
    case "edit":
    case "write": {
      const name = tool[0].toUpperCase() + tool.slice(1);
      return [{ tool_name: name, tool_input: { file_path: str(input.path) ?? "" } }];
    }
    case "grep":
      return [{ tool_name: "Grep", tool_input: { path: str(input.path) ?? ".", pattern: input.pattern, glob: input.glob } }];
    case "find":
      return [{ tool_name: "Glob", tool_input: { path: str(input.path) ?? ".", pattern: input.pattern } }];
    case "ls":
      return [{ tool_name: "Glob", tool_input: { path: str(input.path) ?? "." } }];
    default:
      return Object.values(input)
        .flatMap((value) => (Array.isArray(value) ? value : [value]))
        .filter((value): value is string => typeof value === "string" && PATH_LIKE.test(value))
        .map((path) => ({
          tool_name: "Read",
          tool_input: { file_path: path.replace(/^file:\/\//, "").replace(/^@/, "") },
        }));
  }
}

// Why the hook refuses CALL, or undefined if it lets it through
export function hookBlock(call: ClaudeCall, cwd: string, hook: string = HOOK): string | undefined {
  const run = spawnSync(hook, [], {
    input: JSON.stringify({ ...call, cwd }),
    cwd,
    encoding: "utf8",
    timeout: 10_000,
  });
  if (run.status === 0) return undefined;
  if (run.status === 2) return run.stderr.trim();
  return `The secrets guard couldn't decide (${run.error?.message ?? `exit ${run.status}`}), so this call is refused.`;
}

export function decide(tool: string, input: Record<string, unknown>, cwd: string, hook: string = HOOK): string | undefined {
  const credentials = pathBlock(tool, input, cwd);
  if (credentials !== undefined) return credentials;
  for (const call of asClaudeCalls(tool, input)) {
    const block = hookBlock(call, cwd, hook);
    if (block !== undefined) return block;
  }
  return undefined;
}

export default function (pi: ExtensionAPI) {
  pi.on("tool_call", async (event, ctx) => {
    const reason = decide(event.toolName, event.input as Record<string, unknown>, ctx.cwd);
    if (reason !== undefined) {
      return { block: true, reason: `${reason} Don't try to reach it another way; tell the user instead.` };
    }
  });
}
