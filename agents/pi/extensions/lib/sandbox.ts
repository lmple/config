// What pi's sandbox allows, for ../sandbox/index.ts. In lib/, with no import
// from pi, so plain node can load it to test it.
//
// The rules are Claude Code's own (agents/claude-settings.json), put in the
// form of @anthropic-ai/sandbox-runtime: one list for both agents.

import { existsSync, readFileSync } from "node:fs";

type ClaudeSettings = {
  permissions: { deny: string[] };
  sandbox: {
    network: { allowedDomains: string[] };
    filesystem: { allowWrite: string[]; denyWrite: string[] };
    excludedCommands: string[];
  };
};

export function readSettings(file: string): ClaudeSettings {
  return JSON.parse(readFileSync(file, "utf8")) as ClaudeSettings;
}

// The path of one of Claude's Read deny rules. "//" starts an absolute one. A
// pattern for the whole disk is kept to the project: the sandbox lists a
// pattern's files before each command, and would walk the disk every time.
function deniedPath(rule: string, cwd: string): string {
  const path = rule.slice("Read(".length, -1);
  if (path.startsWith("//**/")) return `${cwd}/${path.slice(2)}`;
  if (path.startsWith("//") || path.startsWith("~/")) return path.replace(/^\/\//, "/").replace(/\/\*\*$/, "");
  throw new Error(`agents/claude-settings.json: pi's sandbox can't read the rule ${rule}`);
}

// The sites this machine adds, such as the employer's registry, which has no
// place in a public repo: {"allowedDomains": ["npm.example.com"]}
export function machineDomains(file: string): string[] {
  if (!existsSync(file)) return [];
  const { allowedDomains } = JSON.parse(readFileSync(file, "utf8")) as { allowedDomains?: unknown };
  if (!Array.isArray(allowedDomains) || !allowedDomains.every((d) => typeof d === "string")) {
    throw new Error(`${file}: "allowedDomains" must be a list of host names`);
  }
  return allowedDomains;
}

// The sandbox of a pi in CWD. LOCKED are files that decide what it allows: a
// command can't write them, whatever the directory.
export function sandboxConfig(settings: ClaudeSettings, cwd: string, domains: string[], locked: string[]) {
  const { network, filesystem } = settings.sandbox;
  return {
    network: { allowedDomains: [...network.allowedDomains, ...domains], deniedDomains: [] as string[] },
    filesystem: {
      denyRead: settings.permissions.deny.filter((rule) => rule.startsWith("Read(")).map((rule) => deniedPath(rule, cwd)),
      allowWrite: [cwd, "/tmp", ...filesystem.allowWrite],
      denyWrite: [...filesystem.denyWrite, ...locked],
    },
  };
}

// Plain words, or quoted ones the shell doesn't expand
const PLAIN = /^(?:(?:[\w./:@%+,=~^#-]|'[^']*'|"[^"$`\\]*")+(?: +|$))+$/;

// Whether COMMAND runs outside the sandbox: one of EXCLUDED (git, gh...: they
// need ~/.ssh, the keyring or Emacs's socket) and nothing else, no pipe, no
// redirection, no variable
export function runsOutside(command: string, excluded: string[]): boolean {
  const text = command.trim();
  return PLAIN.test(text) && excluded.some((pattern) => `${text} `.startsWith(pattern.replace(/\*$/, "")));
}
