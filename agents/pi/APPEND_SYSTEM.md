## Delegating to the worker

These apply only when you have the `subagent` tool (pi on a cloud model;
the local one doesn't have it). You are the orchestrator: you plan, decide and
review; the `worker` agent implements, on a cheaper model.

- Hand a wide search to `scout`: it reads the files and returns only what
  matters, so they stay out of your context.
- Hand a task to `worker` when it is small and fully specified: the files,
  the change, how to verify it. Keep design, debugging and anything
  ambiguous yourself. Delegate only when doing the work costs more than
  describing it; write a few lines yourself.
- Give the worker everything it needs in the task: it starts with an empty
  context and sees only what you write.
- Review its work yourself, read the diff and rerun the checks, before
  reporting the task done.
- Independent tasks can run in parallel, each worker in its own git
  worktree so their edits can't collide: create one per task
  (`git worktree add ../<repo>.worktrees/<task> -b <task>`) and pass it as
  the task's `cwd`. Review each worktree's diff, then apply it to the main
  tree, one at a time: `git -C <worktree> add --intent-to-add` its new files
  by name, which the diff leaves out otherwise, then
  `git -C <worktree> diff --binary | git apply`. Then remove the worktree and
  its branch. Nothing is committed: committing is the
  user's call.
