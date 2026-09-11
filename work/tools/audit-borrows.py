#!/usr/bin/env python3
"""Borrow-lifetime audit for work/zig-src/src/z_lower.zig.

Rules R1-R4 cover AIR *body* borrows (BodyRef discipline). Rule R5 covers the
sibling class: *instruction-table* borrows (`.items(.tag/.data)`, `air_extra.items`).

  R1. No `.get()` result is ever bound to a name (every consumption calls get itself).
  R2. Every named `= bodyOf(` borrow must live in a pure function; impure
      functions must use handles/cursors.
  R3. Every `for (body)` loop over a body must go through a BodyCursor when the
      enclosing function is impure.
  R4. `bodyOf(` may only appear inside handle constructors (borrowBody/bodyRefOf),
      the BodyRef.get primitive itself, or provably append-free recursion.
  R5. In any function that (transitively) grows the AIR tables, no named
      table-slice bind may have a use textually after a growth point. Read live
      per use (tagOf/dataOf) instead.

Purity model: scopes are brace-matched (top-level `fn`/`pub fn` plus nested
`fn` methods - a `pub fn` miss once hid lowerFnBody's entry counting loop from
this script). A scope is IMPURE when its own lines contain a direct growth
pattern (LowerWriter appends, addExtra, ensureUnusedCapacity, writeBodyAt,
spliceAtLoc, *Rewrite commits, setMainBody, rollback shrink, direct table
appends) or call an IMPURE scope (fixpoint over the call graph, computed on
comment/string-stripped bodies). Walker.visit/extra come out PURE automatically
(in-place writes only, callees pure) - no allowlist. Same-name binds in one
scope attach uses to the nearest preceding bind (lexical shadowing).
Cross-file calls are assumed pure: every AIR append reachable from this pass
goes through a direct pattern textually in this file (the pass owns its
tables); the reviewed query-only externals are resolveValue/typeOfIndex/
zigTypeTag/abiSize family (InternPool growth never moves AIR slices).

R5 is deliberately branch-insensitive (bind < growth < use textually = flag):
safety must not depend on which branch ran. plantSurveyShape's loop fast path
used to call lowerCompLoopBodyFast mid-survey in a returning branch - legal but
one edit away from a live dangling read; the delegation now lives with the
caller (PlantSurveyOutcome.fast_loop) so the survey is provably pure.

Exit nonzero with CHECK! lines when a rule is violated.
"""
import re
import sys

SRC = "work/zig-src/src/z_lower.zig"
KEYWORDS = {
    "if", "for", "while", "switch", "return", "try", "catch", "defer",
    "errdefer", "unreachable", "break", "continue", "and", "or", "orelse",
    "async", "await", "suspend", "resume", "usingnamespace", "comptime",
    "inline", "noinline", "callconv", "addrspace", "align", "linksection",
    "threadlocal", "test",
}

GROWTH = re.compile(
    r"writer\.|addExtra|ensureUnusedCapacity|writeBodyAt|spliceAtLoc|"
    r"zSwitchRewrite\(|zCondRewrite\(|setMainBody|shrinkRetainingCapacity|"
    r"appendAssumeCapacity|air_instructions\.append|air_extra\.append|\.restore\("
)
# Bare calls only (no `.` receiver): method calls (`buf.append(`, `walker.slot(`)
# never resolve to same-named scopes elsewhere (`LowerWriter.append` once
# poisoned the whole fixpoint through side-buffer appends). AIR-growing receivers
# are already covered by direct patterns above (`writer\.`, `.restore(`).


def strip(line):
    line = line.split("//")[0]
    return re.sub(r'"(?:[^"\\]|\\.)*"', '""', line)


