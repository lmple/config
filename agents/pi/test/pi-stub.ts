// Stands in for pi's packages, which aren't installed in this repo, so a test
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
export const createBashTool = (cwd: string, options: object) => ({ name: "bash", cwd, options });

const unused = () => {
  throw new Error("not in the stub: agents/pi/test/pi-stub.ts");
};
export { unused as formatReadLineRange, unused as getMarkdownTheme, unused as truncateHead, unused as withFileMutationQueue };
export { unused as Container, unused as Markdown, unused as Spacer, unused as Text };

const schema = (...args: unknown[]) => args;
export const StringEnum = schema;
export const Type = { Object: schema, Optional: schema, String: schema, Array: schema, Number: schema, Boolean: schema };
