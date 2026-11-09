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
parameters). Plain functions have neither. On a module the optimizer has already rewritten the
dispatch is gone (small switches fold into compares), so there the ABI triple alone identifies the
candidates, which over-counts a plain function that happens to take three pointer parameters. The
name comes from the module, so imported modules' zfns are counted too.

Every `lost` row also carries the cycle's size and how much of it is loop-invariant pure work:
instructions whose every SSA operand is defined outside the cycle (parameters count as outside).
That number is what LICM could hoist, and it is a lower bound -- an operand produced in another
block of the same cycle is not counted, although LICM hoists such a chain together.

Usage:
    # per-case modules: the case column below is the case name
    ZIG_CO_NO_BATCH=1 ZIG_CO_IR=pre ./work/run-tests.sh
    python3 work/tools/instruments/loop-census.py [-jN] [RUN_DIR]

    # batched modules: one module per unit, so the case column is the unit id
    ZIG_CO_IR=pre ./work/run-tests.sh
    python3 work/tools/instruments/loop-census.py [-jN] [RUN_DIR]

    # where did those lost zfns end up once the optimizer ran?
    ZIG_CO_NO_BATCH=1 ZIG_CO_ZFLAGS='-OReleaseFast' ZIG_CO_IR=opt ./work/run-tests.sh <keyword...>
    python3 work/tools/instruments/loop-census.py --lost-from PRE_RUN_DIR OPT_RUN_DIR

`RUN_DIR` is a `work/log/run-tests-*` directory (default: the newest). It must come from a run made
with `ZIG_CO_IR=pre` (or `opt`); a case that failed to compile leaves no module, and is reported
as missing rather than counted as clean. The pre-optimization census feeds the loop-shape entry in
`docs/closed-issues.md`; its verdict rests on the `--lost-from` reading, not on the raw count.

The cases run through a process pool (`-jN`, default 16, never more than the cores): each module
costs one `opt` invocation plus a ~14 MB scan in this script, and both halves are CPU work that a
single process serializes -- the scan is also GIL-bound, so threads would only parallelize the
subprocesses. Each worker returns a small per-case record; the output stays in case order.

Blind spots, by construction:
  * the unit is the lowered function, not the loop: a zfn with one natural loop and one lost cycle
    reports as `lost`, which answers "does this zfn lose loop optimization" and not "how many loops
    are lost";
  * `print<loops>` runs on the module as printed; a later pipeline may fold or duplicate blocks, so
    this counts the shape that *reaches* the loop passes, not what survives them. A pre-optimization
    `lost` is not a loss yet: a loop that suspends every iteration has no intra-run loop, and the
    call's return edge only closes one before inlining. `--lost-from` is the reading that says
    whether the cycle is still there afterwards;
  * `ZIG_CO_IR=opt` keeps the module after the pipeline of the level the matrix compiles, and the
    matrix compiles Debug: there the "optimized" module is the same shape as `pre`. An
    optimization-level reading has to name the level (`ZIG_CO_ZFLAGS='-OReleaseFast'`), otherwise
    the answer is about the Debug pipeline, not about what ships;
  * the dispatch-switch signal is the pre-optimization shape; on the optimized module the ABI
    triple alone identifies candidates (above);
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
CYCLE_LINE = re.compile(r"^\s+depth=1: (.*)$")
LOOP_LINE = re.compile(r"^Loop at depth \d")
LABEL = re.compile(r"^([\w.\"]+):$")
DEFINES = re.compile(r"^\s*%([\w.]+) = ")
OPERAND = re.compile(r"%([\w.]+)")
# Instructions LICM may speculate and hoist. Loads are absent on purpose: a cycle that stores into
# the frame gives no alias proof, so a frame load cannot leave the loop.
PURE = (
    "getelementptr ",
    "icmp ",
    " add ",
    " sub ",
    " mul ",
    " xor ",
    " and ",
    " or ",
    " shl ",
    " lshr ",
    " ashr ",
    " select ",
    " trunc ",
    " zext ",
    " sext ",
    " bitcast ",
)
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


