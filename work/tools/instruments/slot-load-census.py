#!/usr/bin/env python3
"""Count loads and readers through a lowered zfn's frame fields and stack allocas.

The lowering's placement events count the loads it inserts for parameters, spilled register
values, resume values and call results. They do not count two other storage families:

  * a value container's read-back loads, which the pass places through `placeReads`;
  * an alloc's user loads, which the pass leaves in the body and (for a promoted local) only
    re-points at the frame field.

That gap makes "the load count went down" and "the load was never placed" read the same from the
event totals. This instrument reads the pre-optimization LLVM IR instead: for every lowered zfn it
resolves each load's pointer to the storage it names (`frame[N]`, an `alloca`, or `other`), counts
the load instructions, the non-debug uses of their results, and the stores through the same storage.
The result is the census those two families can be compared against, independent of which event a
later change decides to grow.

Storage resolution follows only exact local shapes: an alloca, a frame-field GEP, and the casts and
element GEPs over them. A pointer loaded from memory, a phi/select, a call result, and any other
unknown root are reported as `other`; guessing a root there would turn an alias question into a
number. Debug intrinsics are not readers, so a load used only by one is reported as `dead`.

The module is read as line text, and two limits follow from that: a trailing `;` comment is not
stripped (the engine's modules print comments on their own lines), and a `%name` that appears inside
a string constant would be counted as a use (no such constant carries one today). Anything that
needs a structural answer goes through `source-ast/`; the census only counts instructions.

Usage:
    ZIG_CO_NO_BATCH=1 ZIG_CO_IR=pre ./work/run-tests.sh [keyword...]
    python3 work/tools/instruments/slot-load-census.py [RUN_DIR] [--case SUBSTR] [--top N] [--all]

RUN_DIR is a `work/log/run-*` directory from a run made with `ZIG_CO_IR=pre`. Per-case modules name
the case (`t_<case>.pre.ll`); a batched module names the unit, and the case column is that unit.
The tool writes nothing and exits nonzero when it cannot find a module or a lowered zfn.
"""

import argparse
import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from repo import LOG_ROOT  # noqa: E402 (sibling helper, located by its own marker)

DEFINE = re.compile(r"^define [^\n]*@[\"']?([^\"'(\s]+)[\"']?\(([^\n]*)\)[^\n]*\{$", re.M)
BODY_END = "\n}\n"
SWITCH = re.compile(r"^\s*switch i(?:8|16|32) %\S+, label %(\S+) \[$", re.M)
CASE = re.compile(r"^\s*i(?:8|16|32) \d+, label %\S+$", re.M)
LABEL = re.compile(r"^([A-Za-z_][-A-Za-z0-9_.$]*):$")
OP = re.compile(r"%[-A-Za-z$._0-9]+")
ASSIGN = re.compile(r"^\s*(%[-A-Za-z$._0-9]+)\s*=\s*(.*)$")
ALLOCA = re.compile(r"^\s*(%[-A-Za-z$._0-9]+)\s*=\s*alloca\b")
GEP = re.compile(
    r"^\s*(%[-A-Za-z$._0-9]+)\s*=\s*getelementptr\b.*?\bptr\s+"
    r"(%[-A-Za-z$._0-9]+)(?:,\s*i32\s+0,\s*i32\s+(\d+))?"
)
CAST = re.compile(r"^\s*(%[-A-Za-z$._0-9]+)\s*=\s*(?:bitcast|addrspacecast)\b")
LOAD = re.compile(r"^\s*(%[-A-Za-z$._0-9]+)\s*=\s*load\b(.*?),\s*ptr\s+(%[-A-Za-z$._0-9]+)")
STORE = re.compile(r"^\s*store\b(.*?),\s*ptr\s+(%[-A-Za-z$._0-9]+)")
DBG = re.compile(r"\bllvm\.dbg\.|\bdbg\.")
LABEL_USE = re.compile(r"\blabel\s+%[-A-Za-z$._0-9]+")

