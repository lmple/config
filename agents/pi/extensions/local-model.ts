// pi extension, loaded by every pi: what changes while the model is the local
// one (llama/llama-server@.service). It goes by the active model, not by how pi was
// started, so `/model` in a plain pi gets the same rules as `pi-local`.
//
// The tool rules are the ones gptel has in Emacs (doom/lisp/llm-tools.el). pi
// itself never asks before a tool runs, and a small local model is easy to
// steer through a prompt injected into any file it reads. So, as for gptel:
// - nothing reaches the files that hold keys and credentials;
// - every edit and write is shown to the user first, and refused without
//   a terminal to ask in;
// - no other tool runs (bash above all), nor any tool an extension or an MCP
//   server adds: the local model stays on this machine.
//
// A session the local model has worked in is private: it may hold the user's
// notes and memory, told to it because it runs here. It never continues on a
// cloud model. pi goes on when a handler throws, so no single one is relied
// on: the switch is undone, the prompt refused, and last the request emptied.
// Only type imports from pi, so plain node can load this file to test it.

import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";
import { existsSync, readFileSync } from "node:fs";
import { homedir } from "node:os";
import { basename, join } from "node:path";
import { fileToolPath, pathBlock } from "./lib/paths.ts";

export const LOCAL_PROVIDER = "llama.cpp"; // pi's built-in provider
const SERVER = "http://127.0.0.1:9091"; // llama/llama-server@.service
const KEY_FILE = join(homedir(), ".config/llama-server/api-key");
// In the session file once the local model has had a prompt, answered or not
const PRIVATE_MARK = "local-model";

const READING = new Set(["read", "ls", "find", "grep"]);
const WRITING = new Set(["edit", "write"]);
// The notes one agent leaves the next (agents/AGENTS.md, "Handoff")
const HANDOFF = "HANDOFF.md";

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
  // The next agent may be a cloud one: what is private here must not reach it
  if (WRITING.has(tool) && basename(path) === HANDOFF) {
    return { block: `Cloud agents read ${HANDOFF}, so the local model only reads it: tell the user what you would have noted.` };
  }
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

// The notes the local model is meant to answer from. pi may start in ~, where
// a grep of "." is refused (it holds ~/.ssh): the model has to know where to
// search instead. Left out when the folder doesn't exist, so it isn't sent
// looking for it.
export function notesHint(dir: string): string | undefined {
  if (!existsSync(dir)) return undefined;
  return `The user's Markdown notes and documentation are in ${dir}. Look there first for documentation questions. Search inside ${dir}, or inside a project's directory, never the home directory as a whole: that search is refused, because it holds credentials.`;
}

// What the models remember across chats, the file gptel's `remember' tool
// writes (my/gptel-memory-file in doom/lisp/llm-memory.el, README "Memory and
// search by meaning"), cut to the same 6000 characters. The model adds to it
// with its edit tool, which the user is shown first.
export function memoryHint(file: string, today: string): string {
  const remember = `To remember a fact about the user for future chats, and only when the user asks you to, append one line "- [${today}] the fact" to ${file} with your edit tool (write creates the file if it doesn't exist).`;
  const facts = existsSync(file) ? readFileSync(file, "utf8") : "";
  if (facts === "") return remember;
  // Characters, not UTF-16 units, so none is cut in half
  const start = [...facts].slice(0, 6000).join("");
  return `${remember}\n\nFacts you remember about the user, from ${file} (the user can edit it):\n\n${start}`;
}

type Entry = ReturnType<ExtensionContext["sessionManager"]["getEntries"]>[number];

// Whether the local model has worked in a session, on any of its branches:
// a summary can carry one branch into another
export function usedLocal(entries: Entry[]): boolean {
  return entries.some(
    (e) =>
      (e.type === "custom" && e.customType === PRIVATE_MARK) ||
      (e.type === "message" && e.message.role === "assistant" && e.message.provider === LOCAL_PROVIDER),
  );
}

export default function (pi: ExtensionAPI) {
  // pi's provider counts as set up once this is set; its key comes from
  // agents/pi/models.json, which reads the key file. Only where there is a
  // local server, or pi would look for one in vain.
  if (existsSync(KEY_FILE)) process.env.LLAMA_BASE_URL ??= SERVER;

  let isPrivate = false;
  const sections: Record<string, string> = {};

  const isLocal = (model: ExtensionContext["model"]) => model?.provider === LOCAL_PROVIDER;
  const refused = (model: ExtensionContext["model"]) => isPrivate && !isLocal(model);

  function tell(ctx: ExtensionContext): void {
    const text =
      "The local model has worked in this session, so it stays on this machine: /new starts one for a cloud model, /model picks the local one again.";
    if (ctx.hasUI) ctx.ui.notify(text, "warning");
    else console.error(text);
  }

  pi.on("session_start", async (_event, ctx) => {
    isPrivate = usedLocal(ctx.sessionManager.getEntries());
    // Read once: a prompt that changes as the model edits its memory would
    // make the server process the whole conversation again
    const notes = notesHint(process.env.MY_NOTES_DIR || join(homedir(), "notes"));
    if (notes !== undefined) sections.notes = notes;
    sections.memory = memoryHint(join(homedir(), "org/memory.org"), new Date().toLocaleDateString("sv")); // YYYY-MM-DD
    if (refused(ctx.model)) tell(ctx);
  });

  pi.on("before_agent_start", async (event, ctx) => {
    if (!isLocal(ctx.model)) return;
    if (!isPrivate) {
      isPrivate = true;
      pi.appendEntry(PRIVATE_MARK);
    }
    // The tools it can't use would only fill its small window. edit and write
    // stay as they are: plan mode takes them away.
    const writing = pi.getActiveTools().filter((tool) => WRITING.has(tool));
    pi.setActiveTools([...READING, ...writing]);
    Object.assign(event.systemPromptOptions.sections, sections);
  });

  pi.on("tool_call", async (event, ctx) => {
    if (!isPrivate && !isLocal(ctx.model)) return;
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

  pi.on("model_select", async (event, ctx) => {
    if (!refused(event.model)) return;
    tell(ctx);
    if (event.previousModel !== undefined && isLocal(event.previousModel)) await pi.setModel(event.previousModel);
  });

  pi.on("input", async (_event, ctx) => {
    if (!refused(ctx.model)) return;
    tell(ctx);
    return { action: "handled" };
  });

  // Compaction and a branch's summary send the conversation too
  pi.on("session_before_compact", async (_event, ctx) => (refused(ctx.model) ? { cancel: true } : undefined));
  pi.on("session_before_tree", async (_event, ctx) => (refused(ctx.model) ? { cancel: true } : undefined));

  // A switch in the middle of a run gets past the prompt
  pi.on("context", async (_event, ctx) => {
    if (!refused(ctx.model)) return;
    ctx.abort();
    return { messages: [{ role: "user", content: "(withheld: private session)", timestamp: Date.now() }] };
  });
  pi.on("before_provider_request", (_event, ctx) => (refused(ctx.model) ? {} : undefined));
}
