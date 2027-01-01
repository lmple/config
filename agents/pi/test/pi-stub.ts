// Stands in for pi's packages and the sandbox's, which aren't installed in this repo, so a test
// can load an extension that uses them as it runs. Only what those
// extensions call while the tests run does anything.

export const CONFIG_DIR_NAME = ".pi";
export const DEFAULT_MAX_BYTES = 50_000;
export const DEFAULT_MAX_LINES = 2_000;
export const getAgentDir = () => "/nonexistent";
// "key: value" lines between two ---, all the tests' agents use
export function parseFrontmatter(content: string) {
  const [, head = "", body = ""] = content.split(/^---$/m);
  return { frontmatter: Object.fromEntries(head.trim().split("\n").map((line) => line.split(": "))), body };
}
// pi's bash tool: runs nothing, and says through what and with which environment
// it would have
export const createBashToolDefinition = (cwd: string, options: any) => ({ // any: pi's types aren't here
  name: "bash",
  parameters: { properties: {} },
  async execute(_id: string, { command }: { command: string }) {
    let said = "";
    await options.operations?.exec(command, cwd, { onData: (data: Buffer) => (said += data) });
    const { env } = options.spawnHook({ command, cwd, env: process.env });
    return { ran: options.operations ? "inside" : "outside", env, said };
  },
});
export const createLocalBashOperations = () => ({ exec: async () => ({ exitCode: 0 }) });

// @anthropic-ai/sandbox-runtime: what a test sets, and what the extension gave
export const sandbox = { errors: [] as string[], warnings: [] as string[], stopped: "", starts: 0, config: undefined as any, ask: undefined as any };
export const SandboxManager = {
  checkDependencies: () => ({ errors: sandbox.errors, warnings: sandbox.warnings }),
  initialize: async (config: unknown, ask: unknown) => void Object.assign(sandbox, { config, ask, starts: sandbox.starts + 1 }),
  wrapWithSandbox: async (command: string) => `sandboxed ${command}`,
  annotateStderrWithSandboxFailures: () => sandbox.stopped,
  cleanupAfterCommand: () => {},
  reset: async () => {},
};

const unused = () => {
  throw new Error("not in the stub: agents/pi/test/pi-stub.ts");
};
export { unused as formatReadLineRange, unused as getMarkdownTheme, unused as truncateHead, unused as withFileMutationQueue };
export { unused as Container, unused as Markdown, unused as Spacer, unused as Text };

const schema = (...args: unknown[]) => args;
export const StringEnum = schema;
export const Type = { Object: schema, Optional: schema, String: schema, Array: schema, Number: schema, Boolean: schema };
