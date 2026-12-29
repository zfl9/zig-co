"""Case registry and verdict accounting for the gate tests."""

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
    """A case whose prerequisite evidence is absent, not a failed case."""


@dataclasses.dataclass(frozen=True)
class Case:
    name: str
    fn: Callable[[Fixtures], Expectation]


CASES: dict[str, Case] = {}


def case(fn=None, *, name: str | None = None):
    """Register a gate-test case. The function name is the case name unless one is given."""
    def register(target):
        case_name = name or target.__name__
        if case_name in CASES:
            raise ValueError(f"duplicate gates-tests case: {case_name}")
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


def run(selected: list[Case], ctx: Fixtures, log_dir: pathlib.Path) -> int:
    """Run selected cases, archive each verdict, and clean up only a fully green run."""
    passed = failed = skipped = 0
    failed_cases: list[str] = []

    def mark_failed(name: str, detail: str, evidence: str = "") -> None:
        nonlocal failed
        failed += 1
        failed_cases.append(name)
        print(f"GATES-TESTS FAIL {name}: {detail}")
        if evidence:
            print(evidence, end="")

    for entry in selected:
        _begin_case(ctx, entry.name)
        try:
            expectation = entry.fn(ctx)
        except Skip as reason:
            print(f"GATES-TESTS SKIP {entry.name}: {reason}")
            skipped += 1
            continue
        except Exception as error:
            detail = f"{type(error).__name__}: {error}"
            (ctx.scratch / f"{entry.name}.out").write_text(detail + "\n")
            mark_failed(entry.name, detail)
            continue

        log = ctx.scratch / f"{entry.name}.out"
        if isinstance(expectation, ExpectCheck):
            try:
                matched = expectation.check()
                detail = "" if matched else expectation.label
            except Exception as error:  # a predicate failure is a case failure, not a crash
                matched = False
                detail = f"{type(error).__name__}: {error}"
            log.write_text(detail + ("\n" if detail else ""))
            if matched:
                print(f"GATES-TESTS PASS {entry.name}: {expectation.label}")
                passed += 1
            else:
                mark_failed(entry.name, detail)
            continue

        rc, output = run_command(expectation.command, ctx.repo)
        log.write_text(output)
        if isinstance(expectation, ExpectOutput):
            if rc != expectation.expected_rc:
                mark_failed(entry.name, f"exited {rc}, expected {expectation.expected_rc}",
                            _evidence(output))
            elif not re.search(expectation.pattern, output):
                mark_failed(entry.name, f"output did not name /{expectation.pattern}/",
                            _evidence(output))
            else:
                print(f"GATES-TESTS PASS {entry.name}: rc={rc} named /{expectation.pattern}/")
                passed += 1
        elif isinstance(expectation, ExpectRed):
            if rc == 0:
                mark_failed(entry.name, "exited 0, expected red")
            elif not re.search(expectation.pattern, output):
                mark_failed(entry.name, f"red but did not name /{expectation.pattern}/",
                            _evidence(output))
            else:
                print(f"GATES-TESTS PASS {entry.name}: rc={rc} named /{expectation.pattern}/")
                passed += 1
        else:
            if rc == 0:
                print(f"GATES-TESTS PASS {entry.name}: exited 0 as the boundary requires")
                passed += 1
            else:
                mark_failed(entry.name, f"exited {rc}, expected green", _evidence(output))

    # One run directory holds the transcript and every case's own output, so a red case never
    # depends on scratch that the next run will prune.
    for entry in selected:
        verdict = ctx.scratch / f"{entry.name}.out"
        if verdict.is_file():
            shutil.copy2(verdict, log_dir / f"case-{entry.name}.log")

    total = len(selected)
    print(f"gates-tests: pass={passed} fail={failed} skip={skipped} (total={total})")
    if failed:
        print("GATES-TESTS FAILED: " + " ".join(failed_cases))
    if passed + failed + skipped != total:
        print(f"GATES-TESTS-ACCOUNTING-ERROR: {passed}+{failed}+{skipped} != {total}")
        return 1
    if failed == 0:
        # Doctored copies are session scratch, not an archive; their verdicts are in the run log.
        for directory in ctx.created:
            shutil.rmtree(directory, ignore_errors=True)
    return 1 if failed else 0
