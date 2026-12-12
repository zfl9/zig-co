#!/usr/bin/env python3
"""Lockstep check for the operand walk in z_lowering.zig against upstream liveness.

The walk may only read the references the writer put where it looks. Which member
holds a tag's references, and which extra words are references, is upstream's own
statement: Air/Liveness.zig reads them to compute liveness, and Air.zig declares
the extra structs. This gate re-derives both sides from source - our
`visitDataHalf`/`visitExtraHalf` form arms on one side, analyzeInst() and the
struct declarations on the other - and requires them to agree. Every read goes
through the source index's expression facts (member reads, extra-table reads, calls, struct literals) scoped
to a switch arm's own span, so a comment that looks like code is prose and a row
that is not shaped like a row is not read as one. A tag the walk covers wrongly is the try_ptr
class of miss (silent in release builds); a tag neither side covers must be
listed explicitly, so a new upstream tag, or a tag drifting out of coverage,
fails loudly instead of joining the uncovered set quietly.

Checks are named for what they verify (rule numbers stay out: no new designations).

Six checks:
  member_agreement: for every tag, the `DataForm` the schema assigns is the `Data` member
      liveness reads, and the walk reflects exactly the forms whose members are operand
      slots. The walk keys on the form, so the form is the only statement of which member a
      tag activates; a form the walk skips against an operand liveness reads is the try_ptr
      class of miss (silent in release builds). A tag whose liveness arm reads no member is
      allowed only when its writer leaves the operand slot `.none`, which the gate reads out of
      `Sema.zig`: the walk then over-reads a vacant slot, and an over-read only keeps a value
      live longer.
  extra_agreement: every arm of the walk's payload-form switch matches the extra struct Air.zig
      declares: a fixed form pins its Ref offsets on both sides, and an arm that walks one
      through visitFixedRefs is read as that record's leading Ref fields, so naming a different
      record is a mismatch. A record whose Ref fields are not all leading (Air.UnionInit
      interleaves a scalar) cannot be handed to that helper, so its arm must spell the offsets
      and name no record. A form without a row, or a row without an arm, fails.
  schema_payload_agreement: every fixed extra record, trailing Ref/mask window, simple
      body-index window and composite switch payload has a schema payload row naming the same
      form for that tag's Data member; a record or window with no schema row is a missing
      consumer view, and a row left on `.data` is a missing window rather than a neutral
      default. The expected form comes from the walk's form arms and the gate's trailing/body/
      switch rows; body rows are checked against `childBodies`' arms and composite forms against
      the `InstView.payload` decoder. Fixed-record forms are also checked against the record
      liveness names for the same tag, the reader that would decode the wrong words.
  trailing_agreement: the trailing conventions (call args, spawn init arguments,
      aggregate elements, assembly references, shuffle operands) are pinned as the operand chains
      each side reads: the walk's form arm, every upstream reader of the same record, the count
      word and length call each side takes its length from, and the relation between them (the
      word a table starts past, the order two windows appear in, the operands both sides must
      name). A row without a pin, or a pin without a row, is a convention nobody checked.
  body_tag_agreement: the tags that own a *container* child body have to be the same
      set on three sides: the extra records Air.zig declares a body length for (upstream
      derived, read through the liveness arms and the helpers they call), the emitter's
      container tag list, and `TagSets.body_container`. The producer walk's host set is
      `TagSets.body_host`, which is the container set plus the join-less `z_call` cleanup
      host; `walkBody` registers exactly that set, and the difference from the container set
      is pinned to `z_call`. The cancel cleanup itself is pinned separately: the tree tables
      a `.cleanup_body` from the site's payload in `walkBody`, and `emitZCall` splices it
      after the cancel guard.
  skip_zero_ref: a skipped form walks nothing and upstream must read nothing for the tags
      carrying it. A skipped form is one whose arm calls no walker method and returns the
      constant result that says so. No tag is refused: every `Air.Inst.Tag` has a schema form,
      so the walk has no tag directory, and the `visit` entry is pinned to decode through both
      form tables instead.
"""

import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "source-ast"))

import lowering_sources  # noqa: E402 (sibling helper, located by its own marker)
from repo import REPO_ROOT  # noqa: E402 (sibling helper, located by its own marker)

from zig_source_ast_client import SourceAstError, SourceText, fields_for_container, load_files  # noqa: E402

from air_facts import air_struct_fields, air_tag_docs  # noqa: E402
from expression_facts import Expressions  # noqa: E402

ROOT = REPO_ROOT
AIR_ZIG = ROOT / "src" / "Air.zig"
Z_LOWER_ZIG = ROOT / "src" / "z_lowering.zig"
LIVENESS_ZIG = ROOT / "src" / "Air/Liveness.zig"
SEMA_ZIG = ROOT / "src" / "Sema.zig"

# Pinned shape of the parsed sources: a changed upstream or a broken parse has to
# fail loudly instead of reporting a clean sweep over an empty set.
MIN_TAGS = 200
MIN_LIVE_TAGS = 200
MIN_EXTRA_FORMS = 21
MIN_BODY_TAGS = 8

# Non-reference extra-struct field types: anything else in a pinned struct is a
# shape change and must be reviewed, not silently accepted.
KNOWN_SCALAR_TYPES = {"u32", "InternPool.Index", "Flags", "BranchHints"}

# Tags whose liveness arm is unreachable while the visit still covers them, with
# no live counterparty by construction (resolved before liveness ever runs).
VACUOUS_SKIP = {"inferred_alloc", "inferred_alloc_comptime"}

