#!/usr/bin/env python3
"""Generate a shape matrix of z_fn specimens and classify what the matrix found.

The pass decides how a value crosses a station by recognising the *source* shape Sema left
behind, so its blind spots are combinations rather than single constructs
(docs/discussions/2026-09-14-uniform-lowering-study.md section 1). Hand-written specimens
cannot cover that space: the corpus grew one shape family at a time, which is why the bug
inbox keeps arriving in families. This tool builds the space instead: a *scenario* is a
station position template, a *profile* is the station result type, and a *case* is their
intersection.

Every generated case is a legal program, so the specification's acceptance line ("a legal
program is never rejected", docs/zpass-final.md section 2 section 6) gives every case the same
expectation: compile, run, and reach the asserted value. A rejected or miscompiled case is
therefore a finding, not a broken test -- and the report separates those findings from the
cells whose NYI status the ledger already books, so a new gap is never hidden behind a known
one.

The corpus lands in tests-gen/ (gitignored and reproducible from this file), so generated
cases never accumulate as un-triaged stock in tests-probe/. Running reuses the one matrix
engine through the two ENV vars it documents for exactly this purpose:
`ZIG_CO_SUITE_DIR=tests-gen ZIG_CO_SUITE_MODE=forward ./work/run.sh` -- a second harness is
what conventions.md section 2.5 forbids, an engine invocation is not.

Usage:
    python3 work/tools/gen-shape-matrix.py gen [--out tests-gen]
    python3 work/tools/gen-shape-matrix.py run [keyword...]
    python3 work/tools/gen-shape-matrix.py report [logdir]
    python3 work/tools/gen-shape-matrix.py metrics [--filter keyword]
    python3 work/tools/gen-shape-matrix.py list
"""
from __future__ import annotations

import argparse
import os
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SUITE_DIR = "tests-gen"
SUITE_MODE = "forward"
SCALAR = "scalar"


