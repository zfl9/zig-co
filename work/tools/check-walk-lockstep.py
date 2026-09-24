#!/usr/bin/env python3
"""Lockstep check for the operand walk in z_lower.zig against upstream liveness.

The walk may only read the references the writer put where it looks. Which member
holds a tag's references, and which extra words are references, is upstream's own
statement: Air/Liveness.zig reads them to compute liveness, and Air.zig declares
the extra structs. This gate re-derives both sides from source - our visit() and
extra() switches on one side, analyzeInst() and the struct declarations on the
other - and requires them to agree. A tag the walk covers wrongly is the try_ptr
class of miss (silent in release builds); a tag neither side covers must be
listed explicitly, so a new upstream tag, or a tag drifting out of coverage,
fails loudly instead of joining the uncovered set quietly.

Checks are named for what they verify (rule numbers stay out: no new designations).

Three checks:
  member_agreement: for every tag our visit() reads through a Data member, the
      liveness reader must read the same member. The walk's memberOperands
      reflects over every Ref field of the member, so same member means same
      coverage; a different member means the wrong bytes (the try_ptr shape).
      Fork-owned z_* markers must stay unreachable in liveness (the invariant
      their arms rely on), and composite-operand arms (call tables, aggregates,
      assembly, shuffles) resolve through the extra table below.
  extra_agreement: every extra() arm decoding references must match the extra
      struct Air.zig declares: fixed structs pin their Ref offsets on both
      sides, trailing conventions (call args, aggregate elements, assembly
      references, shuffle operands) stay registered with their writer citation.
      An arm without a row, or a row without an arm, fails.
  skip_zero_ref: a skip arm must walk nothing and upstream must read nothing
      for the tag (no operands, no Ref extra). Tags the walk abstains on
      (its else) must be exactly the acknowledged set: deliberate declines
      plus upstream-empty stragglers. Anything else is a new tag or a drift.
"""

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
AIR_ZIG = ROOT / "work" / "zig-src" / "src" / "Air.zig"
Z_LOWER_ZIG = ROOT / "work" / "zig-src" / "src" / "z_lower.zig"
LIVENESS_ZIG = ROOT / "work" / "zig-src" / "src" / "Air/Liveness.zig"

# Pinned shape of the parsed sources: a changed upstream or a broken parse has to
# fail loudly instead of reporting a clean sweep over an empty set.
MIN_TAGS = 200
MIN_VISIT_TAGS = 200
MIN_LIVE_TAGS = 200
MIN_EXTRA_ROWS = 8

# Non-reference extra-struct field types: anything else in a pinned struct is a
# shape change and must be reviewed, not silently accepted.
KNOWN_SCALAR_TYPES = {"u32", "InternPool.Index", "Flags", "BranchHints"}

# Tags whose liveness arm is unreachable while the visit still covers them, with
# no live counterparty by construction (resolved before liveness ever runs).
VACUOUS_SKIP = {"inferred_alloc", "inferred_alloc_comptime"}

TOKEN_RE = re.compile(r"\.([a-zA-Z_][a-zA-Z_0-9]*)")
TAG_LINE_RE = re.compile(r"^ {8}(@\"[^\"]+\"|[a-zA-Z_][a-zA-Z_0-9]*)(?: = \d+)?,$")
MEMBER_READ_RE = re.compile(
    r"(?:instructions\.items\(\.data\)|\binst_datas?|\bair\.extra)"
    r"\[[^\]]+\]\.([a-z_][a-z_0-9]*)|\binst\.data\.([a-z_][a-z_0-9]*)"
)
HELPER_RE = re.compile(r"\b(analyzeInst[A-Za-z]+|unwrapShuffle[A-Za-z]*|unwrapSwitch)\(")
OPERANDS_RE = re.compile(r"analyze(?:FuncEnd|Operands)\([^;]*?\)", re.S)
NONE_TUPLE_RE = re.compile(r"\{\s*\.none,\s*\.none,\s*\.none\s*\}")
EXTRA_DATA_RE = re.compile(r"extraData\(Air\.([a-zA-Z_][a-zA-Z_0-9]*)|=>\s*Air\.([a-zA-Z_][a-zA-Z_0-9]*)")