# A module printed straight out of the pass still has the dispatch switch over dense cases; on an
# optimized module the switch may be folded, but this instrument is meant for `pre` runs.
DEFAULT_TOP = 20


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


def param_name(part: str) -> str | None:
    names = OP.findall(part)
    return names[-1] if names else None


def lowered_zfns(ir: str) -> dict[str, tuple[str, str]]:
    """The lowered zfn bodies, keyed by symbol, with the frame parameter's SSA name.

    The hidden triple is the last three `ptr` parameters: task, frame, result (an `auto`-cc
    signature adds an error-trace pointer in front). The dispatch switch with an `unreachable`
    default distinguishes the lowered body from an ordinary pointer-taking function.
    """
    found: dict[str, tuple[str, str]] = {}
    for match in DEFINE.finditer(ir):
        symbol, params = match.group(1), match.group(2)
        parts = split_params(params)
        if len(parts) not in (3, 4) or not all(part.startswith("ptr") for part in parts):
            continue
        frame = param_name(parts[-2])
        if frame is None:
            continue
        end = ir.find(BODY_END, match.end())
        if end < 0:
            raise ValueError(f"unterminated body for {symbol}: the module is truncated")
        body = ir[match.end():end]
        switch = SWITCH.search(body)
        if switch is None or CASE.search(body) is None:
            continue
        default = re.escape(switch.group(1))
        if re.search(r"^%s:\n\s*unreachable$" % default, body, re.M) is None:
            continue
        found[symbol] = (frame, body)
    return found


def resolve_roots(body: str, frame: str) -> dict[str, tuple[str, str] | None]:
    """Map each SSA pointer name to the storage root it names.

    `("frame", N)` and `("alloca", name)` are the roots this instrument can prove. A GEP or cast
    keeps its base's root; a pointer loaded from memory, a phi/select, a call result and every
    other unknown shape map to `None` and are reported as `other`.
    """
    roots: dict[str, tuple[str, str] | None] = {frame: None}
    # A frame-field GEP needs the frame parameter's own name. The parameter is not defined in the
    # body, so it starts unresolved and is recognized by the GEP base comparison below.
    for line in body.splitlines():
        alloc = ALLOCA.match(line)
        if alloc is not None:
            roots[alloc.group(1)] = ("alloca", alloc.group(1))
            continue
        cast = CAST.match(line)
        if cast is not None:
            base = OP.findall(cast.group(2))
            roots[cast.group(1)] = roots.get(base[0]) if base else None
            continue
        gep = GEP.match(line)
        if gep is not None:
            result, base, field = gep.group(1), gep.group(2), gep.group(3)
            if base == frame and field is not None:
                roots[result] = ("frame", field)
            else:
                roots[result] = roots.get(base)
            continue
        assign = ASSIGN.match(line)
        if assign is not None:
            # A load, call, phi, select, arithmetic result, and anything else that is not a
            # pointer-preserving derivation names no local storage this tool can follow.
            roots.setdefault(assign.group(1), None)
    return roots


def count_uses(body: str) -> dict[str, int]:
    """How many instructions name each SSA value (the defining instruction excluded).

    Debug intrinsics are not readers for this census; a load whose only use is one is dead from
    the placement's point of view. Label operands (`label %L`) are not SSA values and are removed
    first so a block named `%Frame` cannot be mistaken for a value.
    """
    uses: dict[str, int] = {}
    for line in body.splitlines():
        stripped = line.strip()
        if not stripped or stripped.startswith(";"):
            continue
        if DBG.search(stripped):
            continue
        operands = OP.findall(LABEL_USE.sub("", stripped))
        assign = ASSIGN.match(stripped)
        defined = assign.group(1) if assign is not None else None
        seen_defined = False
        for name in operands:
            if name == defined and not seen_defined:
                seen_defined = True
                continue
            uses[name] = uses.get(name, 0) + 1
    return uses