# ---- profiles: the station result type, its child body, and how main asserts the value ----
# `check` closes the case: the driver has already run to a terminal state, so a wrong value
# must surface as a non-zero exit (the engine reports the error name in its RUNFAIL detail).
PROFILES = [
    dict(name="u32", rt="u32", decl="", child="return v * 10;", ca="0", cb="1",
         family=SCALAR, check="if (rt.state.done != 10) return error.WantDone10;"),
    dict(name="u64", rt="u64", decl="", child="return @as(u64, v) * 10;", ca="0", cb="1",
         family=SCALAR, check="if (rt.state.done != 10) return error.WantDone10;"),
    dict(name="i32", rt="i32", decl="", child="return @as(i32, @intCast(v)) * 10;",
         ca="0", cb="1", family=SCALAR,
         check="if (rt.state.done != 10) return error.WantDone10;"),
    dict(name="bool", rt="bool", decl="", child="return v != 0;", ca="false", cb="true",
         family=SCALAR,
         check="if (!rt.state.done) return error.WantDoneTrue;"),
    dict(name="f64", rt="f64", decl="", child="return @as(f64, @floatFromInt(v)) * 2.0;",
         ca="0.0", cb="1.0", family=SCALAR,
         check="if (rt.state.done != 2.0) return error.WantDone2;"),
    dict(name="void", rt="void", decl="", child="return;", ca="{}", cb="{}",
         family=SCALAR, uses_v=False,
         check="if (rt.state != .done) return error.WantDone;"),
    dict(name="opt-u32", rt="?u32", decl="", child="return v * 10;", ca="null",
         cb="@as(?u32, 1)", family="optional",
         check="if (rt.state.done) |x| {\n        if (x != 10) return error.WantDone10;\n"
               "    } else {\n        return error.WantSome;\n    }"),
    dict(name="err-u32", rt="error{ErrA}!u32", decl="", child="return v * 10;",
         ca="error.ErrA", cb="@as(error{ErrA}!u32, 1)", payload_ca="0", family="error",
         check="if (rt.state.done) |x| {\n        if (x != 10) return error.WantDone10;\n"
               "    } else |_| {\n        return error.WantOk;\n    }"),
    dict(name="ptr-u32", rt="*const u32", decl="const g_val: u32 = 0;\nconst g_ten: u32 = 10;",
         child="return &g_ten;", ca="&g_val", cb="&g_val", family=SCALAR, uses_v=False,
         check="if (rt.state.done.* != 10) return error.WantDone10;"),
    dict(name="slice-u8", rt="[]const u8", decl="", child='return "abc";', ca='""',
         cb='"z"', family="aggregate", uses_v=False,
         check="const d = rt.state.done;\n    if (d.len != 3) return error.WantLen3;"),
    dict(name="struct2", rt="Pair", decl="const Pair = struct { a: u32, b: u32 };",
         child="return .{ .a = 10, .b = 11 };", ca=".{ .a = 0, .b = 0 }",
         cb=".{ .a = 1, .b = 2 }", family="aggregate", uses_v=False,
         check="const d = rt.state.done;\n"
               "    if (d.a != 10 or d.b != 11) return error.WantPair;"),
    dict(name="arr4", rt="[4]u8", decl="", child="return .{ 1, 2, 3, 4 };",
         ca=".{ 0, 0, 0, 0 }", cb=".{ 1, 1, 1, 1 }", family="aggregate", uses_v=False,
         check="const d = rt.state.done;\n    if (d.len != 4 or d[3] != 4) return error.WantArr;"),
    dict(name="union-tag", rt="UTag", decl="const UTag = union(enum) { a: u32, b: u32 };",
         child="return .{ .a = 10 };", ca="UTag{ .a = 0 }", cb="UTag{ .b = 0 }",
         family="aggregate", uses_v=False,
         check="switch (rt.state.done) {\n        .a => |x| if (x != 10) "
               "return error.WantDone10,\n        .b => return error.WantTagA,\n    }"),
    dict(name="vector", rt="@Vector(4, u32)", decl="", child="return @splat(v * 10);",
         ca="@splat(0)", cb="@splat(1)", family="aggregate",
         check="const d = rt.state.done;\n    if (d[0] != 10) return error.WantDone10;"),
]


def scenario_tail_return(rt, ca, cb):
    return "    _ = flag;\n    return z_call child(1);"


def scenario_if_one_arm_return(rt, ca, cb):
    return f"    if (flag) {{\n        return z_call child(1);\n    }}\n    return {ca};"


def scenario_if_one_arm_store(rt, ca, cb):
    return (f"    var r: {rt} = {ca};\n    if (flag) {{\n        r = z_call child(1);\n"
            f"    }}\n    return r;")


def scenario_if_one_arm_store_other_const(rt, ca, cb):
    return (f"    var r: {rt} = {ca};\n    if (flag) {{\n        r = z_call child(1);\n"
            f"    }} else {{\n        r = {cb};\n    }}\n    return r;")


def scenario_if_both_arms_store(rt, ca, cb):
    return (f"    var r: {rt} = {ca};\n    if (flag) {{\n        r = z_call child(1);\n"
            f"    }} else {{\n        r = z_call child(2);\n    }}\n    return r;")


def scenario_if_both_arms_return(rt, ca, cb):
    return (f"    if (flag) {{\n        return z_call child(1);\n    }} else {{\n"
            f"        return z_call child(2);\n    }}")


def scenario_switch_arms(rt, ca, cb):
    return (f"    const k: u32 = if (flag) 0 else 1;\n    switch (k) {{\n"
            f"        0 => return z_call child(1),\n        1 => return {ca},\n"
            f"        else => return {cb},\n    }}")


