#!/usr/bin/env python3
"""Count the lowered zfns whose loops the loop passes cannot see.

A resume edge enters the loop body, so the loop header stops dominating its latch and LoopInfo
drops the cycle. Everything that needs a natural loop -- LICM, unroll, vectorize, loop idiom --
then skips it. The shape is a property of the module the lowering emits, and it is invisible to
every test: the program runs and returns the right values either way.

This tool answers "how many" over a whole corpus run: for each case's module it asks LLVM's own
analyses two questions per function, `print<cycles>` (does the CFG have an intra-run cycle at all)
and `print<loops>` (does LoopInfo recognize it), and sorts the lowered zfns into

  straight   no cycle: a loop that yields every iteration completes no iteration set inside one
             drive, so there is no intra-run loop to lose
  natural    cycle and natural loop: the loop passes see it
  lost       cycle but no natural loop: the shape this counts

Lowered zfns are recognized by the shape the pass emits, not by name: a dispatch `switch` over a
dense case list whose default block is `unreachable`, plus the ABI triple (3-4 erased `ptr`
parameters). Plain functions have neither. The name comes from the module, so imported modules'
zfns are counted too.

Usage:
    ZIG_CO_IR=pre ./work/run-tests.sh
    python3 work/tools/instruments/loop-census.py [-jN] [RUN_DIR]

RUN_DIR is a `work/log/run-tests-*` directory (default: the newest). It must come from a run made
with `ZIG_CO_IR=pre` (or `opt`); a case that failed to compile leaves no module, and is reported
as missing rather than counted as clean. The reading is corpus evidence for the loop item in
`docs/open-issues.md` §1.

The cases run through a process pool (`-jN`, default 16, never more than the cores): each module
costs one `opt` invocation plus a ~14 MB scan in this script, and both halves are CPU work that a
single process serializes -- the scan is also GIL-bound, so threads would only parallelize the
subprocesses. Each worker returns a small per-case record; the output stays in case order.

Blind spots, by construction:
  * the unit is the lowered function, not the loop: a zfn with one natural loop and one lost cycle
    reports as `lost`, which answers "does this zfn lose loop optimization" and not "how many loops
    are lost";
  * `print<loops>` runs on the module the pass emitted; a later pipeline may fold or duplicate
    blocks, so this counts the shape that *reaches* the loop passes, not what survives them (read
    `ZIG_CO_IR=opt` for that);
  * the dispatch-switch signal is the pre-optimization shape; on the optimized module the backend
    folds small switches into compares, which is why the `opt` reading identifies zfns by the ABI
    triple alone and can then over-count a plain function with three erased pointer parameters;
  * `opt` is the system LLVM, not the one inside the compiler (`docs/open-issues.md` §4), so a loop
    analysis difference between the two would show up here and not in a build.
"""

import os
import re
import shutil
import subprocess
import sys
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from repo import LOG_ROOT  # noqa: E402 (sibling helper, located by its own marker)

# A function definition, its symbol and its parameter list. The body ends at the next line that is
# exactly `}`, which is what the IR printer emits between functions.
DEFINE = re.compile(r"^define [^\n]*@[\"']?([^\"'(\s]+)[\"']?\(([^\n]*)\)[^\n]*\{$", re.M)
BODY_END = "\n}\n"
SWITCH = re.compile(r"^\s*switch i(?:8|16|32) %\S+, label %(\S+) \[$", re.M)
CASE = re.compile(r"^\s*i(?:8|16|32) \d+, label %\S+$", re.M)
CYCLE_HEADER = re.compile(r"^CycleInfo for function: (.+)$")
LOOP_HEADER = re.compile(r"^Loop info for function '(.+)':$")
CYCLE_LINE = re.compile(r"^\s+depth=\d+:")
LOOP_LINE = re.compile(r"^Loop at depth \d+")
DEFAULT_JOBS = 16