def extra_structs(text):
    return [first or second for first, second in EXTRA_DATA_RE.findall(text)]

# Tags the walk deliberately abstains on (its else arm declines the function, the
# safe direction). switch_dispatch reads a real operand and stays declined by
# design; the rest read nothing upstream and are uncovered but harmless. A tag
# outside this set in the abstain partition is a new tag or a drift: fail.
ACK_ABSTAIN = {
    "switch_dispatch": "deliberate decline (reads br.operand; abstain note on the br arm in visit)",
    "wasm_memory_size": "upstream reads nothing; uncovered-safe",
    "work_group_id": "upstream reads nothing; uncovered-safe",
    "work_group_size": "upstream reads nothing; uncovered-safe",
    "work_item_id": "upstream reads nothing; uncovered-safe",
}

# Extra arms decoding references. Fixed structs pin their Ref offsets, parsed out
# of Air.zig on both sides; the call-args trailing convention stays registered
# with the writer citation that owns its shape. Location matters: "extra" rows
# must match an extra() arm, "visit" rows a visit() custom arm (their trailing
# tables are walked by hand there), "fork" rows fork-owned tags with no
# upstream counterparty (their liveness arm must stay unreachable).
EXTRA_TABLE = {
    "Bin": ({"slice", "slice_elem_ptr", "ptr_elem_ptr", "ptr_add", "ptr_sub",
              "add_with_overflow", "sub_with_overflow", "mul_with_overflow",
              "shl_with_overflow", "select", "mul_add", "vector_store_elem"},
            {0, 1}, None, "extra"),
    "VectorCmp": ({"cmp_vector", "cmp_vector_optimized"}, {0, 1}, None, "extra"),
    "StructField": ({"struct_field_ptr", "struct_field_val"}, {0}, None, "extra"),
    "UnionInit": ({"union_init"}, {1}, None, "extra"),
    "TryPtr": ({"try_ptr", "try_ptr_cold"}, {0}, None, "extra"),
    "FieldParentPtr": ({"field_parent_ptr"}, {0}, None, "extra"),
    "Cmpxchg": ({"cmpxchg_weak", "cmpxchg_strong"}, {0, 1, 2}, None, "extra"),
    "AtomicRmw": ({"atomic_rmw"}, {0}, None, "extra"),
    "Call": ({"call", "call_always_tail", "call_never_tail", "call_never_inline"},
             set(), "trailing Ref table: Air.Call documents one Ref per args_len", "extra"),
    "aggregate": ({"aggregate_init"}, set(), "trailing Ref table: liveness reads "
                  "items[payload..][0..len] as Refs, length from the aggregate type", "visit"),
    "assembly": ({"assembly"}, set(), "trailing Ref table: liveness reads outputs "
                 "then inputs as Refs at extra.end", "visit"),
    "shuffle": ({"shuffle_one", "shuffle_two"}, set(), "trailing mask plus operands: "
                "Air.unwrapShuffleOne/Two read the same words", "visit"),
    "fork": ({"z_resume", "z_cancel"}, set(), "fork-owned TyPlBin group; no upstream reader", "fork"),
}

# Tags whose liveness arm names no extra struct while our extra() skips them: the
# payload is not an extra record at all (a variable-name string), so there is no
# struct to pin - the citation is the registration itself.
EXTRA_SKIP_CITED = {
    "dbg_var_ptr": "payload is a variable-name string; the value rides the member",
    "dbg_var_val": "payload is a variable-name string; the value rides the member",
    "dbg_arg_inline": "payload is an inline-argument record; the value rides the member",
}


def norm_tag(token):
    return token[2:-1] if token.startswith('@"') else token


