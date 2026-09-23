#!/usr/bin/env python3
"""Borrow-lifetime audit for work/zig-src/src/z_lower.zig.

Seven borrow rules, each named for the violation it flags. bound_get,
impure_borrow, cursorless_loop and raw_bodyof cover AIR *body* borrows (BodyRef
discipline). use_after_growth covers the sibling class: *instruction-table*
borrows (`.items(.tag/.data)`, `air_extra.items`). slice_return covers the
materialization that keeps slipping through: a helper that borrows a body and
returns it as a slice instead of a handle; carrier_slice covers the same slice
hidden in a carrier type.

  bound_get. No `.get()` result is ever bound to a name (every consumption calls get itself).
  impure_borrow. Every named `= bodyOf(` borrow must live in a pure function; impure
      functions must use handles/cursors.
  cursorless_loop. Every `for (body)` loop over an AIR-sourced body must go through a
      BodyCursor when the enclosing function is impure. A body-named variable
      re-bound from an owned buffer (`x = local.items`) no longer borrows AIR,
      so later loops over it are not flagged.
  raw_bodyof. `bodyOf(` may only appear inside handle constructors (borrowBody/bodyRefOf),
      the BodyRef.get primitive itself, or provably append-free recursion.
  use_after_growth. In any function that (transitively) grows the AIR tables, no named
      table-slice bind may have a use textually after a growth that touches its
      own table. `air_instructions` binds (tag/data slices, Air views) care only
      about instruction growth; `air_extra.items` binds only about extra growth.
      Read live per use (tagOf/dataOf) instead.
  slice_return. A function that borrows a body must not return it as `[]const Air.Inst.Index`
      (or an optional of it): return a `BodyRef` handle so callers cannot bind a
      slice across a growth point. The two reviewed primitives (bodyOf,
      BodyRef.get) are allowlisted.
  carrier_slice. Nor may it return the slice hidden in a carrier type (a `const T = []const
      Air.Inst.Index` alias, or a struct/union with such a field): the caller
      binding `t.field` across its own appends is the same hazard.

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

use_after_growth is deliberately branch-insensitive (bind < growth < use textually = flag):
safety must not depend on which branch ran. A returning branch that appends
mid-survey is legal but one edit away from a live dangling read, so the rule
flags the textual order and keeps the survey provably pure regardless of
control flow.

Exit nonzero with CHECK! lines when a rule is violated.
"""
import re
import sys

SRC = sys.argv[1] if len(sys.argv) > 1 else "work/zig-src/src/z_lower.zig"
KEYWORDS = {
    "if", "for", "while", "switch", "return", "try", "catch", "defer",
    "errdefer", "unreachable", "break", "continue", "and", "or", "orelse",
    "async", "await", "suspend", "resume", "usingnamespace", "comptime",
    "inline", "noinline", "callconv", "addrspace", "align", "linksection",
    "threadlocal", "test",
}