def scenario_loop_body(rt, ca, cb):
    # Assign the station value on every iteration instead of discarding it: the expected
    # value then stays the profile's station value, so one check per profile covers the
    # matrix (a discarding loop would assert the fallback constant instead).
    return (f"    _ = flag;\n    var r: {rt} = {ca};\n    var i: u32 = 0;\n"
            f"    while (i < 2) : (i += 1) {{\n        r = z_call child(1);\n    }}\n    return r;")


def scenario_nested_if(rt, ca, cb):
    return (f"    if (flag) {{\n        if (flag) {{\n            return z_call child(1);\n"
            f"        }}\n        return {ca};\n    }}\n    return {cb};")


def scenario_block_break(rt, ca, cb):
    return (f"    const r: {rt} = blk: {{\n        if (flag) break :blk z_call child(1);\n"
            f"        break :blk {ca};\n    }};\n    return r;")


def scenario_if_expr(rt, ca, cb):
    return f"    const r: {rt} = if (flag) z_call child(1) else {cb};\n    return r;"


def scenario_try_unwrap(rt, ca, cb):
    return "    _ = flag;\n    return try z_call child(1);"


def scenario_catch_const(rt, ca, cb):
    return f"    _ = flag;\n    return z_call child(1) catch {ca};"


# ---- scenarios: station position templates ----
# `applies` gates a scenario to the profiles where the construct type-checks (an error path
# only exists for an error union, and so on), so a red cell always names a lowering question
# rather than a generator mistake. `booked` names the ledger entry or design slice that
# already owns a red cell: without it a known gap would look like a new finding, and with it
# a genuinely new gap would hide behind the known one.
SCENARIOS = [
    dict(name="tail-return", body=scenario_tail_return, booked="landed: direct tail station"),
    dict(name="if-one-arm-return", body=scenario_if_one_arm_return,
         booked="landed: arm returns the station result"),
    dict(name="if-one-arm-store", body=scenario_if_one_arm_store,
         booked="slice C1 (single-arm station)"),
    dict(name="if-one-arm-store-other-const", body=scenario_if_one_arm_store_other_const,
         booked="slice C1 (single-arm station)"),
    dict(name="if-both-arms-store", body=scenario_if_both_arms_store,
         booked="landed: both arms deliver into one local"),
    dict(name="if-both-arms-return", body=scenario_if_both_arms_return,
         booked="open: both arms return a station result"),
    dict(name="switch-arms", body=scenario_switch_arms, booked="slice C3 (N-arm container)"),
    dict(name="loop-body", body=scenario_loop_body, booked="slice C4 (station in a loop body)"),
    dict(name="nested-if", body=scenario_nested_if, booked="slice C5 (nested container)"),
    dict(name="block-break", body=scenario_block_break,
         booked="ledger: labeled-block-break-zcall"),
    dict(name="if-expr", body=scenario_if_expr, booked="open: if-expression container"),
    dict(name="try-unwrap", body=scenario_try_unwrap,
         applies=lambda p: p["family"] == "error", booked="landed: try container"),
    dict(name="catch-const", body=scenario_catch_const, payload_const=True,
         applies=lambda p: p["family"] == "error", booked="landed: catch-join (const fallback)"),
]

CASE_TEMPLATE = """// shape-matrix: scenario={scenario} profile={profile} family={family} note={note}
// Generated by work/tools/gen-shape-matrix.py; regenerate, never hand-edit.
// A legal program: the specification expects this to compile and run to the asserted value.
{decl}
const std = @import("std");

pub const ZTaskContext = struct {{
    pub const Result = {rt};
    pub const ResumeArg = struct {{}};
}};

z_fn child(v: u32) {rt} {{
    _ = @yield();
    {discard}{child}
}}

z_fn worker(flag: bool) {rt} {{
{body}
}}

pub fn main() !void {{
    var gpa = std.heap.GeneralPurposeAllocator(.{{}}){{}};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{{true}});
    while (rt.state == .yielded) @resume(rt, .{{}});
    {check}
}}
"""


