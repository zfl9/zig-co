"""Case registry and verdict accounting for the gate-teeth sweep."""

from __future__ import annotations

import dataclasses
import os
import pathlib
import re
import shutil
import subprocess
from typing import TYPE_CHECKING, Callable

if TYPE_CHECKING:
    from fixtures import Fixtures


@dataclasses.dataclass(frozen=True)
class Command:
    argv: tuple[str | pathlib.Path, ...]
    env: dict[str, str] = dataclasses.field(default_factory=dict)
    cwd: pathlib.Path | None = None


@dataclasses.dataclass(frozen=True)
class ExpectRed:
    pattern: str
    command: Command


@dataclasses.dataclass(frozen=True)
class ExpectGreen:
    command: Command


@dataclasses.dataclass(frozen=True)
class ExpectOutput:
    pattern: str
    command: Command
    expected_rc: int = 0


@dataclasses.dataclass(frozen=True)
class ExpectCheck:
    label: str
    check: Callable[[], bool]


Expectation = ExpectRed | ExpectGreen | ExpectOutput | ExpectCheck


class Skip(Exception):
    """A case whose prerequisite evidence is absent, not a failed tooth."""


@dataclasses.dataclass(frozen=True)
class Case:
    name: str
    fn: Callable[[Fixtures], Expectation]


CASES: dict[str, Case] = {}


def case(fn=None, *, name: str | None = None):
    """Register a tooth. The function name is the case name unless a historic name is given."""
    def register(target):
        case_name = name or target.__name__
        if case_name in CASES:
            raise ValueError(f"duplicate sweep case: {case_name}")
        CASES[case_name] = Case(case_name, target)
        return target

    if fn is None:
        return register
    return register(fn)


def _evidence(output: str) -> str:
    return "".join("    " + line for line in output.splitlines(True)[:4])


def run_command(expectation: Command, repo: pathlib.Path) -> tuple[int, str]:
    env = os.environ.copy()
    env.update(expectation.env)
    completed = subprocess.run(
        [str(arg) for arg in expectation.argv],
        cwd=expectation.cwd or repo,
        env=env,
        capture_output=True,
        text=True,
        errors="replace",
    )
    return completed.returncode, completed.stdout + completed.stderr


def _begin_case(ctx: Fixtures, name: str) -> None:
    ctx.begin(name)


def run(selected: list[Case], ctx: Fixtures) -> int:
    """Run selected teeth, print one verdict per case, and clean up only a fully green sweep."""
    passed = failed = skipped = 0
    for entry in selected:
        _begin_case(ctx, entry.name)
        try:
            expectation = entry.fn(ctx)
        except Skip as reason:
            print(f"SWEEP SKIP {entry.name}: {reason}")
            skipped += 1
            continue
        except Exception as error:
            print(f"SWEEP FAIL {entry.name}: {type(error).__name__}: {error}")
            failed += 1
            continue

        log = ctx.scratch / f"{entry.name}.out"
        if isinstance(expectation, ExpectCheck):
            try:
                matched = expectation.check()
                detail = "" if matched else expectation.label
            except Exception as error:  # a predicate failure is a tooth failure, not a crash
                matched = False
                detail = f"{type(error).__name__}: {error}"
            log.write_text(detail + ("\n" if detail else ""))
            if matched:
                print(f"SWEEP PASS {entry.name}: {expectation.label}")
                passed += 1
            else:
                print(f"SWEEP FAIL {entry.name}: {detail}")
                failed += 1
            continue

        rc, output = run_command(expectation.command, ctx.repo)
        log.write_text(output)
        if isinstance(expectation, ExpectOutput):
            if rc != expectation.expected_rc:
                print(f"SWEEP FAIL {entry.name}: exited {rc}, expected {expectation.expected_rc}")
                print(_evidence(output), end="")
                failed += 1
            elif not re.search(expectation.pattern, output):
                print(f"SWEEP FAIL {entry.name}: output did not name /{expectation.pattern}/")
                print(_evidence(output), end="")
                failed += 1
            else:
                print(f"SWEEP PASS {entry.name}: rc={rc} named /{expectation.pattern}/")
                passed += 1
        elif isinstance(expectation, ExpectRed):
            if rc == 0:
                print(f"SWEEP FAIL {entry.name}: exited 0, expected red")
                failed += 1
            elif not re.search(expectation.pattern, output):
                print(f"SWEEP FAIL {entry.name}: red but did not name /{expectation.pattern}/")
                print(_evidence(output), end="")
                failed += 1
            else:
                print(f"SWEEP PASS {entry.name}: rc={rc} named /{expectation.pattern}/")
                passed += 1
        else:
            if rc == 0:
                print(f"SWEEP PASS {entry.name}: exited 0 as the boundary requires")
                passed += 1
            else:
                print(f"SWEEP FAIL {entry.name}: exited {rc}, expected green")
                print(_evidence(output), end="")
                failed += 1

    print(f"sweep: pass={passed} fail={failed} skip={skipped}")
    if failed == 0:
        # Doctored copies are session scratch, not an archive. Keep the .out verdicts; a red sweep
        # keeps every fixture so the failure can be inspected without re-running the case.
        for directory in ctx.created:
            shutil.rmtree(directory, ignore_errors=True)
    return 1 if failed else 0
