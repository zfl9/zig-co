#!/usr/bin/env python3
"""Lockstep check for the operand walk in z_lower.zig against upstream liveness.

The walk may only read the references the writer put where it looks. Which member
holds a tag's references, and which extra words are references, is upstream's own
statement: Air/Liveness.zig reads them to compute liveness, and Air.zig declares
the extra structs. This gate re-derives both sides from source - our visit() and
extra() switches on one side, analyzeInst() and the struct declarations on the
other - and requires them to agree. Every read goes through the source index's
expression facts (member reads, extra-table reads, calls, struct literals) scoped
to a switch arm's own span, so a comment that looks like code is prose and a row
that is not shaped like a row is not read as one. A tag the walk covers wrongly is the try_ptr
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
      for the tag (no operands, no Ref extra). A skip arm is one that calls no
      walker method and returns the constant result that says so; the else arm
      is one that returns the constant that says it declined. Tags the walk
      abstains on (its else) must be exactly the acknowledged set: deliberate
      declines plus upstream-empty stragglers. Anything else is a new tag or a
      drift.
"""

import sys
from pathlib import Path

from zig_source_ast_client import SourceAstError, load_files

from air_source_facts import air_struct_fields, air_tag_docs
from source_expr_facts import Expressions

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

# The receiver every visit arm indexes, and the member a payload read hangs off.
VISIT_RECEIVER = "datas[@intFromEnum(idx)]"
# Receivers upstream's liveness reader indexes a Data member through, in the spellings its
# arms use. A member read is only comparable when both sides read the same receiver.
LIVE_RECEIVERS = ("instructions.items(.data)", "inst_datas", "inst_data", "inst.data")
# The walker methods a covering arm calls. A skip arm calls none of them.
WALKER_METHODS = ("memberOperands", "extra", "slot", "visitStationArgs", "writableRef", "writableExtra")
# Upstream helpers whose body the arm's meaning depends on: an arm that calls one of these
# reads whatever the helper reads, so the gate follows the call into the helper body.
HELPER_PREFIXES = ("analyzeInst", "unwrapShuffle", "unwrapSwitch")
# The operand queries whose all-none triple means the arm reads no operand.
OPERAND_CALLS = ("analyzeOperands", "analyzeFuncEnd")
NONE_TRIPLE = ".{.none,.none,.none}"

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
    token = token.strip()
    if token.startswith("."):
        token = token[1:]
    return token[2:-1] if token.startswith('@"') else token


def indexed_prongs(source, function_name):
    """Return [(tags, target span, is_else)] from an AST-bounded switch."""
    functions = [function for function in source.record["functions"]
                 if function["name"] == function_name]
    if len(functions) != 1:
        sys.exit(f"FAIL: expected one {function_name} function, found {len(functions)}")

    function_id = functions[0]["id"]
    switches = [switch for switch in source.record["switches"] if switch["function"] == function_id]
    if not switches:
        sys.exit(f"FAIL: {function_name} has no indexed switch")

    def label_count(switch):
        return sum(len(case["labels"]) for case in switch["cases"])

    selected = max(switches, key=label_count)
    return [
        ([norm_tag(label) for label in case["labels"]], case["target_span"], not case["labels"])
        for case in selected["cases"]
    ]


class SourceFile:
    """One parsed source file: its text, its declaration record and its expression facts."""

    def __init__(self, path, record):
        self.path = path
        self.text = Path(path).read_text()
        self.record = record
        self.expr = Expressions(record, self.text)
        self.case_targets = [
            (case["target_span"], self.expr.text(case["target_span"]))
            for switch in record["switches"]
            for case in switch["cases"]
        ]

    def slice_text(self, span):
        """Return the exact text of a span, whitespace and all."""
        return self.text[span["start"]:span["end"]]

    def struct_names(self, span):
        """Return the Air extra structs named inside a span, as struct names.

        Two shapes name one: a call that passes it (`extraData(Air.Bin, payload)`) and a
        switch prong that returns it (`=> Air.Try`). Both come from the index, so a comment
        mentioning a struct is not a mention of one.
        """
        names = []
        for fact in self.expr.calls_named(span, "extraData"):
            arguments = self.expr.parts(fact)
            if arguments and arguments[0].startswith("Air."):
                names.append(arguments[0][len("Air."):])
        for target, text in self.case_targets:
            inside = span["start"] <= target["start"] and target["end"] <= span["end"]
            if inside and text.startswith("Air."):
                names.append(text[len("Air."):])
        return list(dict.fromkeys(names))


def members_read(expressions, span):
    """Return the Data member names read inside one span, in source order.

    A member read counts only when it hangs off one of the receivers upstream indexes a Data
    union through, so a `.name` on anything else (a field of an extra record, a method on a
    view) is not mistaken for the member the two sides have to agree on.
    """
    names = []
    for fact in expressions.of_kind(span, "member"):
        receiver = expressions.text(fact["base"]).split("[", 1)[0]
        if receiver in LIVE_RECEIVERS:
            names.append(expressions.text(fact["name"]))
    return names


