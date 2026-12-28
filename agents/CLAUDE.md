# Global Preferences

The rules shared with the other agent (pi), linked there by
bootstrap.py from agents/AGENTS.md in the config repo:
@~/.claude/AGENTS.md

Claude Code only: see @~/.claude/RTK.md for the rtk command proxy.

Write shell commands in the form rtk's hook would rewrite them to, so auto
mode reviews the command that actually runs instead of asking for it twice:
`rtk git …`, `rtk ls`, `rtk read FILE` (for `cat`; `head` is
`rtk read FILE --head-lines N`), `rtk grep`, `rtk find`, `rtk diff`,
`rtk du`, in every part of a pipe or `;`/`&&` chain. When unsure,
`rtk rewrite 'CMD'` prints the form the hook would run. The exception is
jq: `rtk jq` prints a compressed view, not JSON, and hides jq's failures, so
use `rtk proxy jq` whenever its output feeds a pipe or a file.

In Code Mode, the code you write calls commands plainly, without rtk: the
code reads their output itself, and the rtk hook leaves calls from code
alone. Prefer one piece of code over many tool calls when a step takes many
related calls (the same change across files, a search to filter, commands
that can run in parallel), and return only what you need to read.

Hand a wide search to the `Explore` subagent, and other work that reads a lot
to `general-purpose`, both with `model: "sonnet"`.

Hand a task to the `implementer` subagent (Sonnet) when it is small and fully
specified: the files, the change, how to verify it. Keep design, debugging
and anything ambiguous here. Delegate only when doing the work costs more
than describing it; write a few lines yourself. Review its work yourself,
read the diff and rerun the checks, before reporting the task done.
Independent delegated tasks can run in parallel, each implementer with
`isolation: "worktree"` so their edits can't collide. Review each worktree's
diff, then apply it to the main tree, one at a time: in the worktree,
`git add --intent-to-add` its new files by name, which `git diff` leaves out
otherwise, then `git diff --binary | git apply` into the main tree. Nothing is
committed, as usual.