def note_for(profile):
    if profile["family"] == SCALAR:
        return "scalar"
    return f"non-scalar-result ({profile['family']}): ledger item 24 family"


def cases():
    """Yield (case_name, text, scenario, profile) for every applicable intersection."""
    for profile in PROFILES:
        for scenario in SCENARIOS:
            applies = scenario.get("applies")
            if applies is not None and not applies(profile):
                continue
            # A payload const is a different type from the result const (the catch fallback
            # yields the unwrapped payload), so the scenario declares which one it wants.
            ca = profile.get("payload_ca", profile["ca"]) \
                if scenario.get("payload_const") else profile["ca"]
            name = f"{scenario['name']}--{profile['name']}"
            text = CASE_TEMPLATE.format(
                scenario=scenario["name"], profile=profile["name"],
                family=profile["family"], note=note_for(profile),
                decl=profile["decl"], rt=profile["rt"], child=profile["child"],
                discard="" if profile.get("uses_v", True) else "_ = v;\n    ",
                body=scenario["body"](profile["rt"], ca, profile["cb"]),
                check=profile["check"],
            )
            yield name, text, scenario, profile


def write_corpus(out: Path):
    out.mkdir(parents=True, exist_ok=True)
    for stale in out.glob("*.zig"):
        stale.unlink()
    rows = []
    for name, text, scenario, profile in cases():
        (out / f"{name}.zig").write_text(text)
        rows.append(f"{name}\t{scenario['name']}\t{profile['name']}\tpass\t{scenario['booked']}")
    (out / "manifest.tsv").write_text("\n".join(rows) + "\n")
    (out / "README.md").write_text(
        "# tests-gen: generated shape matrix (not a curated suite)\n\n"
        f"{len(rows)} cases, generated by `work/tools/gen-shape-matrix.py gen`.\n"
        "Regenerate rather than edit: the corpus is derived data, so it stays out of git and\n"
        "never accumulates as un-triaged stock in tests-probe/. Run it through the engine:\n\n"
        "    python3 work/tools/gen-shape-matrix.py run\n"
        "    python3 work/tools/gen-shape-matrix.py report\n")
    return rows


def newest_logdir():
    logs = sorted((ROOT / "work/log").glob("run-gen-*"), key=lambda p: p.stat().st_mtime)
    return logs[-1] if logs else None


def parse_verdicts(logdir: Path):
    verdicts = {}
    matrix = logdir / "matrix.log"
    for line in matrix.read_text(errors="replace").splitlines():
        match = re.match(r"^(PASS|REJECT|COMPILED|RUNFAIL|TIMEOUT|CRASH) ([^:]+)(?:: (.*))?$",
                         line)
        if match:
            verdicts[match.group(2).strip()] = (match.group(1), (match.group(3) or "").strip())
    return verdicts


def read_manifest(out: Path):
    manifest = {}
    for line in (out / "manifest.tsv").read_text().splitlines():
        name, scenario, profile, expectation, booked = line.split("\t")
        manifest[name] = (scenario, profile, expectation, booked)
    return manifest


def reproduce_cases(out: Path):
    """Write the corpus if it is missing, so report/metrics work on a fresh checkout."""
    if not (out / "manifest.tsv").exists():
        write_corpus(out)


def cmd_gen(args):
    rows = write_corpus(ROOT / args.out)
    print(f"shape matrix: {len(rows)} cases written to {args.out}/")
    families = {}
    for row in rows:
        families[row.split("\t")[2]] = families.get(row.split("\t")[2], 0) + 1
    for profile, count in sorted(families.items()):
        print(f"  {profile:12s} {count}")
    return 0


def cmd_list(args):
    for name, _, scenario, profile in cases():
        print(f"{name}\t{scenario['name']}\t{profile['name']}\t{scenario['booked']}")
    return 0