# Growth is tracked per table: 'i' = air_instructions (tag/data arrays move on
# realloc), 'e' = air_extra (body slices move). `writer.` covers LowerWriter,
# whose methods can touch both tables.
INSTR_GROWTH = re.compile(r"writer\.|air_instructions\.(?:append|ensureUnusedCapacity)")
EXTRA_GROWTH = re.compile(
    r"writer\.|addExtra|air_extra\.(?:append|ensureUnusedCapacity)|writeBodyAt|spliceAtLoc|"
    r"zSwitchRewrite\(|zCondRewrite\(|setMainBody|shrinkRetainingCapacity|\.restore\("
)
# Body names whose `for (...)` iteration is a borrow risk when AIR-sourced.
BODY_NAMES = {
    "body", "arm", "loop_body", "block_body", "then_body", "else_body",
    "container_body", "cond_members", "wrap_body", "pre_body",
    "orig_cond_body", "orig_then", "orig_else", "orig_loop_body",
    "child_body", "then_now", "block_now", "member_slice", "owner_body",
    "main_body", "arm_body", "old_body", "other_arm", "keep_other",
    "cond", "then_arm", "else_arm",
}
# A body-named bind is AIR-sourced when its RHS comes from a borrow constructor;
# an owned buffer (`x = local.items`) re-binds the name away from AIR.
AIR_SRC = re.compile(
    r"bodyOf\(|borrowBody\(|bodyRefOf\(|surveyBodyMembers\(|surveyBodyRef\(|getMainBody\("
)
# Read-only recursion that legitimately uses the bare bodyOf slice.
PURE_BODY_NAMES = {
    "collectBodyTaggedIn", "collectBodyAllocsIn", "verifyBody", "findUnskippedRec",
    "locateMarkerRec", "bodyOf",
}
# Reviewed slice-returning primitives (see slice_return): the constructor and the handle
# read. Any other body-slice return is a materialization hazard.
RET_SLICE_OK = {"bodyOf", "get"}
RET_SLICE = re.compile(r"\)\s*[^;{]*\??\[\]const Air\.Inst\.Index")
# carrier_slice support: a carrier type holds the body slice behind a name, so a helper can
# return it without the return type ever spelling the slice out.
BODY_SLICE_TXT = re.compile(r"\[\](?:const )?Air\.Inst\.Index")
BORROW_SRC = re.compile(
    r"bodyOf\(|borrowBody\(|bodyRefOf\(|surveyBodyMembers\(|surveyBodyRef\(|getMainBody\("
)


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

    def line_growth(line):
        classes = set()
        if INSTR_GROWTH.search(line):
            classes.add("i")
        if EXTRA_GROWTH.search(line):
            classes.add("e")
        return classes

    def line_callees(line):
        return re.findall(r"(?<![\w.])([A-Za-z_]\w*)\s*\(", line)

    # Direct growth per scope.
    direct = {}
    for k, (name, s, e) in enumerate(scopes):
        classes = set()
        for j in own_lines(k):
            if not iscode(raw[j]):
                continue
            if name in ("zCondRewrite", "zSwitchRewrite"):
                continue
            classes |= line_growth(code[j])
        if classes:
            direct[k] = classes

    # Call graph + fixpoint over grown tables (bare calls only: method calls
    # never resolve to same-named scopes elsewhere).
    calls = {}
    for k, (name, s, e) in enumerate(scopes):
        seen = set()
        for j in own_lines(k):
            for callee in line_callees(code[j]):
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

    grown = {k: set(v) for k, v in direct.items()}
    changed = True
    while changed:
        changed = False
        for k in range(len(scopes)):
            classes = set(grown.get(k, ()))
            for c in calls[k]:
                classes |= grown.get(resolve(c, k), set())
            if classes != grown.get(k, set()):
                grown[k] = classes
                changed = True
    impure = {k for k, classes in grown.items() if classes}

    failures = []

    def sname(k):
        return scopes[k][0] if k != -1 else "<top>"

    # bound_get: bound get() results (bare `= <handle>.get();` - binding a live slice).
    for i, line in enumerate(raw):
        if not iscode(line):
            continue
        if re.search(r"=\s*\w[\w.]*\.get\(\)\s*;", line):
            failures.append(f"bound_get CHECK! line@{i + 1}: bound get() result: {line.strip()[:90]}")

    # impure_borrow: named bodyOf borrows must sit in pure scopes.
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
                f"impure_borrow CHECK! line@{i + 1} {sname(k)}: named bodyOf borrow in impure scope"
            )

    # cursorless_loop: cursor-less `for (body)` iteration over an AIR-sourced body in an
    # impure scope. Owned re-binds (`main_body = norm_body.items`) are exempt.
    def nearest_bind(name, loop_line0, k):
        s = scopes[k][1]
        for j in range(loop_line0 - 1, s - 1, -1):
            if scope_of(j + 1) != k:
                continue
            line = code[j]
            if re.search(r"(?:const|var)\s+%s\b" % re.escape(name), line) or re.match(
                r"\s*%s\s*=" % re.escape(name), line
            ):
                return line
        return None

    def body_bind_is_air(name, loop_line0, k):
        line = nearest_bind(name, loop_line0, k)
        if line is None:
            return True  # unknown source: stay conservative
        eq = line.find("=")
        rhs = line[eq + 1:] if eq >= 0 else ""
        if AIR_SRC.search(rhs):
            return True
        if ".items" in rhs:
            return False
        return True

    forpat = re.compile(r"for \((\w+)(?:\[.+?\])?(?:, 0\.\.)?\) \|\w+")
    for i, line in enumerate(raw):
        if not iscode(line):
            continue
        m = forpat.search(line)
        if not m:
            continue
        name = m.group(1)
        if name not in BODY_NAMES:
            continue
        if ".items" in line or "orig_body.items" in line:
            continue
        k = scope_of(i + 1)
        if k in impure and body_bind_is_air(name, i, k):
            failures.append(
                f"cursorless_loop CHECK! line@{i + 1} {sname(k)}: cursor-less iteration over "
                f"'{name}' in impure scope (manual review)"
            )

    # raw_bodyof: bodyOf call sites restricted to handle constructors (same statement,
    # +-4 lines for wrapped calls), the get() primitive, and append-free recursion.
    for i, line in enumerate(raw):
        if not iscode(line):
            continue
        if "bodyOf(" not in line or "fn bodyOf" in line:
            continue
        k = scope_of(i + 1)
        window = "".join(raw[max(0, i - 4):i + 1])
        ok = sname(k) in PURE_BODY_NAMES or "borrowBody" in window or "bodyRefOf" in window
        if not ok:
            failures.append(f"raw_bodyof CHECK! line@{i + 1} {sname(k)}: raw bodyOf use: {line.strip()[:90]}")

    # use_after_growth: no use of a bound table slice after a growth that touches its own
    # table. Two bind shapes: raw table slices, and Air views (airViewOf
    # snapshots the instructions slice; only .typeOf*/.instructions uses count -
    # .extraData / .getMainBody read through the live extra pointer).
    slicepat = re.compile(
        r"(?:const|var) (\w+)\s*(?::[^=]+)?=\s*"
        r"(?:self\.|walker\.sema\.|nested_walker\.sema\.|sema\.)"
        r"air_(instructions\.items\(\.(?:tag|data)\)|extra\.items)\s*;"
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
            table = m.group(2)
            binds.append((i, m.group(1), usetmpl, "e" if table == "extra.items" else "i"))
            continue
        m = viewpat.search(line)
        if m:
            binds.append((i, m.group(1), viewusetmpl, "i"))
    for i, name, tmpl, table_class in binds:
        k = scope_of(i + 1)
        if k not in impure:
            continue
        s, e = scopes[k][1], scopes[k][2]
        own = set(own_lines(k))
        growth_lines = []
        for j in sorted(own):
            if j <= i or not iscode(raw[j]):
                continue
            classes = line_growth(code[j])
            for callee in line_callees(code[j]):
                if callee in by_name and callee not in KEYWORDS:
                    classes |= grown.get(resolve(callee, k), set())
            if table_class in classes:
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
                f"use_after_growth CHECK! line@{i + 1} {sname(k)}: '{name}' used at {bad[0]} "
                f"after growth at {first_g} (read live per use)"
            )

    # slice_return: body borrows must not be handed back as slices.
    # carrier_slice: neither hidden behind a carrier type (alias or struct holding the slice),
    # which would slip past the spelled-out return type.
    def signature(k):
        s, e = scopes[k][1], scopes[k][2]
        out = []
        for j in range(s, min(e, s + 40)):
            out.append(code[j])
            if "{" in code[j] or ";" in code[j]:
                break
        text = "".join(out)
        return text[: text.index("{")] if "{" in text else text

    def collect_carriers():
        # A carrier must hold the slice in a FIELD (or be a plain alias): a struct
        # whose only slice spelling sits in a method signature is a handle, not a
        # carrier (BodyRef.get is exactly that).
        field_decl = re.compile(r"^\s*[A-Za-z_]\w*\s*:\s*.*" + BODY_SLICE_TXT.pattern)
        names = set()
        for i, line in enumerate(code):
            m = re.match(r"^\s*(?:pub )?const (\w+)\s*=\s*(.*)$", line)
            if not m:
                continue
            depth = 0
            opened = False
            text = []
            for j in range(i, len(code)):
                text.append(code[j])
                depth += code[j].count("{") - code[j].count("}")
                if "{" in code[j]:
                    opened = True
                if (opened and depth <= 0) or (not opened and ";" in code[j]):
                    break
                if j > i + 300:
                    break
            if re.match(r"\[\](?:const )?Air\.Inst\.Index\s*;", m.group(2)):
                names.add(m.group(1))
            elif any(field_decl.match(t) for t in text):
                names.add(m.group(1))
        return names

    carriers = collect_carriers()
    for k, (name, s, e) in enumerate(scopes):
        if name in RET_SLICE_OK:
            continue
        sig = signature(k)
        if RET_SLICE.search(sig):
            failures.append(
                f"slice_return CHECK! line@{s + 1} {name}: body borrow returned as a slice "
                f"(return a BodyRef handle)"
            )
            continue
        body_text = "".join(code[s:e])
        if not BORROW_SRC.search(body_text):
            continue
        for carrier in sorted(carriers):
            if re.search(r"\)\s*[^;{]*\b%s\b" % re.escape(carrier), sig):
                failures.append(
                    f"carrier_slice CHECK! line@{s + 1} {name}: body borrow returned inside "
                    f"'{carrier}' (return a BodyRef handle)"
                )
                break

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
