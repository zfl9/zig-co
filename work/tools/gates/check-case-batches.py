#!/usr/bin/env python3
"""Check that the case-batch plan covers the corpus exactly once.

`run-tests.sh` regenerates the hidden roots and the plan on every run, so this gate does not judge
whether a root on disk is fresh. It judges the classifier and the accounting that determine what the
matrix will run: every top-level case is classified, no case name is duplicated, every batch group
is non-empty, and no generated root or its temporary file has been committed as source.
"""

from __future__ import annotations

import subprocess
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from repo import REPO_ROOT  # noqa: E402

TOOL = REPO_ROOT / "work" / "tools" / "gen-case-batches.py"
ROOT_DIR = REPO_ROOT / "tests"


def main() -> int:
    result = subprocess.run(
        [sys.executable, str(TOOL), "--root-dir", str(ROOT_DIR), "--check"],
        cwd=REPO_ROOT,
        text=True,
        capture_output=True,
    )
    if result.returncode != 0:
        sys.stderr.write(result.stdout)
        sys.stderr.write(result.stderr)
        return result.returncode or 1

    tracked = subprocess.run(
        ["git", "-C", str(REPO_ROOT), "ls-files", "--", "tests"],
        text=True,
        capture_output=True,
        check=False,
    )
    generated = [
        line
        for line in tracked.stdout.splitlines()
        if line.startswith("tests/") and ".z-batch-" in line
    ]
    if generated:
        print("FAIL generated batch roots or temporary files are tracked as source:", file=sys.stderr)
        for line in generated:
            print(f"  {line}", file=sys.stderr)
        return 1

    print(result.stdout.strip())
    return 0


if __name__ == "__main__":
    sys.exit(main())