def lowered_zfns(ir: str, require_dispatch: bool) -> dict[str, tuple[set[str], str]]:
    """Bodies of the functions the lowering emitted, keyed by symbol.

    `require_dispatch` demands the dispatch switch (a module straight out of the pass has it); on an
    optimized module the switch is folded away, so the erased ABI triple is the only signal left.
    """
    found: dict[str, tuple[set[str], str]] = {}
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
        if require_dispatch:
            switch = SWITCH.search(body)
            if switch is None or CASE.search(body) is None:
                continue
            # The dispatch's default is the `unreach` block: a switch the program wrote can carry
            # any default, so this is what keeps a user switch from reading as a dispatch.
            if re.search(r"^%s:\n\s*unreachable$" % re.escape(switch.group(1)), body, re.M) is None:
                continue
        found[symbol] = (set(OPERAND.findall(params)), body)
    return found


def blocks_of(body: str) -> dict[str, list[str]]:
    """The function body split into labelled blocks.

    The optimized printer appends `; preds = ...` to every labelled line, so the label is read from
    the part before the comment.
    """
    out: dict[str, list[str]] = {}
    name: str | None = None
    for line in body.splitlines():
        stripped = line.strip()
        label = LABEL.match(stripped.split(";", 1)[0].strip())
        if label is not None:
            name = label.group(1)
            out[name] = []
        elif name is not None and stripped and not stripped.startswith(";"):
            out[name].append(stripped)
    return out


def cycle_members(text: str) -> list[str]:
    """The blocks of one `depth=1:` line.

    The printer puts the cycle's entry blocks first, inside `entries(...)`; both halves belong to the
    cycle, and an entry block is exactly one with a predecessor outside it.
    """
    names: list[str] = []
    rest = text.strip()
    if rest.startswith("entries("):
        head, _, rest = rest[len("entries("):].partition(")")
        names.extend(head.split())
    names.extend(rest.split())
    return names


def loop_shape(opt: str, module: Path) -> tuple[dict[str, list[str]], dict[str, int]]:
    """Cycle blocks and natural-loop counts per function, from one `opt` invocation."""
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
    cycles: dict[str, list[str]] = {}
    loops: dict[str, int] = {}
    current = ""
    mode = "cycles"
    for line in proc.stderr.splitlines():
        header = CYCLE_HEADER.match(line)
        if header is not None:
            current, mode = header.group(1).strip(), "cycles"
            continue
        header = LOOP_HEADER.match(line)
        if header is not None:
            current, mode = header.group(1).strip(), "loops"
            continue
        if not current:
            continue
        if mode == "loops":
            if LOOP_LINE.match(line):
                loops[current] = loops.get(current, 0) + 1
            continue
        member = CYCLE_LINE.match(line)
        if member is not None:
            # A function can carry several independent cycles; the per-function question is whether
            # any of them is invisible, so the members of all of them are collected together.
            cycles.setdefault(current, []).extend(cycle_members(member.group(1)))
    return cycles, loops


def cycle_fuel(params: set[str], body: str, cycle: list[str]) -> tuple[int, int]:
    """Instruction count of the cycle blocks, and how many of them LICM could hoist."""
    blocks = blocks_of(body)
    members = [block for block in cycle if block in blocks]
    outside = set(params)
    for name, lines in blocks.items():
        if name in members:
            continue
        for line in lines:
            define = DEFINES.match(line)
            if define is not None:
                outside.add(define.group(1))
    instructions = 0
    hoistable = 0
    for name in members:
        for line in blocks[name]:
            instructions += 1
            if " = " not in line or not any(op in line for op in PURE):
                continue
            rhs = line.split(" = ", 1)[1]
            if "call " in rhs or "invoke " in rhs or "load " in rhs:
                continue
            if all(operand in outside for operand in OPERAND.findall(rhs)):
                hoistable += 1
    return instructions, hoistable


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


def modules_of(run_dir: Path) -> tuple[list[Path], str]:
    """The modules of a run directory and which pipeline stage they hold."""
    modules = sorted(run_dir.glob("t_*.pre.ll"))
    if modules:
        return modules, "pre-optimization (t_*.pre.ll)"
    modules = sorted(run_dir.glob("t_*.opt.ll"))
    if not modules:
        sys.exit(f"no modules in {run_dir}: the run was made without ZIG_CO_IR=pre|opt")
    return modules, "post-pipeline (t_*.opt.ll)"


