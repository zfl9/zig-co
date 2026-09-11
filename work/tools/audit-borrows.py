#!/usr/bin/env python3
"""Borrow-lifetime audit for work/zig-src/src/z_lower.zig (BodyRef discipline).

Checks the structural rules that keep AIR body borrows realloc-safe:
  R1. No `.get()` result is ever bound to a name (every consumption calls get itself).
  R2. Every named `= bodyOf(` borrow must live in a function with zero air-table
      growth (pure recognizers); growth functions must use handles/cursors.
  R3. Every `for (X)` loop over a body must go through a BodyCursor when the
      enclosing function can grow the tables (this script flags cursor-less
      iterations inside growth functions for manual review).
  R4. `bodyOf(` may only appear inside handle constructors (borrowBody/bodyRefOf),
      the BodyRef.get primitive itself, or provably append-free recursion.

Air-table growth = writer.*, addExtra, ensureUnusedCapacity, writeBodyAt,
spliceAtLoc, *Rewrite commits, setMainBody, shrinkRetainingCapacity,
appendAssumeCapacity.

Exit nonzero with CHECK! lines when a rule is violated. Append-free functions are
only safe while they stay append-free: any new growth call inside them re-opens
the audit for that function.
"""
import re
import subprocess
import sys

SRC = "work/zig-src/src/z_lower.zig"


def main() -> int:
    src = open(SRC).read().split("\n")
    fns = []
    for i, line in enumerate(src):
        m = re.match(r"^fn (\w+)", line)
        if m:
            fns.append((m.group(1), i))
    fns.append(("<end>", len(src)))

    def frange(line1):
        for k in range(len(fns) - 1):
            if fns[k][1] < line1 <= fns[k + 1][1]:
                return (fns[k][0], fns[k][1] + 1, fns[k + 1][1] + 1)
        return ("<top>", 1, len(src))

    def iscode(line):
        return not (line.startswith("fn ") or line.strip().startswith("//"))

    growth = re.compile(
        r"writer\.|addExtra|ensureUnusedCapacity|writeBodyAt|spliceAtLoc|"
        r"zSwitchRewrite\(|zCondRewrite\(|setMainBody|shrinkRetainingCapacity|"
        r"appendAssumeCapacity"
    )
    growth_fns = set()
    for i, line in enumerate(src):
        if not iscode(line):
            continue
        if "fn zCondRewrite" in line or "fn zSwitchRewrite" in line:
            continue
        if growth.search(line):
            growth_fns.add(frange(i + 1)[0])

    failures = []

    # R1: bound get() results (bare `= <handle>.get();` — binding a live slice).
    # Indexed (`.get()[i]`), measured (`.get().len`) and call-arg forms bind
    # values, not slices, and are sanctioned immediate consumption (R4).
    for i, line in enumerate(src):
        if not iscode(line):
            continue
        if re.search(r"=\s*\w[\w.]*\.get\(\)\s*;", line):
            failures.append(f"R1 CHECK! line@{i + 1}: bound get() result: {line.strip()[:90]}")

    # R2: named bodyOf borrows must sit in growth-free functions.
    bindpat = re.compile(r"const (\w+)\s*(?::[^=]+)?=\s*bodyOf\(")
    for i, line in enumerate(src):
        if not iscode(line):
            continue
        m = bindpat.search(line)
        if not m:
            continue
        fn = frange(i + 1)[0]
        if fn in growth_fns:
            failures.append(
                f"R2 CHECK! line@{i + 1} {fn}: named bodyOf borrow in growth function"
            )

    # R3: cursor-less `for (body)` iteration inside growth functions. Only
    # sema-backed body names count; owned side buffers (X.items, params, appstate)
    # are a separate, already-audited class.
    body_names = {
        "body", "arm", "loop_body", "block_body", "then_body", "else_body",
        "container_body", "cond_members", "wrap_body", "pre_body",
        "orig_cond_body", "orig_then", "orig_else", "orig_loop_body",
        "child_body", "then_now", "block_now", "member_slice", "owner_body",
        "main_body", "arm_body", "old_body", "other_arm", "keep_other",
        "cond", "then_arm", "else_arm",
    }
    forpat = re.compile(r"for \((\w+)(?:\[.+?\])?(?:, 0\.\.)?\) \|\w+")
    for i, line in enumerate(src):
        if not iscode(line):
            continue
        m = forpat.search(line)
        if not m:
            continue
        name = m.group(1)
        if name not in body_names:
            continue
        fn = frange(i + 1)[0]
        if fn in growth_fns and ".items" not in line and "orig_body.items" not in line:
            failures.append(
                f"R3 CHECK! line@{i + 1} {fn}: cursor-less iteration over '{name}' "
                "in growth function (manual review)"
            )

    # R4: bodyOf call sites restricted to handle constructors (borrowBody/bodyRefOf
    # on the same statement, ±4 lines for wrapped calls), the get() primitive, and
    # provably append-free recursion.
    pure_fns = {
        "collectBodyAllocsIn", "verifyBody", "findUnskippedRec",
        "locateMarkerRec", "bodyOf",
    }
    for i, line in enumerate(src):
        if not iscode(line):
            continue
        if "bodyOf(" not in line or "fn bodyOf" in line:
            continue
        fn = frange(i + 1)[0]
        window = "".join(src[max(0, i - 4):i + 1])
        ok = (
            fn in pure_fns
            or "borrowBody" in window
            or "bodyRefOf" in window
        )
        if not ok:
            failures.append(f"R4 CHECK! line@{i + 1} {fn}: raw bodyOf use: {line.strip()[:90]}")

    # Rollback uniqueness: only ZSnapshot.restore may shrink tables.
    for i, line in enumerate(src):
        if not iscode(line):
            continue
        if "shrinkRetainingCapacity" in line and "fn restore" not in "".join(
            src[max(0, i - 6):i]
        ):
            failures.append(f"ROLLBACK CHECK! line@{i + 1}: table shrink outside restore")

    for failure in failures:
        print(failure)
    print(f"audit done: {len(failures)} findings ({len(growth_fns)} growth functions)")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