def main() -> int:
    raw = open(SRC).read().split("\n")
    code = [strip(line) for line in raw]

    # Brace-matched scopes for every `fn` opener (top-level, pub, nested).
    openers = []
    for i, line in enumerate(code):
        m = re.match(r"^(\s*)(?:pub )?fn (\w+)", line)
        if m:
            openers.append((len(m.group(1)), m.group(2), i))
    scopes = []  # (name, start0, end0excl, parent_idx)
    for indent, name, s in openers:
        depth = 0
        opened = False
        end = len(raw)
        for j in range(s, len(raw)):
            depth += code[j].count("{") - code[j].count("}")
            if code[j].count("{"):
                opened = True
            if opened and depth <= 0:
                end = j + 1
                break
        scopes.append([name, s, end])
    # Parent = smallest enclosing scope; innermost-wins attribution.
    order = sorted(range(len(scopes)), key=lambda k: (scopes[k][1], -(scopes[k][2])))
    parent = [-1] * len(scopes)
    for k in order:
        s, e = scopes[k][1], scopes[k][2]
        best = -1
        for m in order:
            if m == k:
                continue
            if scopes[m][1] < s and e <= scopes[m][2]:
                if best == -1 or scopes[m][1] > scopes[best][1]:
                    best = m
        parent[k] = best

    def scope_of(line1):
        idx = line1 - 1
        best = -1
        for k, (name, s, e) in enumerate(scopes):
            if s <= idx < e:
                if best == -1 or s > scopes[best][1]:
                    best = k
        return best

    by_name = {}
    for k, (name, s, e) in enumerate(scopes):
        by_name.setdefault(name, []).append(k)

    def own_lines(k):
        s, e = scopes[k][1], scopes[k][2]
        child_ranges = [(scopes[m][1], scopes[m][2]) for m in range(len(scopes)) if parent[m] == k]
        out = []
        for j in range(s, e):
            if any(a <= j < b for a, b in child_ranges):
                continue
            out.append(j)
        return out

    def iscode(line):
        return not re.match(r"^(\s*)(?:pub )?fn ", line) and not line.strip().startswith("//")

    # Direct-growth scopes.
    direct = set()
    for k, (name, s, e) in enumerate(scopes):
        for j in own_lines(k):
            if not iscode(raw[j]):
                continue
            if name in ("zCondRewrite", "zSwitchRewrite"):
                continue
            if GROWTH.search(code[j]):
                direct.add(k)
                break

    # Call graph + fixpoint impurity (bare calls only, see note above).
    calls = {}
    for k, (name, s, e) in enumerate(scopes):
        seen = set()
        for j in own_lines(k):
            for callee in re.findall(r"(?<![\w.])([A-Za-z_]\w*)\s*\(", code[j]):
                if callee in by_name and callee not in KEYWORDS and callee != name:
                    seen.add(callee)
        calls[k] = seen

    def resolve(callee, from_k):
        cands = by_name[callee]
        if len(cands) == 1:
            return cands[0]
        for c in cands:  # prefer sibling scope (same parent)
            if parent[c] == parent[from_k]:
                return c
        return cands[0]

    impure = set(direct)
    changed = True
    while changed:
        changed = False
        for k in range(len(scopes)):
            if k not in impure and any(resolve(c, k) in impure for c in calls[k]):
                impure.add(k)
                changed = True

    failures = []

    def sname(k):
        return scopes[k][0] if k != -1 else "<top>"

    # R1: bound get() results (bare `= <handle>.get();` - binding a live slice).
    for i, line in enumerate(raw):
        if not iscode(line):
            continue
        if re.search(r"=\s*\w[\w.]*\.get\(\)\s*;", line):
            failures.append(f"R1 CHECK! line@{i + 1}: bound get() result: {line.strip()[:90]}")

    # R2: named bodyOf borrows must sit in pure scopes.
    bindpat = re.compile(r"const (\w+)\s*(?::[^=]+)?=\s*bodyOf\(")
    for i, line in enumerate(raw):
        if not iscode(line):
            continue
        m = bindpat.search(line)
        if not m:
            continue
        k = scope_of(i + 1)
        if k in impure:
            failures.append(
                f"R2 CHECK! line@{i + 1} {sname(k)}: named bodyOf borrow in impure scope"
            )

    # R3: cursor-less `for (body)` iteration inside impure scopes.
    body_names = {
        "body", "arm", "loop_body", "block_body", "then_body", "else_body",
        "container_body", "cond_members", "wrap_body", "pre_body",
        "orig_cond_body", "orig_then", "orig_else", "orig_loop_body",
        "child_body", "then_now", "block_now", "member_slice", "owner_body",
        "main_body", "arm_body", "old_body", "other_arm", "keep_other",
        "cond", "then_arm", "else_arm",
    }
    forpat = re.compile(r"for \((\w+)(?:\[.+?\])?(?:, 0\.\.)?\) \|\w+")
    for i, line in enumerate(raw):
        if not iscode(line):
            continue
        m = forpat.search(line)
        if not m:
            continue
        if m.group(1) not in body_names:
            continue
        k = scope_of(i + 1)
        if k in impure and ".items" not in line and "orig_body.items" not in line:
            failures.append(
                f"R3 CHECK! line@{i + 1} {sname(k)}: cursor-less iteration over "
                f"'{m.group(1)}' in impure scope (manual review)"
            )

    # R4: bodyOf call sites restricted to handle constructors (same statement,
    # +-4 lines for wrapped calls), the get() primitive, and append-free recursion.
    pure_names = {
        "collectBodyAllocsIn", "verifyBody", "findUnskippedRec",
        "locateMarkerRec", "bodyOf",
    }
    for i, line in enumerate(raw):
        if not iscode(line):
            continue
        if "bodyOf(" not in line or "fn bodyOf" in line:
            continue
        k = scope_of(i + 1)
        window = "".join(raw[max(0, i - 4):i + 1])
        ok = sname(k) in pure_names or "borrowBody" in window or "bodyRefOf" in window
        if not ok:
            failures.append(f"R4 CHECK! line@{i + 1} {sname(k)}: raw bodyOf use: {line.strip()[:90]}")

    # R5: no use of a bound table slice after a growth point in impure scopes.
    # Two bind shapes: raw table slices, and Air views (airViewOf snapshots the
    # instructions slice; only .typeOf*/.instructions uses count - .extraData /
    # .getMainBody read through the live extra pointer and return values).
    slicepat = re.compile(
        r"(?:const|var) (\w+)\s*(?::[^=]+)?=\s*"
        r"(?:self\.|walker\.sema\.|nested_walker\.sema\.|sema\.)"
        r"air_(?:instructions\.items\(\.(?:tag|data)\)|extra\.items)\s*;"
    )
    viewpat = re.compile(r"(?:const|var) (\w+)\s*=\s*airViewOf\(sema\)\s*;")
    viewusetmpl = r"(?<![\w.])(%s)\.(?:typeOf\w*|instructions)(?![\w])"
    usetmpl = r"(?<![\w.])(%s)(?![\w])"
    binds = []
    for i, line in enumerate(raw):
        if not iscode(line):
            continue
        m = slicepat.search(line)
        if m:
            binds.append((i, m.group(1), usetmpl))
            continue
        m = viewpat.search(line)
        if m:
            binds.append((i, m.group(1), viewusetmpl))
    for i, name, tmpl in binds:
        line = raw[i]
        k = scope_of(i + 1)
        if k not in impure:
            continue
        s, e = scopes[k][1], scopes[k][2]
        own = set(own_lines(k))
        growth_lines = []
        for j in sorted(own):
            if j <= i or not iscode(raw[j]):
                continue
            if GROWTH.search(code[j]):
                growth_lines.append(j + 1)
                continue
            hit = False
            for callee in re.findall(r"(?<![\w.])([A-Za-z_]\w*)\s*\(", code[j]):
                if callee in by_name and callee not in KEYWORDS and resolve(callee, k) in impure:
                    hit = True
                    break
            if hit:
                growth_lines.append(j + 1)
        # Nearest FOLLOWING bind of the same name (lexical shadowing): uses past
        # it belong to the new bind, not this one (either bind shape re-binds).
        next_bind = e
        for j in range(i + 1, e - 1):
            if j not in own or not iscode(raw[j]):
                continue
            mb = slicepat.search(raw[j]) or viewpat.search(raw[j])
            if mb and mb.group(1) == name:
                next_bind = j
                break
        bad = []
        for j in sorted(own):
            if j <= i or j >= next_bind or not iscode(raw[j]):
                continue
            if re.search(tmpl % re.escape(name), code[j]):
                if any(g < j + 1 for g in growth_lines if g > i + 1):
                    bad.append(j + 1)
        if bad:
            first_g = min(g for g in growth_lines if g > i + 1 and g < bad[0])
            failures.append(
                f"R5 CHECK! line@{i + 1} {sname(k)}: '{name}' used at {bad[0]} "
                f"after growth at {first_g} (read live per use)"
            )

    # Rollback uniqueness: only ZSnapshot.restore may shrink tables.
    for i, line in enumerate(raw):
        if not iscode(line):
            continue
        if "shrinkRetainingCapacity" in line and "fn restore" not in "".join(
            raw[max(0, i - 6):i]
        ):
            failures.append(f"ROLLBACK CHECK! line@{i + 1}: table shrink outside restore")

    for failure in failures:
        print(failure)
    print(f"audit done: {len(failures)} findings ({len(impure)} impure scopes)")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