def scan(opt: str, module: Path) -> dict:
    """One module: the zfns it carries and the bucket each one falls in."""
    require_dispatch = module.name.endswith(".pre.ll")
    try:
        cycles, loops = loop_shape(opt, module)
        zfns = lowered_zfns(module.read_text(errors="replace"), require_dispatch)
    except (OSError, RuntimeError, ValueError) as err:
        return {"case": case_name(module), "error": str(err)}
    buckets: dict[str, str] = {}
    fuel: dict[str, tuple[int, int]] = {}
    for symbol, (params, body) in zfns.items():
        if loops.get(symbol, 0) > 0:
            buckets[symbol] = "natural"
        elif cycles.get(symbol):
            buckets[symbol] = "lost"
            fuel[symbol] = cycle_fuel(params, body, cycles[symbol])
        else:
            buckets[symbol] = "straight"
    return {"case": case_name(module), "buckets": buckets, "fuel": fuel,
            "cycles": sum(len(blocks) for blocks in cycles.values())}


def run_scan(run_dir: Path, jobs: int) -> tuple[list[dict], Path, str]:
    modules, kind = modules_of(run_dir)
    opt = find_opt()
    # `chunksize=1`: one module per work item, so a slow module does not hold a batch of others.
    with ProcessPoolExecutor(max_workers=jobs) as pool:
        results = list(pool.map(scan, [opt] * len(modules), modules, chunksize=1))
    errors = [result for result in results if "error" in result]
    if errors:
        for result in errors:
            print(f"FAILED {result['case']}: {result['error']}", file=sys.stderr)
        sys.exit(1)
    return results, run_dir, kind


def report_census(run_dir: Path, kind: str, results: list[dict]) -> bool:
    log_cases = {path.name[len("t_"):-len(".c.log")] for path in run_dir.glob("t_*.c.log")}
    module_cases = {result["case"] for result in results}
    counts = {"straight": 0, "natural": 0, "lost": 0}
    lost: list[tuple[str, str, tuple[int, int]]] = []
    cycle_total = 0
    zfn_count = 0
    for result in results:
        cycle_total += result["cycles"]
        for symbol, bucket in sorted(result["buckets"].items()):
            zfn_count += 1
            counts[bucket] += 1
            if bucket == "lost":
                lost.append((result["case"], symbol, result["fuel"][symbol]))

    print(f"run:          {run_dir}")
    print(f"modules:      {len(results)} {kind}, {len(log_cases - module_cases)} case(s) without one")
    if kind.startswith("post-pipeline"):
        print("note:         the pipeline is the level the matrix compiled (Debug unless "
              "ZIG_CO_ZFLAGS names an -O level)")
    print(f"lowered zfns: {zfn_count}")
    print(f"  straight    {counts['straight']:5d}  no intra-run cycle")
    print(f"  natural     {counts['natural']:5d}  cycle seen by LoopInfo")
    print(f"  lost        {counts['lost']:5d}  cycle LoopInfo does not report")
    if lost:
        instructions = sum(fuel[0] for _, _, fuel in lost)
        hoistable = sum(fuel[1] for _, _, fuel in lost)
        print(f"cases with a lost cycle ({len({case for case, _, _ in lost})}), "
              f"{instructions} instructions in those cycles, {hoistable} loop-invariant:")
        for case, symbol, (cycle_instructions, cycle_hoistable) in lost:
            print(f"  {case:40s} {symbol:44s} instrs={cycle_instructions:4d} invariant={cycle_hoistable:3d}")
    # Two controls keep an empty reading from passing: the shape signal found zfns at all, and the
    # analyses saw cycles somewhere in the corpus (otherwise the printers ran on nothing usable).
    faults: list[str] = []
    if zfn_count == 0:
        shape = "the dispatch shape" if kind.startswith("pre") else "the erased ABI triple"
        faults.append(f"no lowered zfn matched {shape}")
    if cycle_total == 0:
        faults.append("print<cycles> reported no cycle in the whole corpus")
    for fault in faults:
        print(f"CONTROL FAILED: {fault}", file=sys.stderr)
    return not faults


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