def cmd_run(args):
    reproduce_cases(ROOT / SUITE_DIR)
    env = dict(os.environ)
    env["ZIG_CO_SUITE_DIR"] = SUITE_DIR
    env["ZIG_CO_SUITE_MODE"] = SUITE_MODE
    cmd = ["./work/run.sh", *args.keyword]
    print(f"+ ZIG_CO_SUITE_DIR={SUITE_DIR} ZIG_CO_SUITE_MODE={SUITE_MODE} {' '.join(cmd)}")
    return subprocess.call(cmd, cwd=ROOT, env=env)


def cmd_report(args):
    logdir = Path(args.logdir) if args.logdir else newest_logdir()
    if logdir is None or not logdir.exists():
        print("no run-gen-* directory found; run the matrix first", file=sys.stderr)
        return 2
    manifest = read_manifest(ROOT / SUITE_DIR)
    verdicts = parse_verdicts(logdir)
    buckets = {}
    findings = []
    missing = []
    for name, (scenario, profile, expectation, booked) in sorted(manifest.items()):
        verdict, detail = verdicts.get(name, ("MISSING", ""))
        buckets[verdict] = buckets.get(verdict, 0) + 1
        if verdict == "MISSING":
            missing.append(name)
        elif verdict != "PASS":
            findings.append((name, scenario, profile, verdict, detail, booked))
    print(f"shape matrix report: {logdir.name}")
    total = len(manifest)
    print(f"cases={total} " + " ".join(f"{k}={v}" for k, v in sorted(buckets.items())))
    if missing:
        print(f"  {len(missing)} case(s) had no verdict line")
    print("\nmatrix (rows = scenario, columns = profile; P pass, R reject, ! runfail, C crash)")
    grid_profiles = [p["name"] for p in PROFILES]
    grid_scenarios = [s["name"] for s in SCENARIOS]
    print("  {:<28s}".format("scenario") + "".join(f"{p[:6]:>8s}" for p in grid_profiles))
    for scenario in grid_scenarios:
        cells = []
        for profile in grid_profiles:
            verdict = verdicts.get(f"{scenario}--{profile}", ("-", ""))[0]
            cells.append({"PASS": "P", "REJECT": "R", "RUNFAIL": "!", "CRASH": "C",
                          "COMPILED": "?", "TIMEOUT": "T"}.get(verdict, "."))
        print(f"  {scenario:<28s}" + "".join(f"{c:>8s}" for c in cells))
    if not findings:
        print("\nno findings: every generated legal program compiled and reached its value")
        return 0
    print(f"\n{len(findings)} finding(s), grouped by scenario:")
    by_scenario = {}
    for finding in findings:
        by_scenario.setdefault(finding[1], []).append(finding)
    for scenario, rows in sorted(by_scenario.items()):
        print(f"  {scenario} ({len(rows)})  booked: {rows[0][5]}")
        for name, _, profile, verdict, detail, _ in rows:
            print(f"    {verdict:8s} {profile:12s} {detail[:100]}")
    return 0


def cmd_metrics(args):
    """Run the matrix with IR dumps to the run directory and read the actor evidence.

    Two sizes are comparable across the whole corpus and survive a lowering change: the frame
    the spawn allocates (the engine's spawn_alloc argument) and the size of the lowered actor
    in IR instructions and basic blocks. They are the phase-2 baseline the study asked for
    (docs/discussions/2026-09-14-zlower-architecture-review.md section 2, D6). The allocation's alignment request is
    recorded next to the frame size: it is the one number that shows whether the pass asked for
    as much alignment as the frame needs.
    """
    reproduce_cases(ROOT / SUITE_DIR)
    env = dict(os.environ)
    env["ZIG_CO_SUITE_DIR"] = SUITE_DIR
    env["ZIG_CO_SUITE_MODE"] = SUITE_MODE
    env["ZIG_CO_ZFLAGS"] = "--verbose-llvm-ir"
    cmd = ["./work/run.sh", *([args.filter] if args.filter else [])]
    print(f"+ ZIG_CO_ZFLAGS=--verbose-llvm-ir {' '.join(cmd)}")
    rc = subprocess.call(cmd, cwd=ROOT, env=env)
    # rc=1 means red verdicts, which in this suite are the findings themselves; only the
    # engine's own failures (config or disk, rc>=2) make the evidence unusable.
    if rc >= 2:
        print(f"matrix engine failed (rc={rc}); metrics incomplete", file=sys.stderr)
        return 2
    logdir = newest_logdir()
    return measure(logdir)


