// pi extension, loaded by every pi: reports what pi is doing to the terminal
// with OSC 7501, the program-status sequence Claude Code sends. zellij reads
// it (doom/agents.sh, so Emacs's agents list) and so does ghostel (the
// mode-line count, notifications): pi shows as working, waiting for you
// while it asks anything (pi/guard.ts, confirm-bash, plan mode...), and
// done. Format, as zellij 0.46 and Claude Code use it: ESC ] 7501 ;
// key=value pairs joined by ":", title and msg base64. Written to stdout the
// way pi's examples/extensions/notify.ts writes its OSC.
// Only type imports from pi, so plain node can load this file to test it.

import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

type State = "working" | "blocked" | "done" | "idle";
type Kind = "permission" | "question";

const b64 = (text: string): string => Buffer.from(text, "utf8").toString("base64");

// The OSC 7501 sequence for STATE
export function sequence(state: State | "clear", kind?: Kind, msg?: string): string {
  const fields = [`state=${state}`];
  if (state !== "clear") fields.push("app=pi");
  if (state === "blocked" && kind) fields.push(`kind=${kind}`);
  if (msg) fields.push(`msg=${b64(msg.slice(0, 200))}`);
  return `\x1b]7501;${fields.join(":")}\x1b\\`;
}

// A prompt that asks for a yes or a pick is a permission; one that asks for
// text is a question
export function promptKind(kind: string | undefined): Kind {
  return kind === "input" || kind === "editor" ? "question" : "permission";
}

export default function (pi: ExtensionAPI) {
  // Only on a terminal: in print or JSON mode (subagents) stdout is data
  const send = (text: string) => {
    if (process.stdout.isTTY) process.stdout.write(text);
  };
  let running = false;

  pi.on("agent_start", async () => {
    running = true;
    send(sequence("working"));
  });
  pi.on("ui_prompt_start", async (event) => {
    send(sequence("blocked", promptKind(event.kind), event.title));
  });
  pi.on("ui_prompt_end", async () => {
    send(sequence(running ? "working" : "idle"));
  });
  // Settled: pi won't continue on its own (retries, compaction, queued
  // messages are over)
  pi.on("agent_settled", async (event) => {
    running = false;
    send(sequence(event.aborted ? "idle" : "done"));
  });
  pi.on("session_shutdown", async () => {
    send(sequence("clear"));
  });
}
