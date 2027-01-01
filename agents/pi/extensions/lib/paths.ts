// The paths no pi may touch with its file tools, shared by local-model.ts
// (the local model's rules) and secrets.ts (every pi's). A directory without an
// index.ts, so pi doesn't load it as an extension. Only node imports, so
// plain node can load it to test it.

import { realpathSync } from "node:fs";
import { homedir, tmpdir } from "node:os";
import { basename, dirname, isAbsolute, join, resolve, sep } from "node:path";
import { fileURLToPath } from "node:url";

// The same as my/gptel-tool-denied-paths in doom/lisp/llm-tools.el and the
// Read deny rules in agents/claude-settings.json:
// installer/tests/test_protected_paths.py fails when they differ.
// Directories end with "/". /proc is extra: a process's environment is one
// read away there, and pi, unlike Emacs, runs with the model's requests.
export const DENIED_PATHS = [
  "~/.ssh/", "~/.gnupg/", "~/.password-store/", "~/.aws/",
  "~/.config/llama-server/", "~/.extra_config", "~/.authinfo", "~/.netrc",
  "~/.claude/", "~/.codex/auth.json", "~/.pi/agent/auth.json",
  "~/.pi/agent/sessions/", // what the local model was told, as plain text
  "~/.local/share/keyrings/", "/proc/",
  "~/.config/gh/", "~/.npmrc", "~/.docker/config.json", "~/.kube/", // tools' logins
  "~/.git-credentials", "~/.config/git/credentials", "~/.pypirc",
  "~/.cargo/credentials.toml", "~/.azure/", "~/.config/gcloud/",
  "/mnt/c/", // Windows' drive under WSL
];
// Same as my/gptel-tool-denied-regexp: encrypted files, and .env ones, which
// hold a project's keys (agents/test/secret-paths.json). gptel makes one
// exception, ~/org/secrets with the local backend, by decrypting in Emacs;
// pi has no way to decrypt, so it refuses them all.
export const DENIED_NAME = /\.(gpg|age)$|(^|\/)\.env(\.[^/]*)?$/;

// pi's file tools, and the input key that names their file or directory
export const FILE_TOOLS = new Set(["read", "ls", "find", "grep", "edit", "write"]);

// Resolve as pi's tools do (resolveToCwd in pi's core/tools/path-utils.js),
// or the check and the tool could disagree on which file is meant.
export function toolPath(input: string, cwd: string): string {
  let path = input.replace(/[\u00A0\u2000-\u200A\u202F\u205F\u3000]/g, " ");
  if (path.startsWith("@")) path = path.slice(1);
  if (path === "~") path = homedir();
  else if (path.startsWith("~/")) path = join(homedir(), path.slice(2));
  if (path.startsWith("file://")) path = fileURLToPath(path);
  return isAbsolute(path) ? resolve(path) : resolve(cwd, path);
}

// Follow symlinks, so a link into ~/.ssh is refused too. A file that doesn't
// exist yet (write) is checked through the nearest directory that does.
export function truename(path: string): string {
  try {
    return realpathSync(path);
  } catch {
    const parent = dirname(path);
    return parent === path ? path : join(truename(parent), basename(path));
  }
}

function within(path: string, dir: string): boolean {
  return path === dir || path.startsWith(dir.endsWith(sep) ? dir : dir + sep);
}

function denied(): { path: string; isDir: boolean }[] {
  return DENIED_PATHS.map((p) => ({ path: truename(toolPath(p, "/")), isDir: p.endsWith("/") }));
}

// The resolved path a file tool works on: grep, find and ls default to the
// working directory
export function fileToolPath(input: Record<string, unknown>, cwd: string): string {
  const given = typeof input.path === "string" && input.path !== "" ? input.path : ".";
  return truename(toolPath(given, cwd));
}

// Why file tool TOOL may not run on INPUT's path, or undefined if it may
export function pathBlock(tool: string, input: Record<string, unknown>, cwd: string): string | undefined {
  if (!FILE_TOOLS.has(tool)) return undefined;
  const path = fileToolPath(input, cwd);
  for (const d of denied()) {
    if (d.isDir ? within(path, d.path) : path === d.path) {
      return `${path} holds credentials and is off limits.`;
    }
  }
  if (DENIED_NAME.test(path)) {
    return `${path} is encrypted or holds credentials, and is off limits.`;
  }
  // pi's grep runs ripgrep with --hidden, so searching a directory that holds
  // a denied one (~ holds ~/.ssh) would read inside it. find and ls only
  // return names, so they don't need this.
  if (tool === "grep") {
    const inside = denied().find((d) => within(d.path, path));
    if (inside) {
      return `Searching ${path} would read ${inside.path}, which holds credentials; search a narrower directory, such as a project's.`;
    }
  }
  return undefined;
}

// What to ask before edit or write touches INPUT's path, or undefined when it
// is where the sandbox lets a command write: the project and /tmp. git's own
// files ask too: a hook or a setting there runs commands, outside the sandbox.
export function writeQuestion(tool: string, input: Record<string, unknown>, cwd: string): string | undefined {
  if (tool !== "edit" && tool !== "write") return undefined;
  const path = fileToolPath(input, cwd);
  if (path.split(sep).includes(".git")) return `Let pi change ${path}, one of git's own files?`;
  if ([cwd, "/tmp", tmpdir()].some((dir) => within(path, truename(dir)))) return undefined;
  return `Let pi change ${path}, outside the project?`;
}
