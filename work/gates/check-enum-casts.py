#!/usr/bin/env python3
"""Reject chained enum casts on fork-added lines unless the line states why they are safe.

`@enumFromInt(@intFromEnum(x))` reads one enum's numeric value and reconstructs another (or the
same) enum from it. The two types are unchecked: `InternPool.Index` and `InternPool.Nav.Index`
are different number spaces, and so are `Air.Inst.Ref` and `Zir.Inst.Index`; a value from one can
equal an entry of the other by coincidence. That coincidence is how a UserRet nav entry overwrote
another zfn's function entry in `zfn_user_ret_types`, and the compiler still compiled a wrong
result pointer. A single `@intFromEnum` or `@enumFromInt` names one side of the operation; the
chain hides both.

The scan cannot know the types of the operand and destination, so it reports the spelling itself and
requires a same-line reason: `// enum-cast: <why>`. The reason must name the invariant that makes the
conversion safe (for example, predecessor arithmetic inside one ZIR index space), not restate that it
compiles. A same-domain conversion should use the type's own helper instead; the escape exists for
raw index arithmetic and payload decoding, not for crossing domains.

Only fork-added lines are scanned. The upstream baseline owns its own casts, and a file upstream does
not have is entirely fork-added. The baseline is the same clone `work/fetch-upstream-baseline.sh`
maintains for the layout gate; a missing baseline is a failure, not a skip.

Explicit path arguments are treated as fork-added in full. They exist for the gate's own teeth and
for reviewing a file outside the tracked tree; the default with no arguments scans the fork's
tracked Zig sources.
"""

from __future__ import annotations

import argparse
import pathlib
import re
import subprocess
import sys

sys.dont_write_bytecode = True

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "lib"))

from repo import REPO_ROOT  # noqa: E402 (sibling helper, located by its own marker)
from strip_comments import strip_comments  # noqa: E402

BASELINE = REPO_ROOT / ".git-upstream"
TAG = "0.15.2"
PATTERN = "@enumFromInt(@intFromEnum"
MARKER = re.compile(r"//\s*enum-cast:\s*\S")
HUNK = re.compile(r"^@@ -\d+(?:,\d+)? \+(\d+)(?:,\d+)? @@")


def git(*args: str) -> subprocess.CompletedProcess[bytes]:
    return subprocess.run(
        ["git", f"--git-dir={BASELINE}", *args],
        cwd=REPO_ROOT,
        capture_output=True,
    )


def repo_git(*args: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(["git", *args], cwd=REPO_ROOT, capture_output=True, text=True)


def baseline_ready() -> bool:
    if not BASELINE.is_dir():
        return False
    return git("rev-parse", "--verify", f"{TAG}^{{commit}}").returncode == 0


def tracked_zig_files() -> list[str]:
    done = repo_git("ls-files", "*.zig")
    if done.returncode != 0:
        raise SystemExit(f"enum-casts: cannot list tracked Zig files: {done.stderr.strip()}")
    return done.stdout.splitlines()


def upstream_zig_files() -> set[str]:
    # `ls-tree` does not expand a `*.zig` pathspec into nested directories; list the tree and
    # filter here, the same way the tracked set is filtered.
    done = git("ls-tree", "-r", "--name-only", TAG)
    if done.returncode != 0:
        raise SystemExit(f"enum-casts: cannot list {TAG}: {done.stderr.decode().strip()}")
    return {path for path in done.stdout.decode().splitlines() if path.endswith(".zig")}


def added_lines_from_diff() -> dict[str, list[int]]:
    """Return path -> current line numbers added relative to the baseline's tracked files.

    New files are not in the baseline's index, so `git diff` never reports them here; the caller
    adds those separately from the upstream file set.
    """
    done = git("--work-tree", str(REPO_ROOT), "diff", "-U0", TAG, "--", "*.zig")
    if done.returncode != 0:
        raise SystemExit(f"enum-casts: cannot diff against {TAG}: {done.stderr.decode().strip()}")
    added: dict[str, list[int]] = {}
    current: str | None = None
    line = 0
    for raw in done.stdout.decode("utf-8", "replace").splitlines():
        if raw.startswith("+++ "):
            target = raw[4:]
            current = None
            if target != "/dev/null":
                current = target[2:] if target.startswith("b/") else target
                added.setdefault(current, [])
            continue
        if raw.startswith("--- "):
            continue
        if raw.startswith("@@"):
            match = HUNK.match(raw)
            if match is None:
                raise SystemExit(f"enum-casts: unreadable diff hunk: {raw}")
            line = int(match.group(1))
            continue
        if current is None:
            continue
        if raw.startswith("+"):
            added[current].append(line)
            line += 1
        elif raw.startswith("-"):
            continue
        elif raw.startswith(" "):
            line += 1
    return added


def read_lines(path: pathlib.Path) -> list[str]:
    return path.read_text(encoding="utf-8", errors="replace").splitlines()


def scan(path: pathlib.Path, display: str, lines: list[int], failures: list[str]) -> int:
    text = path.read_text(encoding="utf-8", errors="replace")
    source_lines = text.splitlines()
    stripped = strip_comments(text).splitlines()
    hits = 0
    for number in lines:
        if number < 1 or number > len(source_lines):
            raise SystemExit(f"enum-casts: {display}: line {number} is outside the file")
        if PATTERN not in stripped[number - 1]:
            continue
        hits += 1
        original = source_lines[number - 1]
        if MARKER.search(original):
            continue
        failures.append(f"{display}:{number}: {original.strip()}")
    return hits


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("paths", nargs="*", help="Zig files to treat as fork-added in full")
    args = parser.parse_args(argv)

    if not baseline_ready():
        print(
            "enum-casts: FAIL -- no usable upstream baseline at .git-upstream;"
            " run ./work/fetch-upstream-baseline.sh",
            file=sys.stderr,
        )
        return 1

    failures: list[str] = []
    files_scanned = 0
    hits = 0

    if args.paths:
        for raw in args.paths:
            path = pathlib.Path(raw)
            path = path if path.is_absolute() else REPO_ROOT / path
            if not path.is_file():
                print(f"enum-casts: FAIL -- not a file: {raw}", file=sys.stderr)
                return 1
            files_scanned += 1
            hits += scan(path, str(path), list(range(1, len(read_lines(path)) + 1)), failures)
    else:
        tracked = tracked_zig_files()
        upstream = upstream_zig_files()
        added = added_lines_from_diff()
        for relative in tracked:
            numbers = added.get(relative)
            if relative not in upstream:
                path = REPO_ROOT / relative
                numbers = list(range(1, len(read_lines(path)) + 1))
            if not numbers:
                continue
            files_scanned += 1
            hits += scan(REPO_ROOT / relative, relative, numbers, failures)

    if failures:
        for failure in failures:
            print(f"enum-casts: {failure}", file=sys.stderr)
        print(
            f"enum-casts: FAIL -- {len(failures)} fork-added conversion(s) of {hits} without a reason;"
            ' add "// enum-cast: <why>" on the line, or use a same-domain helper',
            file=sys.stderr,
        )
        return 1

    print(f"enum-casts: OK -- {hits} fork-added conversion(s) in {files_scanned} file(s), all annotated")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
