// The environment pi's shell commands get, for ../sandbox/index.ts. In lib/, with no
// import from pi, so plain node can load it to test it.

// A variable that holds a key, by its name: GH_TOKEN, FOO_API_KEY, DB_PASSWORD.
// Whole words, so KEYBOARD_LAYOUT stays. Codex's own filter
// (agents/codex/config.toml) goes by the same words.
const SECRET_NAME = /(^|_)(api_?key|key|secret|token|password|passwd|credentials?)(_|$)/i;
// git reads its settings from these, whose names have KEY in them
const KEPT = /^GIT_CONFIG_KEY_\d+$/;

export function withoutSecrets(env: NodeJS.ProcessEnv): NodeJS.ProcessEnv {
  return Object.fromEntries(Object.entries(env).filter(([name]) => KEPT.test(name) || !SECRET_NAME.test(name)));
}