FRAME_RE = re.compile(r"@ztask\.spawn_alloc\((?:[^()]|\([^()]*\))*?, i64 (\d+), i64 (\d+)\)")
DEFINE_RE = re.compile(r"^define .*@([^\s(]+)\(")


def measure(logdir: Path):
    rows = []
    for log in sorted(logdir.glob("t_*.c.log")):
        name = log.name[len("t_"):-len(".c.log")]
        matches = FRAME_RE.findall(log.read_text(errors="replace"))
        insts, blocks = actor_sizes(log, name)
        frame, align = matches[-1] if matches else ("-", "-")
        rows.append((name, frame, align, insts, blocks))
    out = logdir / "metrics.tsv"
    out.write_text("case\tframe_bytes\talloc_align\tactor_insts\tactor_blocks\n"
                   + "".join(f"{n}\t{f}\t{a}\t{i}\t{b}\n" for n, f, a, i, b in rows))
    print(f"metrics: {len(rows)} case(s) -> {out}")
    print(f"{'case':34s} {'frame':>6s} {'align':>6s} {'insts':>6s} {'blocks':>7s}")
    for name, frame, align, insts, blocks in rows:
        print(f"{name:34s} {frame:>6s} {align:>6s} {insts:>6d} {blocks:>7d}")
    return 0


def actor_sizes(log: Path, case: str):
    """Count IR instructions and blocks of the actor functions that belong to this case.

    The actor keeps the source name (`<module>.<fn>`), so the case name is the module prefix:
    matching on it excludes every std/compiler-rt function the dump also carries.
    """
    insts, blocks, inside = 0, 0, False
    for line in log.read_text(errors="replace").splitlines():
        match = DEFINE_RE.match(line)
        if match:
            symbol = match.group(1)
            # The pass lowers the z_fn actors; `main` is the driver the specimen wrote, so
            # counting it would blur the actor baseline with the harness's own code.
            inside = symbol.startswith(case + ".") and not symbol.endswith(".main")
            if inside:
                blocks += 1  # the entry block
            continue
        if not inside:
            continue
        if line.startswith("}"):
            inside = False
            continue
        stripped = line.strip()
        if stripped.endswith(":"):
            blocks += 1
        elif stripped and not stripped.startswith(";"):
            insts += 1
    return insts, blocks


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="cmd", required=True)
    gen = sub.add_parser("gen", help="write the corpus")
    gen.add_argument("--out", default=SUITE_DIR, help="target directory (default: tests-gen)")
    gen.set_defaults(func=cmd_gen)
    run = sub.add_parser("run", help="run the corpus through the matrix engine")
    run.add_argument("keyword", nargs="*", help="case-name filter (engine keyword semantics)")
    run.set_defaults(func=cmd_run)
    report = sub.add_parser("report", help="classify the newest run against the manifest")
    report.add_argument("logdir", nargs="?", help="run-gen-* directory (default: newest)")
    report.set_defaults(func=cmd_report)
    metrics = sub.add_parser("metrics", help="measure frame size and actor size per case")
    metrics.add_argument("--filter", help="case-name filter for the measurement run")
    metrics.set_defaults(func=cmd_metrics)
    listing = sub.add_parser("list", help="print the case plan without writing")
    listing.set_defaults(func=cmd_list)
    args = parser.parse_args()
    return args.func(args)


if __name__ == "__main__":
    raise SystemExit(main())
