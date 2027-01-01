// pi extension, loaded by every pi: its shell commands don't get the keys in
// pi's own environment, which ~/.extra_config exports to every shell, so `env`
// shows none of them and a build script can't send them anywhere. pi itself
// keeps them: a provider's key may be one. Your own `!` commands aren't touched.
//
// The built-in bash tool again, under its own name, with pi's hook for this.

import { createBashTool, type ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { withoutSecrets } from "./lib/env.ts";

export default function (pi: ExtensionAPI) {
  pi.registerTool(createBashTool(process.cwd(), { spawnHook: (spawn) => ({ ...spawn, env: withoutSecrets(spawn.env) }) }));
}
