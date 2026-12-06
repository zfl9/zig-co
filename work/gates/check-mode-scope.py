#!/usr/bin/env python3
"""Check the cases that declare a mode scope, in both directions.

`// mode-scope: safety-only` removes a case from a release matrix, because the runtime check it
pins is compiled out there. The plan generator honors the directive; this gate keeps it honest.
A skipped case is invisible by construction, so two failures would turn the directive into a
silent skip list:

  * a marker that no longer describes the case -- the compiler changed, the case now holds with
    safety off, and the exclusion hides a working case from every release run;
  * a marker somewhere nothing honors it, which reads as "this case is scoped" while every suite
    still compiles it.

Every marked case is therefore compiled and run twice: Debug must PASS, and `-OReleaseFast` must
report RUNFAIL -- it has to compile and fail at run time, not merely fail to build, since a release
build of a valid Debug case that stops compiling is a compiler defect this gate must not absorb
into a green verdict. Directives outside `tests/` are red because no other suite reads them.

The engine is invoked through a one-row plan (`pins.run_pins(..., exact=True)`), so each case is
selected exactly rather than through the keyword filter, markers are inert for these two runs, and
each case is compiled on its own; `lib/pins.py` owns the private run root and the shared-cache
environment.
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
        debug = run_pins((case,), f"{RUN_ROOT}/debug", extra_flags="", exact=True)
        debug_line = verdict_line(debug.output, case)
        if debug.rc != 0 or not (debug_line or "").startswith("PASS "):
            sys.exit(
                f"mode-scope: {case} must PASS in Debug, but the run reported "
                f"{debug_line or 'no verdict line'}"
            )
        release = run_pins((case,), f"{RUN_ROOT}/release", extra_flags="-OReleaseFast", exact=True)
        release_line = verdict_line(release.output, case)
        if release.rc == 0 or not (release_line or "").startswith("RUNFAIL "):
            sys.exit(
                f"mode-scope: {case} must RUNFAIL with -OReleaseFast, but the run reported "
                f"{release_line or 'no verdict line'}\n"
                "  the case now holds without safety checks, so the marker is stale: remove it "
                "instead of excluding the case"
            )
        print(f"mode-scope: {case} PASS Debug / RUNFAIL -OReleaseFast")
    return 0


if __name__ == "__main__":
    sys.exit(main())
