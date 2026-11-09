#!/usr/bin/env python3
"""Estimate the per-task memory footprint of the z coroutine corpus.

The frame counts (`work/tools/instruments/frame-bytes.py`) measure the trailing frame only. A live
task also pays the `@Task()` head and the allocator's size-class rounding, and for the dominant
`Result=u32` shape the head is two thirds of the requested bytes. This tool adds both:

  * the head size is derived from each test's `ZTaskContext.Result` (mapped to the measured
    16/24/32/40/48-byte u16-head tiers of this compiler build; `ResumeArg` and ctx fields are
    ignored, so a non-empty resume payload can be one tier larger than the mapping says);
  * the allocation class uses the power-of-two rule of `smp_allocator`/`DebugAllocator` and the
    glibc chunk rule, so the two allocator families can be compared.

The head sizes are the current `alloc_align: u16` layout; there is no projection row. Ctx fields
are ignored, and so is `ResumeArg`; the mean is an estimate for the corpus, not a per-task oracle.

Usage:
    work/tools/instruments/corpus-footprint.py [RUN_DIR] [--root DIR]

RUN_DIR is a `work/log/run-tests-*` directory from a per-case run made with
`ZIG_CO_NO_BATCH=1 ZIG_CO_ZFLAGS="--debug-log z_lowering"`; it defaults to the newest such directory
under `--root`. The head lookup names one test file per log, so a batch unit's log cannot answer it.
The reading and its caveats live in
`docs/discussions/2026-10-28-coroutine-memory-layout-and-runtime-cost.md` §2.3, §4.2; the caliber it
enforces ("a mean frame is not a per-task cost") is stated in `docs/perf-baseline.md` §1.
"""

import argparse
import collections
import glob
import os
import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from repo import REPO_ROOT  # noqa: E402 (sibling helper, located by its own marker)

FRAME = re.compile(
    r"frame-bytes: pc=\d+ params=\d+ locals=\d+ spills=\d+ child=\d+ total=(\d+) align=(\d+)"
)


def parse_args(argv):
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument(
        "run",
        nargs="?",
        help="run-tests-* directory of a --debug-log z_lowering run (default: newest under --root)",
    )
    parser.add_argument(
        "--root", default=str(REPO_ROOT), help="repository root to read tests/ from (default: the one this tool lives in)"
    )
    return parser.parse_args(argv)


def head_for(root, name):
    """Head size for one test, derived from its root ZTaskContext.Result."""
    path = os.path.join(root, "tests", name + ".zig")
    try:
        src = Path(path).read_text(encoding="utf-8")
    except OSError:
        return 32, False
    match = re.search(r"pub const Result\s*=\s*([^;]+);", src)
    if not match:
        return 32, True
    ty = " ".join(match.group(1).split())
    if ty in ("void", "u0"):
        return 16, True
    if ty in ("bool", "u8", "u16", "u32", "i32", "f32"):
        return 24, True
    if ty in ("u64", "i64", "usize", "isize", "f64") or ty.startswith("*"):
        return 32, True
    if ty.startswith("[]") or ty.startswith("[*]"):
        return 40, True
    if ty.startswith("error{") or ty.startswith("anyerror"):
        payload = ty.split("!")[-1].strip()
        if payload in ("void", "bool", "u8", "u16"):
            return 24, True
        if payload in ("u32", "i32", "f32"):
            return 32, True
        if payload in ("u64", "usize", "i64", "isize", "f64") or payload.startswith("*"):
            return 40, True
        if payload.startswith("[]") or payload.startswith("[*]"):
            return 48, True
        return 32, True
    if ty.startswith("?"):
        inner = ty[1:].strip()
        if inner in ("void", "bool", "u8", "u16"):
            return 24, True
        if inner == "noreturn":
            return 16, True
        if inner in ("u32", "i32", "f32"):
            return 32, True
        if inner in ("u64", "usize", "i64", "isize", "f64") or inner.startswith("*"):
            return 40, True
        return 32, True
    if ty.startswith("["):
        return (16 if ty.startswith("[0]") or "u0" in ty else 24), True
    return 32, True


def pow2(x):
    p = 1
    while p < x:
        p *= 2
    return p


def glibc(x):
    return max(32, (x + 8 + 15) // 16 * 16)


def main(argv) -> int:
    args = parse_args(argv)
    root = args.root
    run = args.run
    if run is None:
        candidates = glob.glob(os.path.join(root, "work", "log", "run-tests-*"))
        if not candidates:
            sys.exit("no work/log/run-tests-* directory; make a run that logged the lowering first")
        run = max(candidates, key=os.path.getmtime)

    frames = []
    heads = collections.Counter()
    missing = 0
    for log in glob.glob(os.path.join(run, "t_*.c.log")):
        name = os.path.basename(log)[2:-6]
        head, found = head_for(root, name)
        if not found:
            missing += 1
        text = Path(log).read_text(encoding="utf-8", errors="ignore")
        for match in FRAME.finditer(text):
            frames.append((int(match.group(1)), head))
            heads[head] += 1

    if not frames:
        sys.exit("no frame lines in " + run)

    n = len(frames)
    print("run %s" % run)
    print("frames %d  heads %s  missing tests %d" % (n, dict(sorted(heads.items())), missing))
    req = sum(frame + head for frame, head in frames)
    smp = sum(pow2(frame + head) for frame, head in frames)
    cl = sum(glibc(frame + head) for frame, head in frames)
    print("%-8s req %.2f  pow2 %.2f  glibc %.2f" % ("current", req / n, smp / n, cl / n))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