def parse_args(argv: list[str]) -> tuple[int, Path | None, list[str]]:
    jobs, rest = parse_jobs(argv)
    lost_from: Path | None = None
    positional: list[str] = []
    index = 0
    while index < len(rest):
        arg = rest[index]
        if arg == "--lost-from":
            index += 1
            if index >= len(rest):
                sys.exit("--lost-from needs a run directory")
            lost_from = Path(rest[index])
        elif arg.startswith("--lost-from="):
            lost_from = Path(arg.split("=", 1)[1])
        else:
            positional.append(arg)
        index += 1
    if len(positional) > 1:
        sys.exit(f"one run directory at a time (got {positional})")
    return jobs, lost_from, positional


def main(argv: list[str]) -> int:
    jobs, lost_from, positional = parse_args(argv)
    run_dir = Path(positional[0]) if positional else newest_run_dir()
    if not run_dir.is_dir():
        sys.exit(f"not a run directory: {run_dir}")
    if lost_from is None:
        results, run_dir, kind = run_scan(run_dir, jobs)
        return 0 if report_census(run_dir, kind, results) else 1
    if not lost_from.is_dir():
        sys.exit(f"not a run directory: {lost_from}")
    pre_results, _, pre_kind = run_scan(lost_from, jobs)
    wanted = {(result["case"], symbol) for result in pre_results
              for symbol, bucket in result["buckets"].items() if bucket == "lost"}
    if not wanted:
        sys.exit(f"no lost zfn in {lost_from} ({pre_kind}): nothing to follow")
    results, run_dir, kind = run_scan(run_dir, jobs)
    seen = {(result["case"], symbol): (bucket, None if bucket == "straight" else result["fuel"].get(symbol))
            for result in results for symbol, bucket in result["buckets"].items()}
    tallies = {"lost": 0, "natural": 0, "gone": 0, "missing": 0}
    rows: list[tuple[str, str, str, tuple[int, int] | None]] = []
    for case, symbol in sorted(wanted):
        bucket, fuel = seen.get((case, symbol), ("missing", None))
        # On the target module "straight" means the function is still there but its cycle is gone;
        # `missing` is a symbol the module no longer defines at all (inlined into its caller).
        label = "gone" if bucket == "straight" else bucket
        tallies[label] += 1
        rows.append((case, symbol, label, fuel))
    print(f"lost before:  {lost_from} ({pre_kind})")
    print(f"after:        {run_dir} ({kind})")
    print(f"zfns followed {len(wanted)}")
    for label in ("lost", "natural", "gone", "missing"):
        print(f"  {label:10s} {tallies[label]:4d}")
    survivors = [row for row in rows if row[2] == "lost"]
    if survivors:
        instructions = sum(fuel[0] for _, _, _, fuel in survivors if fuel is not None)
        hoistable = sum(fuel[1] for _, _, _, fuel in survivors if fuel is not None)
        print(f"still lost:  {len(survivors)} zfns, {instructions} instructions in their cycles, "
              f"{hoistable} loop-invariant")
        for case, symbol, _, fuel in survivors:
            if fuel is not None:
                print(f"  {case:40s} {symbol:44s} instrs={fuel[0]:4d} invariant={fuel[1]:3d}")
    for case, symbol, label, _ in rows:
        if label in ("natural", "gone", "missing"):
            print(f"  {case:40s} {symbol:44s} {label}")
    # A follow-up whose every symbol vanished is not a reading: the target is the wrong run, or none
    # of the cases was compiled there. Either way the answer would look like "everything is fine".
    faults: list[str] = []
    if tallies["missing"] == len(wanted):
        faults.append(f"no followed zfn is defined in {run_dir}: wrong run directory, or every one "
                      f"was inlined into its caller")
    for fault in faults:
        print(f"CONTROL FAILED: {fault}", file=sys.stderr)
    return 0 if not faults and len(wanted) == sum(tallies.values()) else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
