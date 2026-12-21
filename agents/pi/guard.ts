// pi extension loaded by agents/pi/local.sh only: it gives pi on the local model the
// tool rules gptel has in Emacs (doom/lisp/llm-tools.el). pi itself never
// asks before a tool runs, and a small local model is easy to steer through
// a prompt injected into any file it reads. So, as for gptel:
// - nothing reaches the files that hold keys and credentials;
// - every edit and write is shown to the user first, and refused without
//   a terminal to ask in;
// - no other tool runs, whatever --tools lets through (bash above all), nor
//   any tool an extension adds (subagent and web tools included: pi-local
//   stays on this machine).
// The paths are shared with agents/pi/extensions/secrets.ts, which every pi loads.
// Only type imports from pi, so plain node can load this file to test it.

import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { fileToolPath, pathBlock } from "./extensions/lib/paths.ts";

const READING = new Set(["read", "ls", "find", "grep"]);
const WRITING = new Set(["edit", "write"]);

export type Decision =
  | { block: string } // refuse, telling the model why
  | { confirm: string } // ask the user first
  | undefined; // let it run

export function decide(tool: string, input: Record<string, unknown>, cwd: string): Decision {
  if (!READING.has(tool) && !WRITING.has(tool)) {
    return { block: `The ${tool} tool isn't available with the local model.` };
  }
  const block = pathBlock(tool, input, cwd);
  if (block !== undefined) return { block };

  const path = fileToolPath(input, cwd);
  if (tool === "write") {
    const lines = typeof input.content === "string" ? input.content.split("\n").length : 0;
    return { confirm: `Write ${lines} lines to ${path}?` };
  }
  if (tool === "edit") {
    const edits = Array.isArray(input.edits) ? input.edits.length : 0;
    return { confirm: `Make ${edits} edit${edits === 1 ? "" : "s"} to ${path}?` };
  }
  return undefined;
}

export default function (pi: ExtensionAPI) {
  pi.on("tool_call", async (event, ctx) => {
    const decision = decide(event.toolName, event.input as Record<string, unknown>, ctx.cwd);
    if (decision === undefined) return;
    if ("block" in decision) return { block: true, reason: decision.block };
    if (!ctx.hasUI) {
      return { block: true, reason: "Changing files needs the user's approval, and there is no terminal to ask in." };
    }
    if (!(await ctx.ui.confirm("Local model", decision.confirm))) {
      return { block: true, reason: "The user declined this change." };
    }
  });
}