def census(body: str, frame: str) -> dict[tuple[str, str], dict[str, int]]:
    """Loads, uses and stores per proved storage root in one function body."""
    roots = resolve_roots(body, frame)
    uses = count_uses(body)
    rows: dict[tuple[str, str], dict[str, int]] = {}

    def row(root: tuple[str, str]) -> dict[str, int]:
        return rows.setdefault(root, {"loads": 0, "uses": 0, "stores": 0, "dead": 0})

    for line in body.splitlines():
        load = LOAD.match(line)
        if load is not None:
            result, pointer = load.group(1), load.group(3)
            # A pointer this tool cannot root is still a load; keeping it in `other` makes the
            # corpus total honest while the row says the census could not attribute it.
            root = roots.get(pointer) or ("other", "")
            entry = row(root)
            entry["loads"] += 1
            count = uses.get(result, 0)
            entry["uses"] += count
            if count == 0:
                entry["dead"] += 1
            continue
        store = STORE.match(line)
        if store is not None:
            root = roots.get(store.group(2)) or ("other", "")
            row(root)["stores"] += 1
    return rows


def storage_name(root: tuple[str, str]) -> str:
    kind, name = root
    if kind == "frame":
        return f"frame[{name}]"
    if kind == "alloca":
        return f"alloca {name}"
    return "other"


def newest_run_dir() -> Path:
    dirs = [path for path in LOG_ROOT.glob("run-*") if path.is_dir()]
    if not dirs:
        sys.exit("no run-* directory under work/log")
    return max(dirs, key=lambda path: path.stat().st_mtime)


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument("run", nargs="?", help="run-* directory made with ZIG_CO_IR=pre")
    parser.add_argument("--case", help="only modules whose case/unit name contains this substring")
    parser.add_argument("--top", type=int, default=DEFAULT_TOP, help="rows to print (default: 20)")
    parser.add_argument("--all", action="store_true", help="print every row, not just the top")
    return parser.parse_args(argv)


def main(argv: list[str]) -> int:
    args = parse_args(argv)
    run_dir = Path(args.run) if args.run else newest_run_dir()
    if not run_dir.is_dir():
        sys.exit(f"{run_dir}: not a run directory")
    modules = sorted(run_dir.glob("t_*.pre.ll"))
    if not modules:
        sys.exit(f"{run_dir}: no t_*.pre.ll modules (rerun with ZIG_CO_IR=pre)")
    rows: list[tuple[str, str, str, dict[str, int]]] = []
    functions = 0
    selected = 0
    for module in modules:
        case = module.name.removeprefix("t_").removesuffix(".pre.ll")
        if args.case and args.case not in case:
            continue
        selected += 1
        try:
            zfns = lowered_zfns(module.read_text(errors="replace"))
        except ValueError as error:
            sys.exit(f"{module.name}: {error}")
        for symbol, (frame, body) in sorted(zfns.items()):
            functions += 1
            for root, counts in census(body, frame).items():
                rows.append((case, symbol, storage_name(root), counts))
    if functions == 0:
        sys.exit(f"{run_dir}: no lowered zfn found in the selected modules")
    total_loads = sum(counts["loads"] for _, _, _, counts in rows)
    total_uses = sum(counts["uses"] for _, _, _, counts in rows)
    total_stores = sum(counts["stores"] for _, _, _, counts in rows)
    dead = sum(counts["dead"] for _, _, _, counts in rows)
    print(f"{run_dir}: modules={selected} zfns={functions} storage_rows={len(rows)}")
    print(f"loads={total_loads} uses={total_uses} stores={total_stores} dead={dead}")
    print(f"{'case':<40} {'function':<40} {'storage':<18} {'loads':>5} {'uses':>5} {'stores':>6} {'dead':>4}")
    shown = rows if args.all else sorted(rows, key=lambda row: (-row[3]["loads"], row[0], row[1]))[: args.top]
    for case, symbol, storage, counts in shown:
        print(
            f"{case:<40} {symbol:<40} {storage:<18} "
            f"{counts['loads']:>5} {counts['uses']:>5} {counts['stores']:>6} {counts['dead']:>4}"
        )
    if not args.all and len(rows) > len(shown):
        print(f"... {len(rows) - len(shown)} more row(s); use --all or raise --top")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
