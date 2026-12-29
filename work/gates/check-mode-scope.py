#!/usr/bin/env python3
"""Check the cases that declare a mode scope.

`// mode-scope: safety-only` removes a case from safety-off release matrices. This gate compiles
and runs every marked case with `-OReleaseFast` and requires RUNFAIL, so a stale marker or a marker
outside `tests/` cannot silently become a skip list. The Debug verdict belongs to the default
matrix, which runs every marked case.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from mode_scope import ModeScopeError, read as read_mode_scope  # noqa: E402
from pins import run_pins  # noqa: E402
from repo import REPO_ROOT  # noqa: E402

CASES_ROOT = REPO_ROOT / "tests"
# Corpora and suites that do not read the directive. A marker there would be dead metadata that
# still claims a scope, so it is refused instead of left to surprise the next reader.
OTHER_ROOTS = (REPO_ROOT / "tests-reject", REPO_ROOT / "tests-bug", REPO_ROOT / "tests-probe")
RUN_ROOT = "work/log/gate-mode-scope"
_VERDICT = re.compile(r"^(PASS|REJECT|COMPILED|RUNFAIL|TIMEOUT|CRASH) (\S+)(: .*)?$")


def verdict_line(output: str, case: str) -> str | None:
    """Return the engine's verdict line for `case`, or None when it printed none."""
    for line in output.splitlines():
        match = _VERDICT.match(line)
        if match is not None and match.group(2) == case:
            return line
    return None


def read_scope(path: Path) -> str:
    try:
        return read_mode_scope(path.read_text(), str(path.relative_to(REPO_ROOT)))
    except ModeScopeError as error:
        sys.exit(f"mode-scope: {error}")


def main() -> int:
    marked: list[str] = []
    for path in sorted(CASES_ROOT.glob("*.zig")):
        scope = read_scope(path)
        if scope != "all":
            marked.append(path.stem)
    for root in OTHER_ROOTS:
        for path in sorted(root.rglob("*.zig")):
            scope = read_scope(path)
            if scope != "all":
                sys.exit(
                    f"mode-scope: {path.relative_to(REPO_ROOT)} declares '{scope}', "
                    "but only tests/ is honored (no other suite reads the directive)"
                )
    if not marked:
        print("mode-scope: no case declares a scope; the corpus scan found no stray directive")
        return 0

    for case in marked:
        release = run_pins((case,), f"{RUN_ROOT}/release", extra_flags="-OReleaseFast", exact=True)
        release_line = verdict_line(release.output, case)
        if release.rc == 0 or not (release_line or "").startswith("RUNFAIL "):
            sys.exit(
                f"mode-scope: {case} must RUNFAIL with -OReleaseFast, but the run reported "
                f"{release_line or 'no verdict line'}\n"
                "  the case now holds without safety checks, so the marker is stale: remove it "
                "instead of excluding the case"
            )
        print(f"mode-scope: {case} RUNFAIL under -OReleaseFast")
    return 0


if __name__ == "__main__":
    sys.exit(main())