# The function whose arms state which operand slots a Data member holds, and the local those
# arms index (`&data.<member>`). The walk reaches the member through the form the schema names,
# so the arm's own member read is what this gate compares with liveness.
WALK_DATA_FUNCTION = "visitDataHalf"
DATA_RECEIVER = "data"
# The function that decodes the extra half, one arm per payload form, and the switch in `visit`
# that refuses the unmodeled tags before either form decode runs.
WALK_EXTRA_FUNCTION = "visitExtraHalf"
WALK_REFUSAL_FUNCTION = "visit"
# Receivers upstream's liveness reader indexes a Data member through, in the spellings its
# arms use. A member read is only comparable when both sides read the same receiver.
LIVE_RECEIVERS = ("instructions.items(.data)", "inst_datas", "inst_data", "inst.data")
# The one helper that turns a pinned `(start, count)` pair into reads. Its body is what actually
# indexes the extra table for every ref window, so the gate pins it as well: a row would otherwise keep
# its pin while the visits read the wrong words.
REF_VISIT_HELPER = "visitRefs"
# The helper that walks a fixed extra record's operands: the arm names the `Air` struct, and both
# the window and the walked count come from that declaration. The gate derives the same prefix, so
# an arm that names the wrong record shows up as an offset mismatch against the row.
FIXED_RECORD_HELPER = "visitFixedRefs"
# The walker methods a covering arm calls. A skip arm calls none of them.
WALKER_METHODS = ("visitMemberOperands", "visitOperand", REF_VISIT_HELPER,
                  FIXED_RECORD_HELPER, "visitCallArgs", "writableRef", "writableExtra")
# Upstream helpers whose body the arm's meaning depends on: an arm that calls one of these
# reads whatever the helper reads, so the gate follows the call into the helper body.
HELPER_PREFIXES = ("analyzeInst", "unwrapShuffle", "unwrapSwitch")
# The operand queries whose all-none triple means the arm reads no operand.
OPERAND_CALLS = ("analyzeOperands", "analyzeFuncEnd")
NONE_TRIPLE = ".{.none,.none,.none}"

# Tags whose liveness arm reads no Data member at all, with the Sema function that emits them.
# The writer leaves the `pl_op` operand slot `.none` (the payload word carries the index or
# dimension), so the walk reflecting that member reads a vacant slot: the gate requires the
# writer's `.none` instead of a citation, because only the writer says the slot is empty. An
# over-read like this keeps a value live longer, which is the safe direction; the dangerous one
# (the walk skipping a slot liveness reads) is what `member_agreement` catches.
LIVENESS_SILENT = {
    "wasm_memory_size": "zirWasmMemorySize",
    "work_item_id": "zirWorkItem",
    "work_group_size": "zirWorkItem",
    "work_group_id": "zirWorkItem",
}

# The extra half, per payload form: the record the arm must name (None for a window-only
# convention), the Ref offsets Air.zig declares for that record, and the trailing convention
# (None for a fixed record). The offsets are this gate's own claim about the declaration and are
# checked against Air.zig, while the arm proves its window from the same declaration through
# visitFixedRefs, so a row that lies is caught on both sides.
EXTRA_TABLE = {
    "bin": ({"ty_pl_bin", "pl_op_bin", "vector_store_elem_bin"}, "Bin", {0, 1}, None),
    "vector_cmp": ({"ty_pl_vector_cmp"}, "VectorCmp", {0, 1}, None),
    "struct_field": ({"ty_pl_struct_field"}, "StructField", {0}, None),
    "union_init": ({"ty_pl_union_init"}, "UnionInit", {1}, None),
    "try_ptr": ({"ty_pl_try_ptr"}, "TryPtr", {0}, None),
    "field_parent_ptr": ({"ty_pl_field_parent_ptr"}, "FieldParentPtr", {0}, None),
    "cmpxchg": ({"ty_pl_cmpxchg"}, "Cmpxchg", {0, 1, 2}, None),
    "atomic_rmw": ({"pl_op_atomic_rmw"}, "AtomicRmw", {0}, None),
    "call": ({"pl_op_call_args"}, "Call", set(),
             "trailing Ref table: Air.Call documents one Ref per args_len"),
    "z_spawn": ({"ty_pl_z_spawn"}, "ZSpawn", {0, 1, 2, 3, 4}, "trailing Ref table: Air.ZSpawn "
                "declares init_args_len after its five Refs, and the front end writes the init "
                "arguments as Refs after the record"),
    "aggregate": ({"ty_pl_aggregate"}, None, set(), "trailing Ref table: liveness reads "
                  "items[payload..][0..len] as Refs, length from the aggregate type"),
    "assembly": ({"ty_pl_asm"}, None, set(), "trailing Ref table: liveness reads outputs "
                 "then inputs as Refs at extra.end"),
    "shuffle": ({"ty_pl_shuffle_one", "ty_pl_shuffle_two"}, None, set(), "trailing mask plus "
                "operands: Air.unwrapShuffleOne/Two read the same words"),
}