def strip_noise(line):
    # @"..." is always a tag identifier: unquote first so the string rule below
    # cannot eat it.
    line = re.sub(r'@"([^"]*)"', r"\1", line)
    line = re.sub(r'"(?:[^"\\]|\\.)*"', '""', line)
    line = re.sub(r"'(?:[^'\\]|\\.)*'", "''", line)
    return line.split("//")[0]


def brace_end(lines, start):
    depth = 0
    opened = False
    for i in range(start, len(lines)):
        code = strip_noise(lines[i])
        depth += code.count("{") - code.count("}")
        if depth > 0:
            opened = True
        if opened and depth == 0:
            return i
    sys.exit("FAIL: unbalanced block while parsing")


def switch_block(lines, fn_marker):
    start = next(i for i, line in enumerate(lines) if fn_marker in line)
    sw = next(i for i in range(start, len(lines)) if "switch" in strip_noise(lines[i]))
    lo = next(i for i in range(sw, len(lines)) if "{" in strip_noise(lines[i]))
    return lo, brace_end(lines, lo)


def parse_prongs(lines, lo, hi):
    """Return [(tags, arm_text, is_else)] with brace-matched arms.

    Only top-level prongs are collected: an arm whose remainder opens a block is
    consumed whole, so nested switches never leak their case labels into tags.
    """
    out = []
    pending = []
    i = lo + 1
    while i < hi:
        raw = lines[i]
        code = strip_noise(raw).strip()
        if not code:
            i += 1
            continue
        head_code = code
        if head_code.startswith("inline "):
            head_code = head_code[len("inline "):]
        if "=>" not in head_code:
            if head_code.startswith("."):
                pending.extend(norm_tag(t) for t in TOKEN_RE.findall(head_code))
            else:
                pending = []
            i += 1
            continue
        head, arm = code.split("=>", 1)
        head = head.strip()
        if head.startswith("inline "):
            head = head[len("inline "):]
        if head.startswith("."):
            pending.extend(norm_tag(t) for t in TOKEN_RE.findall(head))
        is_else = head == "else"
        arm = arm.strip()
        if arm.count("{") > arm.count("}"):
            end = brace_end(lines, i)
            arm_text = "\n".join(lines[i : end + 1])
            i = end + 1
        else:
            arm_text = raw.strip()
            i += 1
        out.append((list(pending), arm_text, is_else))
        pending = []
    return out


def members_read(text):
    out = []
    for first, second in MEMBER_READ_RE.findall(text):
        out.append(first or second)
    return out


def parse_tag_universe(text):
    lines = text.splitlines()
    start = next(i for i, line in enumerate(lines) if "pub const Tag = enum" in line)
    docs = {}
    pending = None
    for line in lines[start + 1 :]:
        if line.strip() == "};":
            break
        doc_match = re.search(r"Uses the `([a-z_0-9]+)` field", line)
        if doc_match:
            pending = doc_match.group(1)
            continue
        tag_match = TAG_LINE_RE.match(line)
        if tag_match:
            docs[norm_tag(tag_match.group(1))] = pending
            pending = None
    return docs


def parse_struct_fields(text, name):
    """Return [(field, type)] for the struct declaration, brace-matched."""
    match = re.search(r"pub const %s = (?:packed )?struct" % name, text)
    if match is None:
        sys.exit(f"FAIL: struct {name} not found in Air.zig")
    lines = text.splitlines()
    lineno = text[: match.start()].count("\n")
    hi = brace_end(lines, lineno)
    fields = []
    depth = 0
    for line in lines[lineno + 1 : hi]:
        code = strip_noise(line)
        depth += code.count("{") - code.count("}")
        if depth > 0:
            continue
        code = code.strip()
        field_match = re.match(r"([a-z_][a-z_0-9]*)\s*:\s*([^,=;]+)", code)
        if field_match:
            fields.append((field_match.group(1), field_match.group(2).strip()))
    return fields


def ref_offsets(fields):
    return {i for i, (field, typ) in enumerate(fields) if "Ref" in typ}


