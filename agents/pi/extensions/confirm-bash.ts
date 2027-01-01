// pi extension, loaded by every pi: asks before a bash command that is hard
// to undo or reaches credentials, the way Claude Code's auto mode stops for
// them. Adapted from pi's examples/extensions/permission-gate.ts, with more
// patterns. The local model has no bash (local-model.ts), so this is for a cloud one.
// With no terminal to ask in (print mode, a subagent), the command is
// refused. It goes by what a command says: a guard rail, not a sandbox.
// Only type imports from pi, so plain node can load this file to test it.

import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

// As agents/hooks/push-guard.sh finds a push: a word, its quoted parts whole,
// and git's options, some with a value, between git and push
const WORD = String.raw`(?:"[^"]*"|'[^']*'|[^\s"'])+`;
const PUSH = new RegExp(
  String.raw`(?:^|[^\w.-])git(?:\s+(?:-[Cc]|--(?:git-dir|work-tree|namespace|config-env))\s+${WORD}|\s+-${WORD})*\s+push(?![\w-])`,
);
const GH_OPTIONS = String.raw`(?:\s+(?:-R|--repo)\s+${WORD}|\s+-${WORD})*`;
const PR = new RegExp(String.raw`(?:^|[^\w.-])gh${GH_OPTIONS}\s+pr${GH_OPTIONS}\s+(?:create|merge)(?![\w-])`);

// What each pattern means, shown when it asks
const RISKY: [RegExp, string][] = [
  [/\brm\s+(-[a-zA-Z]*[rRf]|--recursive|--force)/, "deletes recursively or by force"],
  [/\bsudo\b|\bdoas\b|\bpkexec\b/, "runs as root"],
  [/\b(chmod|chown)\b.*\b(777|-R)\b/, "changes permissions widely"],
  [/\bgit\s+push\b.*(\s-f\b|--force|\s\+\S)/, "force-pushes"],
  [PUSH, "pushes"],
  [PR, "opens or merges a pull request"],
  [/\bgit\s+(reset\s+--hard|clean\s+-[a-zA-Z]*f|checkout\s+--\s|restore\s)/, "discards uncommitted work"],
  [/\bgit\s+(branch\s+-D|stash\s+(drop|clear)|filter-branch|rebase\b)/, "rewrites or drops git history"],
  [/\b(dd|mkfs(\.\w+)?|wipefs|shred|truncate)\b/, "overwrites data in place"],
  [/\b(curl|wget)\b[^|]*\|\s*(sudo\s+)?(ba|z|da)?sh\b/, "runs a downloaded script"],
  [/\b(systemctl|loginctl)(\s+--?\S+)*\s+(poweroff|reboot|suspend|stop|disable|mask)\b|\b(reboot|shutdown|poweroff)\b/, "stops the system or a service"],
  [/\bkill(all)?\s+-9\b|\bpkill\b/, "kills processes"],
  [/(^|[\s'"=:])(~|\$HOME|\/home\/[^/\s]+)\/(\.ssh|\.gnupg|\.aws|\.password-store|\.config\/llama-server|\.extra_config|\.authinfo|\.netrc|\.claude|\.codex\/auth\.json|\.pi\/agent\/auth\.json|\.pi\/agent\/sessions|\.local\/share\/keyrings|\.config\/gh|\.npmrc|\.docker\/config\.json|\.kube|\.git-credentials|\.config\/git\/credentials|\.pypirc|\.cargo\/credentials\.toml|\.azure|\.config\/gcloud)\b/, "reaches credentials"],
  // The folder's own name only: WSL's mount point, not a project's mnt/c
  [/(^|[\s'"=:;|&(<>])\/mnt\/c(?![\w.-])/, "reaches Windows' files or programs"],
  [/\/proc\/[^\s/]+\/environ\b/, "reads a process's environment"],
  [/\b(npm|pnpm|yarn)\s+publish\b|\bgh\s+(release\s+create|repo\s+(delete|edit))\b/, "publishes or changes something outside this machine"],
];

// Told to the model with every refusal: refused once, a model tends to
// try the same thing another way (seen here: rm -r refused, then rmdir)
export const DONT_WORK_AROUND =
  "Don't look for another way to do this: stop and tell the user what you wanted to run and why.";

// Why COMMAND needs the user's approval, or undefined if it doesn't
export function risk(command: string): string | undefined {
  // A line continued with a backslash is one line
  const joined = command.replace(/\\\n/g, " ");
  return RISKY.find(([pattern]) => pattern.test(joined))?.[1];
}

export default function (pi: ExtensionAPI) {
  pi.on("tool_call", async (event, ctx) => {
    if (event.toolName !== "bash") return;
    const command = String((event.input as Record<string, unknown>).command ?? "");
    const why = risk(command);
    if (why === undefined) return;
    if (!ctx.hasUI) {
      return {
        block: true,
        reason: `This command ${why} and needs the user's approval, but there is no terminal to ask in. ${DONT_WORK_AROUND}`,
      };
    }
    const allowed = await ctx.ui.confirm(`This command ${why}`, `${command}\n\nRun it?`);
    if (!allowed) return { block: true, reason: `The user declined: this command ${why}. ${DONT_WORK_AROUND}` };
  });
}