def calls_walker(expressions, span):
    """Return whether the span calls one of the walker's own methods."""
    return any(expressions.calls_named(span, method) for method in WALKER_METHODS)


def declares_result(expressions, span, ok_value, found_value=None):
    """Return whether the span builds a result literal with these two designator values.

    A covering arm returns the walker's result directly; a skip arm returns the constant
    that says it walked nothing, and the abstain arm the one that says the walk declined.
    The designators and their values come from the literal itself, so a comment describing
    such an arm cannot pass for one. `found_value` defaults to the opposite of `ok_value`,
    which is what the skip arms build; the abstain arm passes `found_value="false"`.
    """
    other = found_value if found_value is not None else (
        "false" if ok_value == "true" else "true"
    )
    for fact in expressions.of_kind(span, "struct_literal"):
        designators = dict(zip(expressions.names(fact["parts"]),
                               [expressions.text(value) for value in fact["values"]]))
        if designators == {"ok": ok_value, "found": other}:
            return True
    return False


def helper_call(source, span, helpers):
    """Return (name, call fact) for the first helper call in a span, or (None, None).

    A call to a helper the map does not carry comes back named UNRESOLVED, so a new upstream
    helper fails the gate instead of quietly reading as an arm with no helper.
    """
    for fact in source.expr.of_kind(span, "call"):
        name = source.expr.text(fact["name"])
        if name in helpers:
            return name, fact
        if name.startswith(HELPER_PREFIXES):
            return f"UNRESOLVED:{name}", fact
    return None, None


def operands_empty(source, span):
    """Return whether every operand query in a span asks for nothing.

    `analyzeOperands` and `analyzeFuncEnd` return a triple; the arm reads no operand when
    every one of them asks for the all-none triple.
    """
    calls = [fact for name in OPERAND_CALLS for fact in source.expr.calls_named(span, name)]
    if not calls:
        return True
    for fact in calls:
        arguments = [argument.removesuffix(",") for argument in source.expr.parts(fact)]
        if NONE_TRIPLE not in arguments:
            return False
    return True


def extra_offsets(source, span):
    """Return the extra-table offsets one extra() arm decodes, and any read it does not pin.

    A pinned read is `items[payload]` or `items[payload + n]`: one word of the record, at a
    fixed place. A read rooted at `payload` with a loop variable in the chain belongs to a
    trailing convention, which the table registers with its writer citation instead, so it
    comes back unpinned for the row to judge.
    """
    offsets = set()
    unpinned = []
    for fact in source.expr.indexes_on(span, "items"):
        if fact["is_slice"]:
            continue
        operands = source.expr.parts(fact)
        if not operands or operands[0] != "payload":
            continue
        if len(operands) == 1:
            offsets.add(0)
        elif len(operands) == 2 and operands[1].isdigit():
            offsets.add(int(operands[1]))
        else:
            unpinned.append(" + ".join(operands))
    return offsets, unpinned


def ref_offsets(fields):
    return {i for i, (field, typ) in enumerate(fields) if "Ref" in typ}


def helper_bodies(sources):
    """Map each upstream helper name to the file and span of its body."""
    bodies = {}
    for source in sources:
        for function in source.record["functions"]:
            name = function["name"]
            is_liveness_helper = name.startswith("analyzeInst") and name != "analyzeInst"
            is_air_helper = name.startswith("unwrapShuffle") or name == "unwrapSwitch"
            if not is_liveness_helper and not is_air_helper:
                continue
            if name in bodies:
                sys.exit(f"FAIL: duplicate helper body for {name}")
            bodies[name] = (source, function["body_span"])
    return bodies


def live_tag_info(source, span, helpers):
    """Return (member, operands_empty, unreachable, extra_structs) for one liveness arm.

    The arm is read through the same facts every other reader uses: a member read off a
    Data receiver, a helper call to follow, an operand query to judge, and the extra structs
    the arm or its helper names. The one textual test left is the exact-equality check for
    `unreachable`, which no pattern can be fooled by and which a brace arm (with a nested
    switch of its own) must not match.
    """
    if source.slice_text(span).strip() == "unreachable":
        return None, True, True, []

    reads = members_read(source.expr, span)
    member = reads[0] if reads else None
    structs = source.struct_names(span)

    name, call = helper_call(source, span, helpers)
    if name is None:
        return member, operands_empty(source, span), False, structs
    if name.startswith("UNRESOLVED:"):
        return name, False, False, []

    if name == "analyzeInstCondBr":
        # The kind argument says which record this instruction carries: a try_ptr has a
        # TryPtr record on a ty_pl member, a try a Try record on a pl_op one, and a plain
        # cond_br a CondBr record on pl_op.
        kinds = [argument for argument in source.expr.parts(call) if argument.startswith(".")]
        if any(kind.endswith("try_ptr") for kind in kinds):
            return "ty_pl", False, False, ["TryPtr"]
        if any("try" in kind for kind in kinds):
            return "pl_op", False, False, ["Try"]
        return "pl_op", False, False, ["CondBr"]

    helper_source, helper_span = helpers[name]
    sub_reads = members_read(helper_source.expr, helper_span)
    member = sub_reads[0] if sub_reads else member
    empty = operands_empty(helper_source, helper_span)
    named = structs + helper_source.struct_names(helper_span)
    return member, empty, False, list(dict.fromkeys(named))