# Trailing conventions, pinned as the operand chains each side reads. A chain is one
# extra-table read's top-level operands joined by `+`; a trailing `..` is a slice, whose
# first operand is where the window starts and whose length is read next. The receiver is
# checked to be the extra table by its last name, so `sema.air_extra.items` and
# `a.air.extra.items` read the same. `record` ties a chain's constant offset to what
# Air.zig declares ahead of the table; `outputs_first` pins the order of two windows; `shared`
# names operands both sides must agree on by name.
#
# (function, tag) scopes the read: the function whose arms are read, and the arm whose label
# is the tag. A tag of None scopes the whole function body, which is how Air.zig's unwrap
# helpers (no switch) are read.
TRAILING_TABLE = {
    "z_spawn": {
        "citation": "the front end writes init_args_len as the sixth word and the init arguments "
                    "as Refs after the ZSpawn record (Sema.zirZSpawn); the walk reads the five "
                    "declared Ref fields, the count word and then that table. Liveness never "
                    "reaches a fork tag, so this row has no upstream reader to pin against, and "
                    "the layout walk needs the table before the spawn expansion consumes it",
        "ours": (WALK_EXTRA_FUNCTION, "ty_pl_z_spawn",
                 ["visitRefs(spawn_extra.end,init_args_len)"],
                 ("init_args_len",), ()),
        "theirs": [],
    },
    "call": {
        "citation": "Air.Call declares one args_len word; the walk decodes that header and hands "
                    "its extra.end window to visitRefs, and both liveness readers slice extra.end "
                    "for args_len words",
        "ours": (WALK_EXTRA_FUNCTION, "pl_op_call_args",
                 ["visitRefs(call_extra.end,args_len)"], ("args_len",), ()),
        "theirs": [("categorizeOperand", "call", ["extra.end.."], ("extra.data.args_len",), ()),
                   ("analyzeInst", "call", ["extra.end.."], ("extra.data.args_len",), ())],
        "record": "Call",
    },
    "aggregate": {
        "citation": "liveness reads items[payload..][0..len] and the walk hands the window at "
                    "ty_pl.payload to visitRefs, both with len from the aggregate type's array "
                    "length",
        "ours": (WALK_EXTRA_FUNCTION, "ty_pl_aggregate", ["visitRefs(ty_pl.payload,elem_count)"],
                 (), ("arrayLen",)),
        "theirs": [("categorizeOperand", "aggregate_init", ["ty_pl.payload.."], (), ("arrayLenIp",)),
                   ("analyzeInst", "aggregate_init", ["ty_pl.payload.."], (), ("arrayLenIp",))],
        "shared": ("ty_pl.payload",),
    },
    "assembly": {
        "citation": "the walk hands one window of outputs_len + inputs_len refs from extra.end "
                    "to visitRefs; liveness reads outputs_len refs from extra.end, then "
                    "inputs_len more",
        "ours": (WALK_EXTRA_FUNCTION, "ty_pl_asm", ["visitRefs(asm_extra.end,ref_count)"],
                 ("outputs_len", "inputs_len"), ()),
        "theirs": [("categorizeOperand", "assembly", [], (), ()),
                   ("analyzeInst", "assembly", ["extra_i..", "extra_i.."],
                    ("outputs_len", "inputs_len"), ())],
        "outputs_first": True,
    },
    "shuffle_one": {
        "row": "shuffle",
        "citation": "Air.unwrapShuffleOne and the walk both read the operand after the mask, "
                    "with the mask length from the result type's vector length",
        "ours": (WALK_EXTRA_FUNCTION, "ty_pl_shuffle_one", ["start+mask_len"], (), ("vectorLen",)),
        "theirs": [("unwrapShuffleOne", None, ["extra_idx+mask_len", "extra_idx.."], (), ("vectorLen",))],
        "shared": ("mask_len",),
    },
    "shuffle_two": {
        "row": "shuffle",
        "citation": "Air.unwrapShuffleTwo and the walk both read two operands after the mask, "
                    "at + 0 and + 1, with the mask length from the result type's vector length",
        "ours": (WALK_EXTRA_FUNCTION, "ty_pl_shuffle_two", ["start+mask_len", "start+mask_len+1"],
                 (), ("vectorLen",)),
        "theirs": [("unwrapShuffleTwo", None,
                    ["extra_idx+mask_len+0", "extra_idx+mask_len+1", "extra_idx.."], (), ("vectorLen",))],
        "shared": ("mask_len", "1"),
    },
}

SCHEMA_ROWS = "const rows = "
SCHEMA_ENTRIES = "const data_entries: [TagSets.count]DataForm"

# Trailing Ref/mask windows named by a row's payload form. These rows have no fixed `Air` struct
# to key through, and shuffle_one/shuffle_two share the walk's `shuffle` row while carrying different
# window shapes, so they are keyed by tag. The schema and the walk must agree on every one; a row
# left as `.data` is a missing window, not a neutral default.
PAYLOAD_FORM_FOR_TRAILING = {
    "call": "pl_op_call_args",
    "call_always_tail": "pl_op_call_args",
    "call_never_tail": "pl_op_call_args",
    "call_never_inline": "pl_op_call_args",
    "z_spawn": "ty_pl_z_spawn",
    "aggregate_init": "ty_pl_aggregate",
    "assembly": "ty_pl_asm",
    "shuffle_one": "ty_pl_shuffle_one",
    "shuffle_two": "ty_pl_shuffle_two",
}

# Body-index windows named by a row's payload form. `childBodies` is the reader for these tags, so
# the same gate checks that every schema row names a form and that the decoder has an arm for the
# tag. The switch's item/ranges/body windows are composite and still use their own decoder.
PAYLOAD_FORM_FOR_BODY = {
    "block": "ty_pl_block",
    "loop": "ty_pl_block",
    "dbg_inline_block": "ty_pl_dbg_inline_block",
    "cond_br": "pl_op_cond_br",
    "try": "pl_op_try",
    "try_cold": "pl_op_try",
    "try_ptr": "ty_pl_try_ptr",
    "try_ptr_cold": "ty_pl_try_ptr",
}

# Composite switch payloads. Their items/ranges are explicitly non-operand refs and their bodies
# are index windows, so they are not a `childBodies` arm; `Switch` decodes them. The schema row
# and the exhaustive `Payload` switch are the pair this gate keeps together.
PAYLOAD_FORM_FOR_COMPOSITE = {
    "switch_br": "pl_op_switch",
    "loop_switch_br": "pl_op_switch",
    "z_switch_br": "pl_op_z_switch",
}


def schema_payload_rows(source_file):
    """Return {tag: (data form, payload form)} from InstSchema.rows.

    The rows are struct literals; `payload_form` is optional and defaults to `data`. The span stops at
    the derived `data_entries` table, so comments and the fill loop are not read as rows.
    """
    start = source_file.text.index(SCHEMA_ROWS)
    end = source_file.text.index(SCHEMA_ENTRIES, start)
    if end <= start:
        sys.exit(f"FAIL: {SCHEMA_ROWS} does not precede {SCHEMA_ENTRIES}")
    span = {"start": start, "end": end}
    rows = {}
    for fact in source_file.expr.of_kind(span, "struct_literal"):
        values = dict(zip(
            source_file.expr.names(fact["parts"]),
            [source_file.expr.text(value) for value in fact["values"]],
        ))
        fields = set(values)
        if fields not in ({"tag", "data_form"}, {"tag", "data_form", "payload_form"}):
            sys.exit(
                f"FAIL: schema row designs {sorted(fields)}, "
                "expected tag, data_form and optional payload_form"
            )
        tag = norm_tag(values["tag"])
        if tag in rows:
            sys.exit(f"FAIL: schema row for {tag} appears twice")
        rows[tag] = (
            norm_tag(values["data_form"]),
            norm_tag(values["payload_form"]) if "payload_form" in fields else "data",
        )
    return rows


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

    def __init__(self, path, record, source=None):
        self.path = path
        self.text = source if source is not None else SourceText(path, record)
        self.record = record
        self.expr = Expressions(record, self.text)
        self.case_targets = [
            (case["target_span"], self.expr.text(case["target_span"]))
            for switch in record["switches"]
            for case in switch["cases"]
        ]

    def slice_text(self, span):
        """Return the exact text of a span, whitespace and all."""
        return self.text.slice(span)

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


