"""Commands as data, and the one runner that carries them out.

A plan is a list of these, made before anything runs: a dry run prints it,
the tests check it per system. Each is printed as it runs, as deps.sh did."""

from __future__ import annotations

import os
import shlex
import subprocess
import sys
from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass


class PlanError(Exception):
    """Something found while planning that stops the run before it starts."""


class CommandFailed(Exception):
    def __init__(self, command: str, code: int) -> None:
        super().__init__(f"{command} failed ({code})")
        self.code = code


@dataclass(frozen=True)
class Section:
    title: str

    def __str__(self) -> str:
        return f"\n==> {self.title}"


@dataclass(frozen=True)
class Cmd:
    argv: tuple[str, ...]

    def __str__(self) -> str:
        return "+ " + shlex.join(self.argv)


@dataclass(frozen=True)
class Sh:
    """A shell snippet, for pipes (curl | sh) and for sourcing nvm.sh. With
    pipefail: in `curl ... | sh` a failed download gives sh empty input,
    which it runs happily, and the step would pass with nothing installed."""

    script: str

    def __str__(self) -> str:
        return f"+ {self.script}"


@dataclass(frozen=True)
class Warn:
    text: str

    def __str__(self) -> str:
        return f"warning: {self.text}"


@dataclass(frozen=True)
class UsePath:
    """DIRS first on PATH for the commands after it: what a tool installed
    mid-run (Homebrew) needs to be found before a new shell would see it."""

    dirs: tuple[str, ...]

    def __str__(self) -> str:
        return "+ PATH=" + ":".join(self.dirs) + ":$PATH"


Action = Section | Cmd | Sh | Warn | UsePath

Runner = Callable[[Sequence[str], Mapping[str, str]], int]


def _run(argv: Sequence[str], env: Mapping[str, str]) -> int:
    return subprocess.run(argv, env=env, check=False).returncode


def argv(action: Cmd | Sh) -> tuple[str, ...]:
    if isinstance(action, Sh):
        return ("bash", "-o", "pipefail", "-c", action.script)
    return action.argv


def apply(
    actions: Sequence[Action],
    dry_run: bool = False,
    say: Callable[[str], None] = print,
    runner: Runner = _run,
    env: Mapping[str, str] | None = None,
) -> None:
    """Print each action and, unless DRY_RUN, run it; the first command that
    fails raises CommandFailed and stops the rest."""
    environ = dict(os.environ if env is None else env)
    for action in actions:
        # Flushed first: the warnings and the commands' own output don't go
        # through this buffer, so a piped log would show them out of order
        sys.stdout.flush()
        if isinstance(action, Warn):
            print(action, file=sys.stderr)
            continue
        say(str(action))
        sys.stdout.flush()
        if isinstance(action, UsePath):
            environ["PATH"] = os.pathsep.join((*action.dirs, environ.get("PATH", "")))
        elif isinstance(action, Cmd | Sh) and not dry_run:
            code = runner(argv(action), environ)
            if code:
                raise CommandFailed(str(action)[2:], code)