def main():
    parser_paths = sys.argv[1:]
    lower_path = Path(parser_paths[0]) if len(parser_paths) > 0 else Z_LOWER_ZIG
    air_path = Path(parser_paths[1]) if len(parser_paths) > 1 else AIR_ZIG
    live_path = Path(parser_paths[2]) if len(parser_paths) > 2 else LIVENESS_ZIG
    try:
        records = load_files([lower_path, air_path, live_path])
        docs = air_tag_docs(records[str(air_path)])
    except SourceAstError as error:
        sys.exit(f"FAIL: {error}")
    lower_file = SourceFile(lower_path, records[str(lower_path)])
    air_file = SourceFile(air_path, records[str(air_path)])
    live_file = SourceFile(live_path, records[str(live_path)])

    problems = []

    universe = set(docs)
    if len(universe) < MIN_TAGS:
        sys.exit(f"FAIL: parsed {len(universe)} tags, expected at least {MIN_TAGS}")

    helpers = helper_bodies([live_file, air_file])

    visit_prongs = indexed_prongs(lower_file, "visit")
    extra_prongs = indexed_prongs(lower_file, "extra")
    live_prongs = indexed_prongs(live_file, "analyzeInst")

    # Our visit() coverage per tag.
    visit = {}
    for tags, span, is_else in visit_prongs:
        if is_else:
            continue
        direct = lower_file.expr.members_on(span, VISIT_RECEIVER)
        names = lower_file.expr.names([read["name"] for read in direct])
        member = names[0] if names else None
        # A payload read is `datas[...].<member>.payload`: the designator of the member read
        # that another member read hangs off.
        payload_reads = {
            lower_file.expr.text(fact["base"])
            for fact in lower_file.expr.of_kind(span, "member")
            if lower_file.expr.text(fact["name"]) == "payload"
            and lower_file.expr.text(fact["base"]).startswith("datas[")
        }
        payload_member = next(
            (name for fact, name in zip(direct, names)
             if lower_file.expr.text(fact["span"]) in payload_reads),
            None,
        )
        datas_reads = set(names)
        skip = not calls_walker(lower_file.expr, span) and declares_result(lower_file.expr, span, "true")
        for tag in tags:
            visit.setdefault(tag, {"member": member, "payload": payload_member,
                                   "datas": datas_reads, "skip": skip, "span": span})
    if len(visit) < MIN_VISIT_TAGS:
        sys.exit(f"FAIL: visit covers {len(visit)} tags, expected at least {MIN_VISIT_TAGS}")

    # Upstream liveness coverage per tag.
    live = {}
    for tags, span, is_else in live_prongs:
        if is_else:
            continue
        info = live_tag_info(live_file, span, helpers)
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
    for tags, span, is_else in extra_prongs:
        if is_else:
            if not declares_result(lower_file.expr, span, "false", found_value="false"):
                problems.append("extra else arm must conservatively abstain")
            continue
        offsets, unpinned = extra_offsets(lower_file, span)
        if lower_file.expr.calls_named(span, "bin_pair"):
            offsets |= {0, 1}
        skip = not calls_walker(lower_file.expr, span) and declares_result(lower_file.expr, span, "true")
        for tag in tags:
            extra_arms.setdefault(tag, {"offsets": offsets, "unpinned": unpinned,
                                        "skip": skip, "span": span})
    row_tags = {}
    for struct, (tags, offsets, trailing, where) in EXTRA_TABLE.items():
        if where == "extra" and trailing is None:
            fields = air_struct_fields(air_file.record, struct)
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
            if cov is None or not lower_file.expr.calls_named(cov["span"], "slot"):
                problems.append(f"{tag}: {struct} row without a decoding visit arm")
            continue
        arm = extra_arms.get(tag)
        if arm is None:
            problems.append(f"{tag}: extra row {struct} has no arm in extra()")
            continue
        if arm["skip"]:
            problems.append(f"{tag}: extra row {struct} but the arm skips")
            continue
        if trailing is None:
            if arm["offsets"] != offsets:
                problems.append(f"{tag}: extra arm walks {sorted(arm['offsets'])}, "
                                f"{struct} pins {sorted(offsets)}")
            for read in arm["unpinned"]:
                problems.append(f"{tag}: extra arm reads items[{read}], which no pinned "
                                f"offset of {struct} describes")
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
            if ref_offsets(air_struct_fields(air_file.record, struct)):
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
            if ref_offsets(air_struct_fields(air_file.record, struct)):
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