def helper_bodies(live_lines, air_text):
    """Map analyze/unwrap helper name to its brace-matched body text."""
    bodies = {}
    live_text = "\n".join(live_lines)
    for match in re.finditer(r"fn (analyzeInst[A-Za-z]+)\(", live_text):
        name = match.group(1)
        lineno = live_text[: match.start()].count("\n")
        bodies[name] = "\n".join(live_lines[lineno : brace_end(live_lines, lineno) + 1])
    air_lines = air_text.splitlines()
    for match in re.finditer(r"fn (unwrapShuffle[A-Za-z]*|unwrapSwitch)\(", air_text):
        name = match.group(1)
        lineno = air_text[: match.start()].count("\n")
        bodies[name] = "\n".join(air_lines[lineno : brace_end(air_lines, lineno) + 1])
    return bodies


def live_tag_info(arm_text, helpers):
    """Return (member, operands_empty, unreachable, extra_structs)."""
    # Single-line unreachable only: a brace arm may contain a nested switch with
    # its own else-unreachable (the block/dbg_inline_block comptime dispatch).
    if "\n" not in arm_text and re.search(r"=>\s*unreachable", arm_text):
        return None, True, True, []
    reads = members_read(arm_text)
    member = reads[0] if reads else None
    helper_names = HELPER_RE.findall(arm_text)
    if helper_names:
        name = helper_names[0]
        body = helpers.get(name)
        if body is None:
            return f"UNRESOLVED:{name}", False, False, []
        if name == "analyzeInstCondBr":
            arg = re.search(r"analyzeInstCondBr\(a,\s*pass,\s*data,\s*inst,\s*(\.[a-z_@\"]+)", arm_text)
            kind = arg.group(1) if arg else ""
            struct = {"try_ptr": "TryPtr"}.get(kind.strip().lstrip("."), "Try") if "try" in kind else "CondBr"
            member = "ty_pl" if "try_ptr" in kind else "pl_op"
            return member, False, False, [struct]
        sub_reads = members_read(body)
        member = sub_reads[0] if sub_reads else member
        sub_calls = OPERANDS_RE.findall(body)
        empty = all(NONE_TUPLE_RE.search(call) for call in sub_calls) if sub_calls else True
        structs = extra_structs(arm_text) + extra_structs(body)
        seen = set()
        structs = [s for s in structs if not (s in seen or seen.add(s))]
        return member, empty, False, structs
    calls = OPERANDS_RE.findall(arm_text)
    empty = all(NONE_TUPLE_RE.search(call) for call in calls) if calls else True
    structs = extra_structs(arm_text)
    return member, empty, False, structs


