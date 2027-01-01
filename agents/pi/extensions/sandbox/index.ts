// pi extension, loaded by every pi: its shell commands run in an OS sandbox
// (bubblewrap on Linux, sandbox-exec on macOS), with Claude Code's own rules
// (../lib/sandbox.ts): they write in the project, don't see the credentials,
// and reach the package registries; any other site asks you first. From pi's
// examples/extensions/sandbox (MIT, github.com/earendil-works/pi), which runs
// commands unsandboxed when the sandbox can't start: here they are refused.
//
// The commands don't get the keys in pi's environment either, sandboxed or
// not (../lib/env.ts). pi itself keeps them: a provider's key may be one.
//
// As in Claude Code, git, gh and agent-helper run outside when they are the
// whole command, and the model can ask you to run another one there. Your own
// `!` commands aren't touched.

import { randomUUID } from "node:crypto";
import { mkdirSync, realpathSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import {
  type BashOperations,
  createBashToolDefinition,
  createLocalBashOperations,
  type ExtensionAPI,
  type ExtensionContext,
} from "@earendil-works/pi-coding-agent";
import { Type } from "typebox";
import { withoutSecrets } from "../lib/env.ts";
import { writeQuestion } from "../lib/paths.ts";
import { machineDomains, readSettings, runsOutside, sandboxConfig } from "../lib/sandbox.ts";
import { LOCAL_PROVIDER } from "../local-model.ts";

const HERE = dirname(realpathSync(fileURLToPath(import.meta.url)));
const SETTINGS = join(HERE, "../../../claude-settings.json");
const MACHINE = join(homedir(), ".pi/agent/sandbox.json");

type Runtime = typeof import("@anthropic-ai/sandbox-runtime").SandboxManager;

export default function (pi: ExtensionAPI) {
  pi.registerFlag("no-sandbox", {
    description: "Run shell commands without the sandbox",
    type: "boolean",
    default: false,
  });

  let current: ExtensionContext | undefined;
  let starting: Promise<Runtime> | undefined;
  // A site's answer holds for the session; a refusal, until your next message
  const answers = new Map<string, Promise<boolean>>();

  function askForSite(host: string, port: number | undefined): Promise<boolean> {
    const site = port === undefined || port === 443 ? host : `${host}:${port}`;
    const known = answers.get(site);
    if (known) return known;
    const ui = current?.hasUI ? current.ui : undefined;
    const answer = ui
      ? ui.confirm(`Let pi's commands reach ${site}?`, "It isn't one of the sandbox's sites. Yes holds for this session.")
      : Promise.resolve(false);
    answers.set(site, answer);
    return answer;
  }

  // On the first command: a pi that runs none starts as fast as before
  async function start(cwd: string): Promise<Runtime> {
    let runtime: Runtime;
    try {
      ({ SandboxManager: runtime } = await import("@anthropic-ai/sandbox-runtime"));
    } catch (error) {
      throw new Error(`its package isn't installed: npm ci --ignore-scripts --prefix ${HERE} (${error})`);
    }
    const config = sandboxConfig(readSettings(SETTINGS), realpathSync(cwd), machineDomains(MACHINE), [SETTINGS, MACHINE]);
    const { errors, warnings } = runtime.checkDependencies();
    // A warning too: without seccomp, a command could reach systemd's or
    // Emacs's socket, and run anything outside
    if (errors.length + warnings.length > 0) throw new Error([...errors, ...warnings].join("; "));
    await runtime.initialize(config, ({ host, port }) => askForSite(host, port));
    // The TMPDIR the runtime gives the commands
    mkdirSync(process.env.CLAUDE_CODE_TMPDIR || process.env.CLAUDE_TMPDIR || "/tmp/claude", { recursive: true, mode: 0o700 });
    return runtime;
  }

  async function sandbox(cwd: string): Promise<Runtime> {
    starting ??= start(cwd);
    try {
      return await starting;
    } catch (error) {
      starting = undefined; // try again next time: you may have fixed it
      const why = error instanceof Error ? error.message : String(error);
      throw new Error(
        `The sandbox can't start, so no command runs: ${why}. Tell the user, who can fix it or start pi with --no-sandbox.`,
      );
    }
  }

  const local = createLocalBashOperations();
  const operations: BashOperations = {
    async exec(command, cwd, options) {
      const runtime = await sandbox(cwd);
      // Its own id: the same command run again would show the first run's refusals
      const commandId = randomUUID();
      const wrapped = await runtime.wrapWithSandbox(command, undefined, undefined, options.signal, { commandId });
      try {
        const result = await local.exec(wrapped, cwd, options);
        // Say what the sandbox stopped, or the model takes it for a broken network
        const stopped = runtime.annotateStderrWithSandboxFailures(commandId, "");
        if (stopped !== "") options.onData(Buffer.from(stopped));
        return result;
      } finally {
        runtime.cleanupAfterCommand();
      }
    },
  };

  const spawnHook = <T extends { env: NodeJS.ProcessEnv }>(spawn: T): T => ({ ...spawn, env: withoutSecrets(spawn.env) });
  const inside = createBashToolDefinition(process.cwd(), { operations, spawnHook });
  const outside = createBashToolDefinition(process.cwd(), { spawnHook });

  pi.registerTool({
    ...inside,
    parameters: Type.Object({
      ...inside.parameters.properties,
      unsandboxed: Type.Optional(
        Type.Boolean({ description: "Ask the user to run this command outside the sandbox. Only after the sandbox stopped it." }),
      ),
    }),
    promptGuidelines: [
      ...(inside.promptGuidelines ?? []),
      "bash runs in a sandbox: it writes in the project and /tmp, reaches the package registries, and the user is asked about any other site. git, gh and agent-helper run outside it only as a command of their own: no cd, pipe, redirection or variable.",
      "When the sandbox stops a command the task needs, run it again with unsandboxed: true, which asks the user. Never look for another way around it.",
    ],
    async execute(id, params, signal, onUpdate, ctx) {
      current = ctx;
      const run = (tool: typeof inside) => tool.execute(id, params, signal, onUpdate, ctx);
      if (pi.getFlag("no-sandbox") === true) return run(outside);
      if (runsOutside(params.command, readSettings(SETTINGS).sandbox.excludedCommands)) return run(outside);
      if (params.unsandboxed !== true) return run(inside);
      if (ctx.hasUI && (await ctx.ui.confirm("Run this outside the sandbox?", params.command))) return run(outside);
      throw new Error("The user didn't let this command run outside the sandbox. Don't look for another way: tell them what you wanted to run and why.");
    },
  });

  // edit and write don't go through the shell, so the sandbox doesn't see them
  pi.on("tool_call", async (event, ctx) => {
    // Every edit of the local model is asked already (../local-model.ts)
    if (ctx.model?.provider === LOCAL_PROVIDER) return;
    const question = writeQuestion(event.toolName, event.input as Record<string, unknown>, ctx.cwd);
    if (question === undefined) return;
    if (ctx.hasUI && (await ctx.ui.confirm(question, "pi's commands can't write there, so its file tools ask."))) return;
    return { block: true, reason: `${question} The user didn't agree. Don't look for another way: tell them what you wanted to change and why.` };
  });

  pi.on("session_start", async (_event, ctx) => {
    current = ctx;
    if (pi.getFlag("no-sandbox") === true) {
      ctx.ui.setStatus("sandbox", "no sandbox");
      if (ctx.hasUI) ctx.ui.notify("pi's commands run without the sandbox", "warning");
    }
  });

  pi.on("before_agent_start", async () => {
    for (const [site, answer] of answers) if (!(await answer)) answers.delete(site);
  });

  pi.on("session_shutdown", async () => {
    const runtime = await starting?.catch(() => undefined);
    await runtime?.reset();
  });
}