def records_named(source, span):
    """Return the extra record names a span names, qualified or not.

    Inside Air.zig a record is written unqualified (`extraData(SwitchBr, ...)`), so a reader
    that only accepted the qualified form would miss the very records a body arrives in.
    """
    names = set(source.struct_names(span))
    for fact in source.expr.calls_named(span, "extraData"):
        parts = source.expr.parts(fact)
        if parts and parts[0][:1].isupper():
            names.add(parts[0].rsplit(".", 1)[-1])
    return names


def body_reads(source, span, helpers, seen):
    """Return (reaches a body, body records named) for a span and the helpers it calls.

    Upstream reads a body by recursing into one, so a call to `analyzeBody` is what says the
    instruction owns a body; the record behind it may be read in the same function or in an
    Air.zig helper. The two answers have to agree, and a chain that loops stops rather than
    following it forever.
    """
    recurses = bool(source.expr.calls_named(span, "analyzeBody"))
    named = records_named(source, span)
    name, _call = helper_call(source, span, helpers)
    if name is not None and not name.startswith("UNRESOLVED:") and name not in seen:
        seen.add(name)
        helper_source, helper_span = helpers[name]
        sub_recurses, sub_named = body_reads(helper_source, helper_span, helpers, seen)
        recurses = recurses or sub_recurses
        named = named | sub_named
    return recurses, named


def body_shapes(air_file):
    """Return the Air extra records that own a child body, by their length fields.

    The record declares the body itself: a `body_len` word (or a then/else pair) with a
    trailing list of instruction indexes behind it. So the shape of the record, read from the
    declaration, is what says a tag owns a body -- no tag list to keep in step by hand.
    """
    shapes = set()
    for container in air_file.record["containers"]:
        if container["kind"] != "struct":
            continue
        names = [field["name"] for field in fields_for_container(air_file.record, container)]
        if any(name.endswith("body_len") for name in names):
            shapes.add(container["name"])
    return shapes


def body_tree_tags(lower_file):
    """Return the tags BodyTree.walkBody registers a body for.

    A prong counts when it calls `addBody`. The `z_call` prong is a body host as well: its
    `addBody` names `.cleanup_body` and is reached through `childBodies`. The host set is
    `TagSets.body_host`; the gate compares it with the container set below and pins the one
    difference.
    """
    tags = set()
    for prong_tags, span, is_else in indexed_prongs(lower_file, "walkBody"):
        if is_else:
            continue
        if not lower_file.expr.calls_named(span, "addBody"):
            continue
        tags.update(prong_tags)
    return tags


def cleanup_host_pins(lower_file):
    """Return whether both sides of the cancel-cleanup pairing are still stated.

    The cleanup is the one body host with no upstream body length: its host is the `z_call`
    site's payload (a member-range pair), the body tree tables it from `walkBody`'s container
    arm, and the emitter splices it in `emitZCall` after the cancel guard. The container
    equality above is a container rule, so this pairing is pinned instead of assumed absent.
    """
    tables_it = False
    splices_it = False
    for function in lower_file.record["functions"]:
        span = function["body_span"]
        if function["name"] == "walkBody":
            for call in lower_file.expr.calls_named(span, "addBody"):
                if ".cleanup_body" in lower_file.expr.parts(call):
                    tables_it = True
        elif function["name"] == "emitZCall":
            for call in lower_file.expr.calls_named(span, "childBodyId"):
                if ".cleanup_body" in lower_file.expr.parts(call):
                    splices_it = True
    return tables_it, splices_it


def vacant_operand_slot(sema_file, function_name):
    """Return whether the writer leaves the `pl_op` operand slot `.none`.

    The writer is the only source that says a member's reference slot is vacant: liveness can be
    silent because it never looks, while the walk reflects the member and has to know that reading
    it finds nothing. The evidence is the struct literal the writer builds, so a writer that starts
    filling the slot stops this gate rather than silently making the acknowledgement stale.
    """
    source, span = scoped_span([sema_file], function_name, None)
    for fact in source.expr.of_kind(span, "struct_literal"):
        fields = dict(zip(
            source.expr.names(fact["parts"]),
            [source.expr.text(value) for value in fact["values"]],
        ))
        if fields.get("operand") == ".none":
            return True
    return False


def declared_tag_list(source, declaration):
    """Return the tags of the typed list literal one declaration initializes.

    The literal comes from the facts, and the declaration name is matched exactly up to the
    literal's first token, so a renamed or reshaped declaration stops this gate instead of
    silently reading some other list of the same type.
    """
    whole_file = source.text.whole()
    for fact in source.expr.of_kind(whole_file, "array_literal"):
        if source.expr.text(fact["base"]) != "Air.Inst.Tag":
            continue
        start = fact["span"]["start"]
        prefix = fact["span"]["start"] - len(declaration.encode("utf-8"))
        if prefix < 0 or source.text.slice({"start": prefix, "end": start}) != declaration:
            continue
        return {norm_tag(part) for part in source.expr.parts(fact)}
    sys.exit(f"FAIL: no tag list matches the declaration {declaration!r}")


def scoped_span(sources, function_name, tag):
    """Return the span of one arm (or one function body when the tag is None)."""
    for source in sources:
        for function in source.record["functions"]:
            if function["name"] != function_name:
                continue
            if tag is None:
                return source, function["body_span"]
            return source, arm_span(source, function, tag)
    sys.exit(f"FAIL: no {function_name} function for the trailing pin")


def arm_span(source, function, tag):
    """Return the span of the switch arm labelled with this tag, or fail."""
    switches = [switch for switch in source.record["switches"]
                if switch["function"] == function["id"]]
    if not switches:
        sys.exit(f"FAIL: {function['name']} has no indexed switch for tag {tag}")
    selected = max(switches, key=lambda switch: sum(len(case["labels"]) for case in switch["cases"]))
    for case in selected["cases"]:
        if tag in [norm_tag(label) for label in case["labels"]]:
            return case["target_span"]
    sys.exit(f"FAIL: no arm labelled {tag} in {function['name']}")