def main():
    parser_paths = sys.argv[1:]
    lower_path = Path(parser_paths[0]) if len(parser_paths) > 0 else Z_LOWER_ZIG
    air_path = Path(parser_paths[1]) if len(parser_paths) > 1 else AIR_ZIG
    live_path = Path(parser_paths[2]) if len(parser_paths) > 2 else LIVENESS_ZIG
    lower_text = lower_path.read_text()
    air_text = air_path.read_text()
    lower_lines = lower_text.splitlines()
    live_lines = live_path.read_text().splitlines()

    problems = []

    docs = parse_tag_universe(air_text)
    universe = set(docs)
    if len(universe) < MIN_TAGS:
        sys.exit(f"FAIL: parsed {len(universe)} tags, expected at least {MIN_TAGS}")

    helpers = helper_bodies(live_lines, air_text)

    vlo, vhi = switch_block(lower_lines, "fn visit(walker: *Self")
    visit_prongs = parse_prongs(lower_lines, vlo, vhi)
    elo, ehi = switch_block(lower_lines, "fn extra(walker: *Self")
    extra_prongs = parse_prongs(lower_lines, elo, ehi)
    alo, ahi = switch_block(live_lines, "fn analyzeInst(")
    live_prongs = parse_prongs(live_lines, alo, ahi)

    # Our visit() coverage per tag.
    visit = {}
    for tags, arm, is_else in visit_prongs:
        if is_else:
            continue
        member = None
        member_match = re.search(r"memberOperands\(&\w+\[@intFromEnum\(idx\)\]\.([a-z_][a-z_0-9]*)", arm)
        if member_match:
            member = member_match.group(1)
        payload_member = None
        payload_match = re.search(r"datas\[@intFromEnum\(idx\)\]\.([a-z_][a-z_0-9]*)\.payload", arm)
        if payload_match:
            payload_member = payload_match.group(1)
        datas_reads = set(re.findall(r"datas\[@intFromEnum\(idx\)\]\.([a-z_][a-z_0-9]*)", arm))
        skip = "walker." not in arm and re.search(r"\.ok\s*=\s*true,\s*\.found\s*=\s*false", arm) is not None
        for tag in tags:
            visit.setdefault(tag, {"member": member, "payload": payload_member,
                                   "datas": datas_reads, "skip": skip, "arm": arm})
    if len(visit) < MIN_VISIT_TAGS:
        sys.exit(f"FAIL: visit covers {len(visit)} tags, expected at least {MIN_VISIT_TAGS}")

    # Upstream liveness coverage per tag.
    live = {}
    for tags, arm, is_else in live_prongs:
        if is_else:
            continue
        info = live_tag_info(arm, helpers)
        for tag in tags:
            live.setdefault(tag, info)
    if len(live) < MIN_LIVE_TAGS:
        sys.exit(f"FAIL: liveness covers {len(live)} tags, expected at least {MIN_LIVE_TAGS}")

    fork_owned = {tag for tag in visit if tag.startswith("z_")}

    # member_agreement: every member our visit reads must be the member liveness
    # reads; fork-owned markers must stay unreachable upstream. Member identity is
    # sufficient (no per-field table): memberOperands reflects over every Ref
    # field of the member, so it covers a superset of whatever liveness reads
    # from the same member; the only known over-read is type slots (ty_*), which
    # decode to null through the toIndex guard.
    for tag, cov in sorted(visit.items()):
        live_member, _, live_unreach, _ = live.get(tag, (None, False, False, []))
        if tag in fork_owned:
            if not live_unreach:
                problems.append(f"{tag}: fork-owned marker must stay unreachable in liveness")
            continue
        if live_unreach:
            if tag not in VACUOUS_SKIP:
                problems.append(f"{tag}: visit covers a tag liveness calls unreachable")
            continue
        read_members = set()
        if cov["member"]:
            read_members.add(cov["member"])
        if cov["payload"]:
            read_members.add(cov["payload"])
        read_members |= cov["datas"]
        if not read_members:
            if not cov["skip"]:
                problems.append(f"{tag}: visit arm reads no member and is not a skip")
            continue
        if live_member is None or live_member.startswith("UNRESOLVED"):
            problems.append(f"{tag}: liveness member {live_member}")
            continue
        for read in read_members:
            if read != live_member:
                problems.append(f"{tag}: visit reads {read}, liveness reads {live_member}")

    # extra_agreement: fixed structs pin Ref offsets on both sides; trailing
    # conventions stay registered; rows and arms match in both directions.
    extra_arms = {}
    for tags, arm, is_else in extra_prongs:
        if is_else:
            if "ok = false" not in arm:
                problems.append("extra else arm must conservatively abstain")
            continue
        offsets = {int(n or 0) for n in re.findall(r"items\[payload(?:\s*\+\s*(\d+))?\]", arm)}
        if "bin_pair(" in arm:
            offsets |= {0, 1}
        skip = "walker." not in arm and re.search(r"\.ok\s*=\s*true,\s*\.found\s*=\s*false", arm) is not None
        for tag in tags:
            extra_arms.setdefault(tag, {"offsets": offsets, "skip": skip, "arm": arm})
    row_tags = {}
    for struct, (tags, offsets, trailing, where) in EXTRA_TABLE.items():
        if where == "extra" and trailing is None:
            fields = parse_struct_fields(air_text, struct)
            got = ref_offsets(fields)
            if got != offsets:
                problems.append(f"{struct}: Air.zig Ref offsets {sorted(got)}, table says {sorted(offsets)}")
            scalars = {typ for _, typ in fields if "Ref" not in typ}
            unknown = scalars - KNOWN_SCALAR_TYPES
            if unknown:
                problems.append(f"{struct}: unreviewed non-Ref field types {sorted(unknown)}")
        elif trailing is None:
            problems.append(f"{struct}: registered row without a citation")
        for tag in tags:
            if tag in row_tags:
                problems.append(f"{tag}: claimed by two extra rows")
            row_tags[tag] = (struct, offsets, trailing, where)
    for tag, (struct, offsets, trailing, where) in sorted(row_tags.items()):
        if where == "fork":
            _, _, live_unreach, _ = live.get(tag, (None, False, False, []))
            if not live_unreach:
                problems.append(f"{tag}: fork row but liveness reaches it")
            arm = extra_arms.get(tag)
            if arm is None or arm["skip"]:
                problems.append(f"{tag}: fork row without a decoding extra arm")
            continue
        if where == "visit":
            cov = visit.get(tag)
            if cov is None or "walker.slot" not in cov["arm"]:
                problems.append(f"{tag}: {struct} row without a decoding visit arm")
            continue
        arm = extra_arms.get(tag)
        if arm is None:
            problems.append(f"{tag}: extra row {struct} has no arm in extra()")
            continue
        if arm["skip"]:
            problems.append(f"{tag}: extra row {struct} but the arm skips")
            continue
        if trailing is None and arm["offsets"] != offsets:
            problems.append(f"{tag}: extra arm walks {sorted(arm['offsets'])}, "
                            f"{struct} pins {sorted(offsets)}")
    for tag, arm in sorted(extra_arms.items()):
        if tag not in row_tags and not arm["skip"]:
            problems.append(f"{tag}: extra arm decodes references without a table row")
    if len(row_tags) < MIN_EXTRA_ROWS:
        sys.exit(f"FAIL: extra table covers {len(row_tags)} tags, expected at least {MIN_EXTRA_ROWS}")

    # skip_zero_ref: skip arms walk nothing and upstream reads nothing; abstains
    # are exactly the acknowledged set.
    for tag, cov in sorted(visit.items()):
        if not cov["skip"]:
            continue
        live_member, live_empty, live_unreach, live_structs = live.get(tag, (None, False, False, []))
        if live_unreach:
            continue
        if not live_empty:
            problems.append(f"{tag}: visit skips but liveness reads operands")
        for struct in live_structs:
            if ref_offsets(parse_struct_fields(air_text, struct)):
                problems.append(f"{tag}: visit skips but liveness extra {struct} holds Refs")
    for tag, arm in sorted(extra_arms.items()):
        if not arm["skip"]:
            continue
        live_member, live_empty, live_unreach, live_structs = live.get(tag, (None, False, False, []))
        if live_unreach:
            problems.append(f"{tag}: extra skips but liveness is unreachable (stale row?)")
            continue
        struct_hit = False
        for struct in live_structs:
            struct_hit = True
            if ref_offsets(parse_struct_fields(air_text, struct)):
                problems.append(f"{tag}: extra skips but liveness extra {struct} holds Refs")
        if not struct_hit and tag not in EXTRA_SKIP_CITED:
            problems.append(f"{tag}: extra skips with no struct evidence and no cited reason")
    abstain = sorted(universe - set(visit))
    for tag in abstain:
        if tag not in ACK_ABSTAIN:
            problems.append(f"{tag}: walk abstains without an acknowledged reason")
    for tag in ACK_ABSTAIN:
        if tag in visit:
            problems.append(f"{tag}: acknowledged abstain is now covered (retire the row)")

    if problems:
        print("FAIL: operand walk out of lockstep with liveness:")
        for problem in problems:
            print(f"  {problem}")
        sys.exit(1)
    print(
        f"walk lockstep OK: tags={len(universe)} visit={len(visit)} live={len(live)} "
        f"extra_rows={len(row_tags)} abstain={len(abstain)}"
    )


if __name__ == "__main__":
    main()