def split_params(text: str) -> list[str]:
    """Split a parameter list on commas that are not inside parentheses or braces."""
    parts: list[str] = []
    depth = 0
    start = 0
    for pos, char in enumerate(text):
        if char in "({[":
            depth += 1
        elif char in ")}]":
            depth -= 1
        elif char == "," and depth == 0:
            parts.append(text[start:pos].strip())
            start = pos + 1
    tail = text[start:].strip()
    if tail:
        parts.append(tail)
    return parts


def lowered_zfns(ir: str) -> dict[str, str]:
    """Bodies of the functions the lowering emitted, keyed by symbol."""
    found: dict[str, str] = {}
    for match in DEFINE.finditer(ir):
        symbol, params = match.group(1), match.group(2)
        parts = split_params(params)
        # The erased ABI triple, plus the optional error-trace pointer of an `auto`-cc signature.
        if len(parts) not in (3, 4) or not all(part.startswith("ptr") for part in parts):
            continue
        end = ir.find(BODY_END, match.end())
        if end < 0:
            raise ValueError(f"unterminated body for {symbol}: the module is truncated")
        body = ir[match.end():end]
        switch = SWITCH.search(body)
        if switch is None or CASE.search(body) is None:
            continue
        # The dispatch's default is the `unreach` block: a switch the program wrote can carry any
        # default, so this is what keeps a user switch from reading as a dispatch.
        if re.search(r"^%s:\n\s*unreachable$" % re.escape(switch.group(1)), body, re.M) is None:
            continue
        found[symbol] = body
    return found


def loop_shape(opt: str, module: Path) -> tuple[dict[str, int], dict[str, int]]:
    """Cycle and natural-loop counts per function, from one `opt` invocation."""
    # `-disable-verify` because the module under test is this repository's own backend output and
    # the reading asks CFG questions only: re-verifying it per case buys nothing and costs a fifth
    # of the wall clock (measured on the corpus modules: ~0.51 s -> ~0.41 s each).
    proc = subprocess.run(
        [opt, "-passes=print<cycles>,print<loops>", "-disable-verify", "-disable-output", str(module)],
        capture_output=True,
        text=True,
    )
    if proc.returncode != 0:
        raise RuntimeError(
            f"opt failed on {module.name} (rc={proc.returncode}): {proc.stderr.strip()[:400]}"
        )
    cycles: dict[str, int] = {}
    loops: dict[str, int] = {}
    current = ""
    for line in proc.stderr.splitlines():
        header = CYCLE_HEADER.match(line)
        if header is not None:
            current = header.group(1).strip()
            continue
        header = LOOP_HEADER.match(line)
        if header is not None:
            current = header.group(1).strip()
            continue
        if not current:
            continue
        if LOOP_LINE.match(line):
            loops[current] = loops.get(current, 0) + 1
        elif CYCLE_LINE.match(line):
            cycles[current] = cycles.get(current, 0) + 1
    return cycles, loops


def find_opt() -> str:
    for candidate in ("opt", "opt-20", "opt-19", "opt-18"):
        path = shutil.which(candidate)
        if path is not None:
            return path
    sys.exit("no `opt` in PATH: the loop analyses come from LLVM's own printers")


def newest_run_dir() -> Path:
    dirs = sorted(LOG_ROOT.glob("run-tests-*"))
    if not dirs:
        sys.exit("no run-tests log dir under work/log")
    return dirs[-1]


def case_name(module: Path) -> str:
    """`t_<case>.pre.ll` / `t_<case>.opt.ll` -> `<case>`."""
    return module.name[len("t_"):].split(".", 1)[0]