def trailing_chains(source, span):
    """Return the extra-table reads of a span, in source order, as joined operand chains.

    A ref window handed to `visitRefs` is one read as well: its first two arguments name where the
    window starts and where its length comes from, so the pin keeps checking both even though the
    loop itself now lives in the helper.
    """
    reads = []
    for fact in source.expr.of_kind(span, "index"):
        if source.expr.text(fact["base"]).split(".")[-1] != "items":
            continue
        reads.append((fact["span"]["start"], "+".join(source.expr.parts(fact))))
    for fact in source.expr.calls_named(span, "visitRefs"):
        arguments = source.expr.parts(fact)
        if len(arguments) < 3:
            sys.exit(f"FAIL: visitRefs call carries {len(arguments)} argument(s), expected 3")
        reads.append((fact["span"]["start"], f"visitRefs({arguments[0]},{arguments[1]})"))
    reads.sort(key=lambda read: read[0])
    return [chain for _, chain in reads]


def names_word(source, span, word):
    """Return whether a span names this word as a read operand or as a member read.

    A count word reaches the read either as the operand of its own bracket (`payload`), as a
    `visitRefs` argument, or inside the length a slice is taken with
    (`[0..extra.data.args_len]`), so a word counts as named when an operand, a window argument, or a
    member name carries it whole or ends with it. A word inside an unrelated call says nothing
    about the window, so only `visitRefs` arguments are read as positions.
    """
    for fact in source.expr.within(span):
        if fact["kind"] == "index":
            texts = source.expr.parts(fact)
        elif fact["kind"] == "call":
            if source.expr.text(fact["name"]) != REF_VISIT_HELPER:
                continue
            texts = source.expr.parts(fact)
        elif fact["kind"] == "member":
            texts = [source.expr.text(fact["name"])]
        else:
            continue
        if any(text == word or text.endswith(word) or text.removesuffix("..") == word
               for text in texts):
            return True
    return False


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
    that says it walked nothing, and the unmodeled arm the one that says the operands are
    unmodeled. The designators and their values come from the literal itself, so a comment
    describing such an arm cannot pass for one. `found_value` defaults to the opposite of
    `ok_value`, which is what the skip arms build; the unmodeled arm passes
    `found_value="false"`.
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
    """Return the extra-table offsets one visitExtraHalf() arm decodes, and any read it does not pin.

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


def leading_ref_offsets(fields):
    """Return the offsets of the record's leading Ref fields, up to the first payload word.

    `visitFixedRefs` walks that prefix: the records it serves declare every reference before any
    scalar, so the prefix is the whole operand set. A record that interleaves a scalar between two
    Refs is decoded by an arm that spells its offsets, as `union_init` does.
    """
    offsets = set()
    for index, (field, typ) in enumerate(fields):
        if "Ref" not in typ:
            break
        offsets.add(index)
    return offsets


def fixed_record_named(source, span):
    """Return the Air record an arm hands to `visitFixedRefs`, or None.

    The arm's whole offset claim is the record name: the helper derives both the window and the
    walked count from that declaration, and the row above still pins what Air.zig declares.
    """
    calls = source.expr.calls_named(span, FIXED_RECORD_HELPER)
    if not calls:
        return None
    arguments = source.expr.parts(calls[0])
    if len(arguments) < 4 or not arguments[2].startswith("Air."):
        sys.exit(f"FAIL: {FIXED_RECORD_HELPER} call must name an Air record as its third argument")
    return arguments[2][len("Air."):]


def data_half_forms(lower_file):
    """Return (reflected, skipped) forms from the walk's `DataForm` switch.

    A reflected form is one whose arm hands `&data.<member>` to the reflection helper; a skipped
    form's arm calls no walker method and returns the constant result that says so. The member an
    arm reads must be the form's own name, because the schema names each `DataForm` after the
    `Air.Inst.Data` member it selects.
    """
    reflected = {}
    skipped = set()
    for forms, span, is_else in indexed_prongs(lower_file, WALK_DATA_FUNCTION):
        if is_else:
            sys.exit(f"FAIL: {WALK_DATA_FUNCTION} falls through an else; every DataForm must be named")
        reads = lower_file.expr.members_on(span, DATA_RECEIVER)
        names = sorted(set(lower_file.expr.names([read["name"] for read in reads])))
        if len(names) > 1:
            sys.exit(f"FAIL: one {WALK_DATA_FUNCTION} prong reads several members: "
                     f"{', '.join(names)}")
        skip = not calls_walker(lower_file.expr, span) and declares_result(lower_file.expr, span, "true")
        for form in forms:
            if form in reflected or form in skipped:
                sys.exit(f"FAIL: form {form} appears in multiple {WALK_DATA_FUNCTION} prongs")
            if names:
                if skip:
                    sys.exit(f"FAIL: {form} reads {names[0]} but its arm is a skip arm")
                reflected[form] = names[0]
            else:
                if not skip:
                    sys.exit(f"FAIL: {form} reads no member and is not a skip arm")
                skipped.add(form)
    return reflected, skipped


def extra_half_arms(lower_file, air_file):
    """Return {payload form: arm facts} from the walk's payload-form switch.

    `offsets` is what the arm walks: fixed `items[payload + n]` reads plus, when the arm names a
    record, that record's leading Ref fields. `unpinned` names every read rooted at `payload` with
    no fixed offset, which a trailing convention has to account for instead. `skip` is the arm
    that calls no walker method and says it walked nothing.
    """
    arms = {}
    for forms, span, is_else in indexed_prongs(lower_file, WALK_EXTRA_FUNCTION):
        if is_else:
            sys.exit(f"FAIL: {WALK_EXTRA_FUNCTION} falls through an else; every PayloadForm must be named")
        offsets, unpinned = extra_offsets(lower_file, span)
        record = fixed_record_named(lower_file, span)
        if record is not None:
            offsets |= leading_ref_offsets(air_struct_fields(air_file.record, record))
        skip = not calls_walker(lower_file.expr, span) and declares_result(lower_file.expr, span, "true")
        for form in forms:
            if form in arms:
                sys.exit(f"FAIL: form {form} appears in multiple {WALK_EXTRA_FUNCTION} prongs")
            arms[form] = {"offsets": offsets, "unpinned": unpinned, "skip": skip, "record": record}
    return arms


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


def main(argv: list[str]) -> int:
    parser_paths = argv
    lower_path = Path(parser_paths[0]) if len(parser_paths) > 0 else Z_LOWER_ZIG
    air_path = Path(parser_paths[1]) if len(parser_paths) > 1 else AIR_ZIG
    live_path = Path(parser_paths[2]) if len(parser_paths) > 2 else LIVENESS_ZIG
    sema_path = Path(parser_paths[3]) if len(parser_paths) > 3 else SEMA_ZIG
    try:
        source_set = lowering_sources.load(lower_path)
        records = load_files([air_path, live_path, sema_path])
        docs = air_tag_docs(records[str(air_path)])
    except SourceAstError as error:
        sys.exit(f"FAIL: {error}")
    lower_file = SourceFile(lower_path, source_set.record, source_set.source)
    air_file = SourceFile(air_path, records[str(air_path)])
    live_file = SourceFile(live_path, records[str(live_path)])
    sema_file = SourceFile(sema_path, records[str(sema_path)])

    problems = []

    universe = set(docs)
    if len(universe) < MIN_TAGS:
        sys.exit(f"FAIL: parsed {len(universe)} tags, expected at least {MIN_TAGS}")

    helpers = helper_bodies([live_file, air_file])

    # The walk's decode: one switch per schema form table. It has no tag directory left, so the
    # entry is pinned to decode through both halves rather than to a list of tags.
    reflected, skipped_forms = data_half_forms(lower_file)
    visit_source, visit_span = scoped_span([lower_file], WALK_REFUSAL_FUNCTION, None)
    for helper in (WALK_DATA_FUNCTION, WALK_EXTRA_FUNCTION):
        if not visit_source.expr.calls_named(visit_span, helper):
            problems.append(f"{WALK_REFUSAL_FUNCTION}: does not decode through {helper}()")
    if declares_result(visit_source.expr, visit_span, "false", found_value="false"):
        problems.append(f"{WALK_REFUSAL_FUNCTION}: refuses a tag; every tag has a schema form")
    extra_arms = extra_half_arms(lower_file, air_file)
    extra_skip_forms = {form for form, arm in extra_arms.items() if arm["skip"]}
    live_prongs = indexed_prongs(live_file, "analyzeInst")

    # Upstream liveness coverage per tag.
    live = {}
    for tags, span, is_else in live_prongs:
        if is_else:
            continue
        info = live_tag_info(live_file, span, helpers)
        for tag in tags:
            live.setdefault(tag, info)
    if len(live) < MIN_LIVE_TAGS:
        print(f"FAIL: liveness covers {len(live)} tags, expected at least {MIN_LIVE_TAGS}",
              file=sys.stderr)
        return 1

    # The schema's own statement of the two forms, read once: the walk's switches have to cover
    # exactly this set, and every tag comparison below is keyed by it.
    schema_rows = schema_payload_rows(lower_file)
    if len(schema_rows) < MIN_TAGS:
        sys.exit(f"FAIL: parsed {len(schema_rows)} schema rows, expected at least {MIN_TAGS}")
    schema_data = {tag: data_form for tag, (data_form, _payload) in schema_rows.items()}
    schema_payload = {tag: payload_form for tag, (_data, payload_form) in schema_rows.items()}
    for tag in sorted(set(schema_data) ^ universe):
        problems.append(f"{tag}: InstSchema rows and Air.zig tags disagree")
    if set(schema_data.values()) != set(reflected) | skipped_forms:
        problems.append(
            f"the walk's DataForm switch covers {sorted(set(reflected) | skipped_forms)}, "
            f"the schema assigns {sorted(set(schema_data.values()))}"
        )
    if set(schema_payload.values()) != set(extra_arms):
        problems.append(
            f"the walk's PayloadForm switch covers {sorted(extra_arms)}, "
            f"the schema assigns {sorted(set(schema_payload.values()))}"
        )
    if len(extra_arms) < MIN_EXTRA_FORMS:
        sys.exit(f"FAIL: the walk decodes {len(extra_arms)} payload forms, expected at least "
                 f"{MIN_EXTRA_FORMS}")

    fork_owned = {tag for tag in universe if tag.startswith("z_")}

    # The vacant-slot acknowledgement: liveness reads no member, so the walk's reflection of it is
    # an over-read, and the writer is what proves there is nothing in the slot to over-read.
    for tag, writer in sorted(LIVENESS_SILENT.items()):
        if tag not in universe:
            problems.append(f"{tag}: vacant-slot row names a tag Air.zig does not declare")
            continue
        if schema_data.get(tag) not in reflected:
            problems.append(f"{tag}: vacant-slot row, but form {schema_data.get(tag)} is not "
                            "reflected, so the walk reads no slot")
        member, empty, unreachable, _structs = live.get(tag, (None, False, False, []))
        if member is not None or not empty or unreachable:
            problems.append(f"{tag}: vacant-slot row, but liveness reads member {member} "
                            f"(operands empty: {empty}, unreachable: {unreachable})")
        if not vacant_operand_slot(sema_file, writer):
            problems.append(f"{tag}: {writer} no longer leaves the operand slot `.none`")

    # member_agreement: the form the schema assigns is the member liveness reads, and the walk
    # reflects that form (a skipped form must read no operand at all). The reflection covers a
    # superset of whatever liveness reads from the same member; the only known over-read is type
    # slots, which decode to null through the toIndex guard.
    for tag in sorted(universe):
        form = schema_data.get(tag)
        if form is None:
            continue  # reported with the tag-set comparison above
        member, empty, unreachable, structs = live.get(tag, (None, False, False, []))
        if tag in fork_owned:
            if not unreachable:
                problems.append(f"{tag}: fork-owned z instruction must stay unreachable in liveness")
            continue
        if unreachable:
            if tag not in VACUOUS_SKIP:
                problems.append(f"{tag}: the walk covers a tag liveness calls unreachable")
            continue
        if form in reflected:
            if member is None:
                if tag not in LIVENESS_SILENT:
                    problems.append(f"{tag}: schema form {form}, liveness reads no member")
            elif member != form:
                problems.append(f"{tag}: schema form {form}, liveness reads {member}")
            continue
        # The Data half does not read this member, so the tag's operands can only come from
        # the extra half; a tag both halves skip has to read nothing upstream.
        extra_form = schema_payload.get(tag)
        if extra_form not in extra_skip_forms:
            continue
        if not empty:
            problems.append(f"{tag}: the walk skips form {form} and payload form {extra_form} "
                            "but liveness reads operands")
        for struct in structs:
            if ref_offsets(air_struct_fields(air_file.record, struct)):
                problems.append(f"{tag}: the walk skips form {form} but liveness extra "
                                f"{struct} holds Refs")

    # extra_agreement: the fixed forms pin their Ref offsets on both sides, and the arm has to
    # name the record whose leading Ref fields it walks. Each row also has to have an arm, and
    # every decoding arm a row.
    for name, (forms, record, offsets, trailing) in EXTRA_TABLE.items():
        if record is None:
            # A window-only convention: the trailing pin below is its whole arithmetic claim.
            assert trailing is not None, name
            for form in forms:
                arm = extra_arms.get(form)
                if arm is None:
                    problems.append(f"{form}: extra row {name} has no arm in {WALK_EXTRA_FUNCTION}()")
                elif arm["skip"]:
                    problems.append(f"{form}: extra row {name} but the arm skips")
            continue
        fields = air_struct_fields(air_file.record, record)
        pinned = ref_offsets(fields)
        if pinned != offsets:
            problems.append(f"{record}: Air.zig Ref offsets {sorted(pinned)}, table says "
                            f"{sorted(offsets)}")
        scalars = {typ for _, typ in fields if "Ref" not in typ}
        unknown = scalars - KNOWN_SCALAR_TYPES
        if unknown:
            problems.append(f"{record}: unreviewed non-Ref field types {sorted(unknown)}")
        expected_record = record if leading_ref_offsets(fields) == pinned else None
        for form in sorted(forms):
            arm = extra_arms.get(form)
            if arm is None:
                problems.append(f"{form}: extra row {name} has no arm in {WALK_EXTRA_FUNCTION}()")
                continue
            if arm["skip"]:
                problems.append(f"{form}: extra row {name} but the arm skips")
                continue
            if trailing is not None:
                continue
            if arm["offsets"] != offsets:
                problems.append(f"{form}: extra arm walks {sorted(arm['offsets'])}, "
                                f"{record} pins {sorted(offsets)}")
            for read in arm["unpinned"]:
                problems.append(f"{form}: extra arm reads items[{read}], which no pinned "
                                f"offset of {record} describes")
            if arm["record"] != expected_record:
                problems.append(f"{form}: extra arm names {arm['record'] or 'no record'}, "
                                f"{record} requires "
                                f"{expected_record or 'the offsets spelled in the arm'}")
    claimed_forms = {form for forms, _record, _offsets, _trailing in EXTRA_TABLE.values()
                     for form in forms}
    for form in sorted(extra_arms):
        if form not in claimed_forms and not extra_arms[form]["skip"]:
            problems.append(f"{form}: extra arm decodes references without a table row")

    # schema_payload_agreement: a tag's row names the form its decoder needs, and a fixed-record
    # form names the record liveness reads for that tag.
    fixed_record = {
        form: record
        for forms, record, _offsets, trailing in EXTRA_TABLE.values()
        if trailing is None
        for form in forms
    }
    for tag, payload_form in sorted(schema_payload.items()):
        expected = PAYLOAD_FORM_FOR_TRAILING.get(tag)
        if expected is None:
            expected = PAYLOAD_FORM_FOR_BODY.get(tag)
        if expected is None:
            expected = PAYLOAD_FORM_FOR_COMPOSITE.get(tag)
        if expected is not None and payload_form != expected:
            problems.append(f"{tag}: schema payload {payload_form}, decoder requires {expected}")
        struct = fixed_record.get(payload_form)
        if struct is None or tag in fork_owned:
            continue
        _member, _empty, unreachable, structs = live.get(tag, (None, False, False, []))
        if unreachable:
            continue
        if struct not in structs:
            problems.append(f"{tag}: schema payload {payload_form} decodes {struct}, "
                            f"liveness reads {structs or 'no extra record'}")
    body_tags = set()
    for labels, _, _ in indexed_prongs(lower_file, "childBodies"):
        body_tags.update(labels)
    for tag, form in sorted(PAYLOAD_FORM_FOR_BODY.items()):
        if tag not in body_tags:
            problems.append(f"{tag}: schema payload {form}, but childBodies has no arm")
    payload_forms = set()
    for labels, _, _ in indexed_prongs(lower_file, "payload"):
        payload_forms.update(labels)
    for form in sorted(set(PAYLOAD_FORM_FOR_COMPOSITE.values())):
        if form not in payload_forms:
            problems.append(f"switch payload {form} has no InstView.payload arm")

    # skip_zero_ref: a skipped form walks nothing, so upstream must read nothing for every tag
    # that carries it.
    for tag, payload_form in sorted(schema_payload.items()):
        if payload_form not in extra_skip_forms:
            continue
        if schema_data.get(tag) in reflected:
            # The member carries this tag's operands; skipping the extra half is correct.
            continue
        _member, empty, unreachable, structs = live.get(tag, (None, False, False, []))
        if unreachable:
            if tag not in VACUOUS_SKIP and tag not in fork_owned:
                problems.append(f"{tag}: extra form {payload_form} skips but liveness is "
                                "unreachable (stale row?)")
            continue
        if not empty:
            problems.append(f"{tag}: extra form {payload_form} skips but liveness reads operands")
        for struct in structs:
            if ref_offsets(air_struct_fields(air_file.record, struct)):
                problems.append(f"{tag}: extra skips but liveness extra {struct} holds Refs")
    # trailing_agreement: the four trailing conventions, pinned as the chains both sides
    # read. The extra table above registers each one with its writer citation; this is the
    # arithmetic behind those citations, and a row without a pin (or a pin without a row)
    # is a convention nobody checked.
    # The fork row cites why it has no upstream counterparty; the rest cite a trailing
    # convention, and that is what the pins below check.
    trailing_rows = {name for name, row in EXTRA_TABLE.items() if row[3] is not None}
    pinned_rows = {pin.get("row", name) for name, pin in TRAILING_TABLE.items()}
    for name in sorted(trailing_rows - pinned_rows):
        problems.append(f"{name}: trailing row without an arithmetic pin")
    for name in sorted(pinned_rows - trailing_rows):
        problems.append(f"{name}: arithmetic pin without a trailing row")

    # The rows below pin where each window starts and how long it is; this pins what the shared helper
    # then reads. Without it, a changed traversal inside the helper (a dropped `+ k`, another
    # table) would leave every row's pin matching while the walk visited the wrong words.
    ref_source, ref_span = scoped_span([lower_file], REF_VISIT_HELPER, None)
    ref_reads = trailing_chains(ref_source, ref_span)
    if ref_reads != ["start+k"]:
        problems.append(f"{REF_VISIT_HELPER}: reads {ref_reads}, pin says ['start+k']")
    if not ref_source.expr.calls_named(ref_span, "visitOperand"):
        problems.append(f"{REF_VISIT_HELPER}: never calls visitOperand")

    for name, pin in sorted(TRAILING_TABLE.items()):
        scopes = [("ours", pin["ours"])] + [("theirs", scope) for scope in pin["theirs"]]
        for side, (function, tag, chains, count_words, callees) in scopes:
            source, span = scoped_span([lower_file, live_file, air_file], function, tag)
            got = trailing_chains(source, span)
            if got != chains:
                problems.append(f"{name}: {side} {function} reads {got}, pin says {chains}")
            for word in count_words:
                if not names_word(source, span, word):
                    problems.append(f"{name}: {side} {function} never names the count word {word}")
            for callee in callees:
                if not source.expr.calls_named(span, callee):
                    problems.append(f"{name}: {side} {function} never calls {callee}")
        ours_pin = pin["ours"]
        for word in pin.get("shared", ()):
            in_ours = names_word(*scoped_span([lower_file], *ours_pin[:2]), word)
            in_theirs = any(names_word(*scoped_span([live_file, air_file], *scope[:2]), word)
                            for scope in pin["theirs"])
            if not (in_ours and in_theirs):
                problems.append(f"{name}: shared operand {word} is missing on the "
                                f"{'walk' if not in_ours else 'liveness'} side")
        if pin.get("record"):
            fields = air_struct_fields(air_file.record, pin["record"])
            words = [name for name, _ in fields]
            if words != ["args_len"]:
                problems.append(f"{name}: Air.{pin['record']} declares {words}, but the pin "
                                "reads its table one word past the count")
        if pin.get("outputs_first"):
            reader = next(scope for scope in pin["theirs"] if scope[2])
            source, span = scoped_span([live_file, air_file], *reader[:2])
            # Source order, not span arithmetic: the two length words have to appear as
            # outputs first and inputs second, which is the order the writer emits them in.
            words = []
            for fact in source.expr.within(span):
                if fact["kind"] != "index":
                    continue
                for part in source.expr.parts(fact):
                    for word in ("outputs_len", "inputs_len"):
                        if part.endswith(word):
                            words.append(word)
            if words != ["outputs_len", "inputs_len"]:
                problems.append(f"{name}: liveness names the lengths {words}, pin says "
                                "outputs before inputs")

    # body_tag_agreement: the three declarations of "this tag owns a child body" have to be the
    # same set. Upstream is derived (a record with a body length, reached through the liveness
    # arm or the helper it calls), so an upstream container nobody walks fails here rather than
    # at the first program whose body it hides.
    shapes = body_shapes(air_file)
    if not shapes:
        print("FAIL: no Air record declares a body length, so nothing would be compared",
              file=sys.stderr)
        return 1
    upstream_body = set()
    for tags, span, is_else in live_prongs:
        if is_else:
            continue
        recurses, named = body_reads(live_file, span, helpers, set())
        named &= shapes
        if recurses != bool(named):
            problems.append(
                f"{'/'.join(tags)}: upstream {'names' if named else 'recurses without naming'} "
                f"the body record {sorted(named)}"
            )
        if recurses:
            upstream_body.update(tags)
    if len(upstream_body) < MIN_BODY_TAGS:
        print(f"FAIL: derived {len(upstream_body)} body-owning tags, expected at least "
              f"{MIN_BODY_TAGS}", file=sys.stderr)
        return 1
    body_tree = body_tree_tags(lower_file)
    emitter_body = declared_tag_list(lower_file, "const body_container = ")
    declared_hosts = declared_tag_list(lower_file, "const body_host = ")
    missing = sorted(upstream_body - emitter_body)
    extra = sorted(emitter_body - upstream_body)
    if missing:
        problems.append(f"body tags: emitter is missing {missing} that upstream reads a body for")
    if extra:
        problems.append(f"body tags: emitter claims {extra}, which own no body upstream")
    if body_tree != declared_hosts:
        problems.append(
            "body tags: walkBody and TagSets.body_host disagree: walk=%s hosts=%s"
            % (sorted(body_tree), sorted(declared_hosts))
        )
    if declared_hosts - emitter_body != {"z_call"}:
        problems.append(
            "body tags: body_host adds more than z_call to body_container: %s"
            % sorted(declared_hosts - emitter_body)
        )
    if not emitter_body <= declared_hosts:
        problems.append("body tags: body_container is not a subset of body_host: %s"
                        % sorted(emitter_body - declared_hosts))
    tables_it, splices_it = cleanup_host_pins(lower_file)
    if not tables_it:
        problems.append(
            "body tags: BodyTree.walkBody no longer tables a .cleanup_body from its site payload"
        )
    if not splices_it:
        problems.append(
            "body tags: emitZCall no longer splices the site's .cleanup_body"
        )

    if problems:
        print("FAIL: operand walk out of lockstep with liveness:")
        for problem in problems:
            print(f"  {problem}")
        return 1
    print(
        f"walk lockstep OK: tags={len(universe)} data_forms={len(set(reflected) | skipped_forms)} "
        f"extra_forms={len(extra_arms)} extra_rows={len(claimed_forms)} "
        f"schema={len(schema_rows)} vacant={len(LIVENESS_SILENT)}"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