def scan(opt: str, module: Path) -> dict:
    """One module: the zfns it carries and the bucket each one falls in."""
    try:
        cycles, loops = loop_shape(opt, module)
        zfns = lowered_zfns(module.read_text(errors="replace"))
    except (OSError, RuntimeError, ValueError) as err:
        return {"case": case_name(module), "error": str(err)}
    buckets: dict[str, str] = {}
    for symbol in zfns:
        if loops.get(symbol, 0) > 0:
            buckets[symbol] = "natural"
        elif cycles.get(symbol, 0) > 0:
            buckets[symbol] = "lost"
        else:
            buckets[symbol] = "straight"
    return {"case": case_name(module), "buckets": buckets, "cycles": sum(cycles.values())}


def parse_jobs(argv: list[str]) -> tuple[int, list[str]]:
    """Pull `-jN` out of the arguments; the rest is the positional list."""
    jobs = min(DEFAULT_JOBS, os.cpu_count() or 1)
    rest: list[str] = []
    for arg in argv:
        if arg.startswith("-j") and arg[2:].isdigit():
            jobs = max(1, int(arg[2:]))
        elif arg.startswith("-j"):
            sys.exit(f"bad concurrency flag {arg!r}: expected -jN")
        else:
            rest.append(arg)
    return jobs, rest


def main(argv: list[str]) -> int:
    jobs, rest = parse_jobs(argv)
    run_dir = Path(rest[0]) if rest else newest_run_dir()
    if not run_dir.is_dir():
        sys.exit(f"not a run directory: {run_dir}")
    modules = sorted(run_dir.glob("t_*.pre.ll")) or sorted(run_dir.glob("t_*.opt.ll"))
    if not modules:
        sys.exit(f"no modules in {run_dir}: the run was made without ZIG_CO_IR=pre|opt")
    kind = (
        "pre-optimization (t_*.pre.ll)"
        if modules[0].name.endswith(".pre.ll")
        else "optimized (t_*.opt.ll)"
    )
    opt = find_opt()
    log_cases = {path.name[len("t_"):-len(".c.log")] for path in run_dir.glob("t_*.c.log")}
    module_cases = {case_name(module) for module in modules}

    # `chunksize=1`: one module per work item, so a slow module does not hold a batch of others.
    with ProcessPoolExecutor(max_workers=jobs) as pool:
        results = list(pool.map(scan, [opt] * len(modules), modules, chunksize=1))

    errors = [result for result in results if "error" in result]
    if errors:
        for result in errors:
            print(f"FAILED {result['case']}: {result['error']}", file=sys.stderr)
        return 1

    counts = {"straight": 0, "natural": 0, "lost": 0}
    lost: list[tuple[str, str]] = []
    cycle_total = 0
    zfn_count = 0
    for result in results:
        cycle_total += result["cycles"]
        for symbol, bucket in sorted(result["buckets"].items()):
            zfn_count += 1
            counts[bucket] += 1
            if bucket == "lost":
                lost.append((result["case"], symbol))

    print(f"run:          {run_dir}")
    print(f"modules:      {len(modules)} {kind}, {len(log_cases - module_cases)} case(s) without one")
    print(f"lowered zfns: {zfn_count}")
    print(f"  straight    {counts['straight']:5d}  no intra-run cycle")
    print(f"  natural     {counts['natural']:5d}  cycle seen by LoopInfo")
    print(f"  lost        {counts['lost']:5d}  cycle LoopInfo does not report")
    if lost:
        print(f"cases with a lost cycle ({len({case for case, _ in lost})}):")
        for case, symbol in lost:
            print(f"  {case:32s} {symbol}")
    # Two controls keep an empty reading from passing: the shape signal found zfns at all, and the
    # analyses saw cycles somewhere in the corpus (otherwise the printers ran on nothing usable).
    faults: list[str] = []
    if zfn_count == 0:
        faults.append("no lowered zfn matched the dispatch shape")
    if cycle_total == 0:
        faults.append("print<cycles> reported no cycle in the whole corpus")
    for fault in faults:
        print(f"CONTROL FAILED: {fault}", file=sys.stderr)
    return 1 if faults else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
