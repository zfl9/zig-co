#!/usr/bin/env python3
"""Lockstep check for the AIR payload table in the lowering pass.

The reference scans in the lowering pass may only read the bytes the active `Air.Inst.Data` member
occupies: the bytes past it belong to whatever occupied the slot before, and a leftover there
decodes as a live reference. Which member a tag activates is stated once, by `InstSchema.rows`, and
the scans take their window from that row's member size (`InstView.dataMemberBytes`). Three
statements about the same mapping can drift apart, so this gate re-derives all of them from source
and requires agreement:

  * Air.zig's per-tag documentation (upstream) - "Uses the `X` field.";
  * the operand walk's form decode (this fork) - the walk reflects a member off the form the
    schema names, so a form arm reading another member means the pass is looking at the wrong
    bytes;
  * the writer site, for the tags Air.zig leaves undocumented.

Disagreement is a red gate, never a quiet default.

Checks are named for what they verify (rule numbers stay out: no new designations).

Eight checks:
  tag_shape: the tag set parsed from Air.zig and `InstSchema.rows` must each answer MIN_TAGS, and
      the walk must expose MIN_REFLECT_FORMS form arms (a failing parse must be loud, not a clean
      sweep over an empty set);
  schema_agreement: every `Air.Inst.Tag` has exactly one row, its `DataForm` agrees with Air.zig's
      doc, the operand walk's form decode reads each reflected form's own member, and a row's
      optional `PayloadForm` names the form its `DataForm` can carry. The row is what consumers
      decode through, so a drift here is the silent wrong-member read the other checks exist to
      prevent.
  payload_readers: a consumer decodes a payload the schema models through `InstView.payloadAs`
      and takes `air_extra`'s word table only in the layers that own one, so the `Data` member and
      the extra record always come from the same row. Three files stay on the raw layer (the
      decode, the raw view below it, and the rewrite walker, which hands each Ref back out) plus
      the writer and the rollback, and two functions do (the audit, which checks a window before
      decoding it, and the lowered-body check, which decodes the main-body header the schema does
      not model). Every other raw read of an `Air` record is red: a record without a payload form
      is a schema gap to close, not a licence to decode beside it. A take whose only reader is
      `len` cannot reach a word and is exempt; everything else counts, including an alias, because
      the take is where the alias is made; a function that stops taking the table must leave the
      allowlist.
  data_readers: the instruction table's `Data` column is taken only by the layers that own one:
      the typed decode, the write pointer, the rewrite walk and the rollback. The column is an
      untagged union, so an upper-layer take names a member beside the schema's tag row; it goes
      red and names `InstView.dataAs`. The file allowlist is reconciled both ways.
  switch_readers: the case table decodes through `InstView.payloadAs(.pl_op_switch)`, and a
      rewrite rebuilds it through the typed payload plus `AirWriter.appendSwitchPayload`; no
      lowering function decodes `Air.UnwrappedSwitch` itself.
  writer_citations: a row whose member is narrower than the full payload carries a `// writer:`
      citation exactly when Air.zig documents nothing for that tag. For a narrow member the row is
      the only statement of the window's width, and a wrong row widens the scans into the slot's
      leftovers; a citation on a row Air.zig documents is a second ledger nobody reconciles.
  append_inst_literals: a literal `appendInst(.{ .tag = .x, .data = .{ .y = ... } })` names the
      member the schema row for `.x` activates. A typed appender is the preferred shape, but the
      remaining direct literals still state a tag and a member side by side; a wrong pair keeps
      compiling and reads the neighbouring bytes.
  writer_ownership: raw write primitives stay inside `AirWriter` and its typed caller
      `InstWriter`; the one reserved-word backfill in `TaskSpawn.expandSpawnOne` is a named
      exception. Upper construction uses the typed writer API, so a new raw write site cannot
      change a payload without going through a schema-checked entry point.
  module_dependencies: the four raw/typed modules import only in the documented direction.
      `AirView` and `InstSchema` are leaves, `InstView` builds on both, `AirWriter` on `AirView`,
      and `InstWriter` on the typed reader plus the raw writer. Every required edge is reconciled
      both ways.
"""

import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "source-ast"))

import lowering_sources  # noqa: E402 (sibling helper, located by its own marker)
from repo import REPO_ROOT  # noqa: E402 (sibling helper, located by its own marker)

from zig_source_ast_client import SourceAstError, load_file  # noqa: E402

from air_facts import air_tag_docs  # noqa: E402
from expression_facts import Expressions  # noqa: E402

ROOT = REPO_ROOT
AIR_ZIG = ROOT / "src" / "Air.zig"
Z_LOWER_ZIG = ROOT / "src" / "z_lowering.zig"

# Members narrower than the full payload, with their byte widths. A wrong row naming one of these
# changes the window's width, so the row needs its writer citation when the docs say nothing; the
# widths themselves are computed by the compiler (`@sizeOf(@FieldType(...))`), never copied here.
NARROW_MEMBERS = {"no_op": 0, "un_op": 4, "ty": 4, "repeat": 4}

# Pinned shape of the parsed sources: a changed upstream or a broken parse has to fail loudly
# instead of reporting a clean sweep over an empty set.
MIN_TAGS = 200
MIN_REFLECT_FORMS = 8

# The decode the walk derives from the schema: one arm per `DataForm`, each reflecting the
# member the form names. `DATA_RECEIVER` is the local the arm indexes (`&data.<member>`), so the
# member a form arm reads is read from the arm's own span rather than from a tag directory.
WALK_DATA_FUNCTION = "visitDataHalf"
DATA_RECEIVER = "data"
SCHEMA_ROWS = "const rows = "
SCHEMA_ENTRIES = "const data_entries: [TagSets.count]DataForm"
WRITER_CITATION = "// writer:"

# The one decoder of a payload the schema models, and the raw helpers it replaces. A modeled record
# read through the raw helper pairs the member with a record the schema never tied together, which
# is the mistake this table exists to make impossible.
DECODER = "payloadAs"
RAW_HELPERS = ("headerOf", "extraData")

# The `Data` column of the instruction table holds an untagged union: which member is live is a
# property of the tag, stated once by `InstSchema.rows`. A take makes the member nameable, so only
# the layers that own one may take it; anywhere else pairs a member with a tag beside the schema.
DATA_COLUMN_FILES = {
    "InstView.zig",     # the typed decode: `rawData` feeds `data()`, which switches on the form
    "AirWriter.zig",    # the write pointer: `dataPtrOf`
    "Operands.zig",     # the rewrite walker hands each Ref back out of the member
    "BodyPipeline.zig", # the rollback restores the column snapshot it took
}
DATA_READER = "InstView.dataAs"

# Raw write primitives are the write counterpart of the raw read boundary: construction goes
# through AirWriter's typed appenders and rewrites through InstWriter. `setExtraWord` is the one
# upper-layer write that has no payload to decode -- a Sema placeholder word is filled after the
# expansion measured it -- and its function is pinned rather than left as a file-wide exception.
WRITER_PRIMITIVE_FILES = {
    "dataPtrOf": {"AirWriter.zig", "InstWriter.zig"},
    "setPayload": {"AirWriter.zig", "InstWriter.zig"},
    "appendSwitchPayload": {"AirWriter.zig", "InstWriter.zig"},
    "setTag": {"InstWriter.zig"},
}
WRITER_EXTRA_FUNCTIONS = {("TaskSpawn.zig", "expandSpawnOne"), ("InstWriter.zig", "setZLabelId")}
WRITE_EXTRA_PRIMITIVE = "setExtraWord"

# The four raw/typed modules plus their leaf schema. Only these internal edges are legal; a new
# edge from a lower layer into a higher one is the dependency inversion the boundary forbids.
DEPENDENCY_MODULES = {
    "AirView.zig", "InstSchema.zig", "InstView.zig", "AirWriter.zig", "InstWriter.zig",
}
DEPENDENCY_LEAVES = {"TypeFacts.zig", "FailureChannel.zig"}
REQUIRED_INTERNAL_IMPORTS = {
    "AirView.zig": {"FailureChannel.zig"},
    "InstSchema.zig": set(),
    "InstView.zig": {"AirView.zig", "InstSchema.zig", "TypeFacts.zig", "FailureChannel.zig"},
    "AirWriter.zig": {"AirView.zig", "FailureChannel.zig"},
    "InstWriter.zig": {
        "AirWriter.zig", "InstSchema.zig", "InstView.zig", "FailureChannel.zig",
    },
}

# Reads that legitimately stay raw, and why. The modeled record set is derived from the decoder's
# own arms, so a new payload form never needs an edit here.
RAW_READER_FILES = {
    # The decoder itself, whose arms are the modeled record set.
    "InstView.zig",
    # The raw layer: window bounds, body handles and `childrenOf`, which answer for the pass below
    # the decode.
    "AirView.zig",
    # The rewrite walker reads a record field by field because it hands each Ref back out for
    # rewriting; the decode would copy the values instead of giving it the words.
    "Operands.zig",
}

# `air_extra` is one append-only table shared by every instruction, so a word index only means
# something against a window the decode proved. These files are the layers that own an index; the
# writers' entry point is `AirWriter.setExtraWord`, so a consumer that fills a reserved slot names
# the writer instead of taking the table.
RAW_EXTRA_FILES = {
    "AirView.zig",        # the raw view: window bounds and the typed header read
    "InstView.zig",       # the decode: windows, trailing tables and the switch table
    "Operands.zig",       # the rewrite walker: transient field pointers into the same words
    "AirWriter.zig",      # the writer: reservations, records and the in-place word write
    "BodyPipeline.zig",   # rollback: restores the snapshot it took
}
RAW_EXTRA_FUNCTIONS = {
    # The lowered-body check decodes the AIR main-body header (`Air.ExtraIndex.main_block`) before
    # walking any body. That header is the table's own index, not a payload record, so no schema
    # form describes it.
    ("AirChecks.zig", "checkLowered"),
}

# The Data member each fixed payload form decodes through. The schema's own audit enforces the same
# pairing at compile time; this copy makes a row whose two forms disagree a gate failure even if the
# compiler's error is not the first thing a reader sees.
PAYLOAD_DATA_FORMS = {
    "ty_pl_bin": "ty_pl",
    "pl_op_bin": "pl_op",
    "ty_pl_vector_cmp": "ty_pl",
    "ty_pl_struct_field": "ty_pl",
    "ty_pl_try_ptr": "ty_pl",
    "ty_pl_field_parent_ptr": "ty_pl",
    "ty_pl_cmpxchg": "ty_pl",
    "pl_op_atomic_rmw": "pl_op",
    "ty_pl_union_init": "ty_pl",
    "vector_store_elem_bin": "vector_store_elem",
    "pl_op_call_args": "pl_op",
    "ty_pl_z_spawn": "ty_pl",
    "ty_pl_z_call": "ty_pl",
    "ty_pl_z_label": "ty_pl",
    "pl_op_z_br": "pl_op",
    "pl_op_z_cond_br": "pl_op",
    "ty_pl_aggregate": "ty_pl",
    "ty_pl_asm": "ty_pl",
    "ty_pl_shuffle_one": "ty_pl",
    "ty_pl_shuffle_two": "ty_pl",
    "ty_pl_block": "ty_pl",
    "ty_pl_dbg_inline_block": "ty_pl",
    "pl_op_cond_br": "pl_op",
    "pl_op_try": "pl_op",
    "pl_op_switch": "pl_op",
    "pl_op_z_switch": "pl_op",
}


def normalize_tag(token):
    token = token.strip()
    if token.startswith("."):
        token = token[1:]
    return token[2:-1] if token.startswith('@"') else token


def schema_span(source):
    """Return the span of the schema's tag table.

    `InstSchema.rows` is the single tag -> Data-member table; the `data_entries` block below it is
    derived, so the rows are the only thing the gate reads. The markers are byte offsets via
    `SourceText.index`, matching every other span this gate hands to the expression facts.
    """
    start = source.index(SCHEMA_ROWS)
    end = source.index(SCHEMA_ENTRIES, start)
    if end <= start:
        sys.exit(f"FAIL: {SCHEMA_ROWS} does not precede {SCHEMA_ENTRIES} in the pass source")
    return {"start": start, "end": end}


def parse_schema(expressions, span, source):
    """Return ({tag: data form}, {tag: payload form}, {tag: has writer citation}).

    A row is a struct literal with `tag` and `data_form`; a fixed extra record adds `payload_form`,
    while a row whose payload is the `Data` member alone leaves it defaulted. The form names are the
    `Air.Inst.Data`/`InstSchema.PayloadForm` members, so they compare with the doc/walk members
    as-is. Duplicate tags fail here: the compile-time audit also rejects them, but a gate that
    silently kept the last row would hide the drift.

    The citation is a trailing comment, so it is read from the row's own line: the literal's span
    stops at the closing brace, and the evidence sits after it.
    """
    forms = {}
    payloads = {}
    cited = {}
    for fact in expressions.of_kind(span, "struct_literal"):
        value_spans = dict(zip(expressions.names(fact["parts"]), fact["values"]))
        fields = set(value_spans)
        if fields not in ({"tag", "data_form"}, {"tag", "data_form", "payload_form"}):
            sys.exit(
                f"FAIL: schema row designs {sorted(fields)}, "
                "expected tag, data_form and optional payload_form"
            )
        tag = normalize_tag(expressions.text(value_spans["tag"]))
        form = normalize_tag(expressions.text(value_spans["data_form"]))
        if not tag:
            sys.exit("FAIL: schema row names no tag")
        if not form:
            sys.exit(f"FAIL: schema row for {tag} names no form")
        if tag in forms:
            sys.exit(f"FAIL: tag {tag} appears in more than one schema row")
        forms[tag] = form
        payloads[tag] = (normalize_tag(expressions.text(value_spans["payload_form"]))
                         if "payload_form" in fields else "data")
        line_end = source.index("\n", fact["span"]["end"])
        cited[tag] = WRITER_CITATION in source.slice(
            {"start": fact["span"]["start"], "end": line_end}
        )
    return forms, payloads, cited


def parse_walk_forms(record, source):
    """Return {form: member} from the AST-bounded `visitDataHalf` switch.

    Each arm of that switch decodes one `DataForm` and hands the member it names to the
    reflection helper (`&data.<member>`), so the member a form reads is the arm's own statement.
    A prong reading no member is a skip arm and is not part of the mapping; a prong reading two
    different members is a shape this mapping cannot express, so it fails instead of quietly
    taking the first.
    """
    expressions = Expressions(record, source)
    functions = [function for function in record["functions"] if function["name"] == WALK_DATA_FUNCTION]
    if len(functions) != 1:
        sys.exit(f"FAIL: expected one {WALK_DATA_FUNCTION} function, found {len(functions)}")

    half_id = functions[0]["id"]
    switches = [switch for switch in record["switches"] if switch["function"] == half_id]
    if not switches:
        sys.exit(f"FAIL: {WALK_DATA_FUNCTION} has no indexed switch")

    def label_count(switch):
        return sum(len(case["labels"]) for case in switch["cases"])

    switch = max(switches, key=label_count)
    forms = {}
    for case in switch["cases"]:
        target = case["target_span"]
        reads = expressions.members_on(target, DATA_RECEIVER)
        names = sorted(set(expressions.names([read["name"] for read in reads])))
        if not names:
            continue
        if len(names) > 1:
            sys.exit(f"FAIL: one {WALK_DATA_FUNCTION} prong reads several members: "
                     f"{', '.join(names)}")
        for label in case["labels"]:
            form = normalize_tag(label)
            if form in forms:
                sys.exit(f"FAIL: form {form} appears in multiple {WALK_DATA_FUNCTION} prongs")
            forms[form] = names[0]
    return forms


def modeled_records(expressions, record, source_set):
    """Return the extra records the decoder decodes, as struct names.

    Each arm of `InstView.payload()` reads one record through the raw helper, so the set of
    records a consumer may not decode itself is exactly the set the decoder names. Deriving it is
    what keeps a new payload form from needing a second list here.
    """
    functions = [function for function in record["functions"] if function["name"] == "payload"]
    if len(functions) != 1:
        sys.exit(f"FAIL: expected one payload function in the decoder, found {len(functions)}")
    span = functions[0]["body_span"]
    path, _line = source_set.origin(span["start"])
    if not path.name.endswith("InstView.zig"):
        sys.exit(f"FAIL: the payload decoder is in {path.name}, expected InstView.zig")
    records = set()
    for fact in expressions.calls_named(span, "headerOf"):
        parts = expressions.parts(fact)
        if len(parts) >= 2 and parts[1].startswith("Air."):
            records.add(parts[1][len("Air."):])
    if not records:
        sys.exit("FAIL: the payload decoder names no extra record")
    return records


def enclosing_function(record, at):
    """Return the innermost indexed function whose body holds one span."""
    best = None
    for function in record["functions"]:
        span = function["body_span"]
        if span["start"] <= at and at < span["end"]:
            if best is None or span["start"] >= best["body_span"]["start"]:
                best = function
    return best


def call_sites(expressions, record, name):
    """Return call facts for `name`, excluding the declaration's own parameter list.

    The source index also publishes a parenthesized signature as a call fact. A storage boundary
    is about calls, so a declaration must not count as evidence that the edge is still live.
    """
    sites = []
    for fact in expressions.calls_named(expressions.source.whole(), name):
        at = fact["span"]["start"]
        if any(
            function["name"] == name
            and function["span"]["start"] <= at < function["body_span"]["start"]
            for function in record["functions"]
        ):
            continue
        sites.append(fact)
    return sites


def air_extra_problems(source_set, expressions, whole):
    """Report takes of `air_extra`'s word table outside the layers that own one.

    A word index only means something against a window the decode proved, and taking the table is
    the step that makes such an index possible -- including through an alias, which is why this
    check reads the take and not the index. A chain whose member on the table is `len` cannot
    reach a word and is exempt; anything else counts, words and slices alike. The function
    allowlist is reconciled both ways: a function that stops taking the table must leave it, or a
    line reads as a live exception after the exception ended.
    """
    record = source_set.record
    # A member fact's base span is exact, so `....items` and a `len` read on it pair up; a direct
    # `sema.air_extra.items.len` is that pair and needs no entry.
    length_bases = {
        tuple(sorted(fact["base"].items()))
        for fact in expressions.of_kind(whole, "member")
        if expressions.text(fact["name"]) == "len"
    }
    # An index fact's base span is the take it indexes, so one lookup says whether the table is
    # word-addressable at this take and whether the access is a single word or a slice.
    accesses = {}
    for fact in expressions.of_kind(whole, "index"):
        accesses.setdefault(tuple(sorted(fact["base"].items())), []).append(fact["is_slice"])
    takes = []
    for fact in expressions.of_kind(whole, "member"):
        if expressions.text(fact["name"]) != "items":
            continue
        if not expressions.text(fact["base"]).endswith("air_extra"):
            continue
        take = tuple(sorted(fact["span"].items()))
        if take in length_bases:
            continue
        path, line = source_set.origin(fact["span"]["start"])
        function = enclosing_function(record, fact["span"]["start"])
        function_name = function["name"] if function else "<file>"
        takes.append((fact, take, path, line, function_name))
    problems = []
    for _fact, take, path, line, function_name in takes:
        if path.name in RAW_EXTRA_FILES:
            continue
        if (path.name, function_name) in RAW_EXTRA_FUNCTIONS:
            continue
        reads = accesses.get(take, [])
        if any(is_slice for is_slice in reads):
            what = "takes a slice of air_extra, no window proves it"
        elif reads:
            what = "reads a word of air_extra by offset, no window proves it"
        else:
            what = "takes air_extra's word table, no window proves it"
        problems.append(f"{path.name}:{line}: {what}")
    seen = {(path.name, function_name) for _fact, _take, path, _line, function_name in takes}
    for path, function_name in sorted(set(RAW_EXTRA_FUNCTIONS) - seen):
        problems.append(
            f"{path}: allowlisted function {function_name} no longer takes air_extra's table"
        )
    return problems


def data_reader_problems(source_set):
    """Report takes of the instruction table's `Data` column outside the layers that own one.

    The column is an untagged union: which member is live is a property of the tag, stated once by
    `InstSchema.rows`. A take is the step that makes the member nameable, and an upper layer that
    takes it pairs a member with a tag beside the schema; `InstView.dataAs` asserts the caller's
    form against the row. The file allowlist is reconciled both ways: a layer that stops taking the
    column must leave it, or a line reads as a live exception after the exception ended.
    """
    expressions = Expressions(source_set.record, source_set.source)
    whole = source_set.source.whole()
    calls = [
        fact for fact in expressions.of_kind(whole, "call")
        if expressions.text(fact["name"]) == "items"
    ]
    problems = []
    seen = set()
    for fact in expressions.of_kind(whole, "member"):
        if expressions.text(fact["name"]) != "items":
            continue
        if not expressions.text(fact["base"]).endswith("air_instructions"):
            continue
        # The member fact ends at the callee name; the call beside it carries the field argument
        # that says which column this take reads. A take of `.tag` is the `tagOf` shape, not this
        # rule's subject.
        call = next((c for c in calls if c["span"]["start"] == fact["name"]["start"]), None)
        if call is None or expressions.parts(call) != [".data"]:
            continue
        path, line = source_set.origin(fact["span"]["start"])
        seen.add(path.name)
        if path.name in DATA_COLUMN_FILES:
            continue
        function = enclosing_function(source_set.record, fact["span"]["start"])
        function_name = function["name"] if function else "<file>"
        problems.append(
            f"{path.name}:{line}: {function_name}() takes air_instructions' data column, "
            f"the schema names the member: use {DATA_READER}"
        )
    for name in sorted(set(DATA_COLUMN_FILES) - seen):
        problems.append(f"{name}: allowlisted file no longer takes air_instructions' data column")
    return problems


def switch_reader_problems(source_set):
    """Report raw `Air.UnwrappedSwitch` reads in the lowering pass.

    The typed payload proves the whole case table and hands out offset handles; the rewrite path
    rebuilds the table through `AirWriter.appendSwitchPayload`. A raw decode restates the layout
    beside both, so no lowering function is exempt.
    """
    expressions = Expressions(source_set.record, source_set.source)
    whole = source_set.source.whole()
    problems = []
    for fact in expressions.calls_named(whole, "unwrapSwitch"):
        path, line = source_set.origin(fact["span"]["start"])
        function = enclosing_function(source_set.record, fact["span"]["start"])
        function_name = function["name"] if function else "<file>"
        problems.append(
            f"{path.name}:{line}: {function_name}() reads switch cases with unwrapSwitch, "
            f"use payloadAs(.pl_op_switch)"
        )
    return problems


APPEND_INST_LITERAL = re.compile(
    r'^\.\{\.tag=\.(?P<tag>@?"[^"]+"|[A-Za-z_]\w*),'
    r'\.data=\.\{(?P<member>\.?[A-Za-z_]\w*)'
)


def append_inst_problems(source_set, schema_data):
    """Report a literal `appendInst` whose tag and `Data` member disagree.

    Most instructions have a typed appender, but block placeholders, unreachable
    terminators and a few debug/union-tag instructions are still appended from a literal. That
    literal states the tag and the member side by side, and a wrong pair compiles: the operand
    scans then read the member the tag does not activate. Only a literal struct with both fields
    is checked; a computed `data` value has no pair to compare.
    """
    expressions = Expressions(source_set.record, source_set.source)
    whole = source_set.source.whole()
    problems = []
    for fact in expressions.calls_named(whole, "appendInst"):
        parts = expressions.parts(fact)
        if len(parts) != 1 or not parts[0].startswith(".{"):
            continue
        match = APPEND_INST_LITERAL.match(parts[0])
        if match is None:
            continue
        tag = normalize_tag(match.group("tag"))
        member = match.group("member").lstrip(".")
        expected = schema_data.get(tag)
        if expected is None:
            path, line = source_set.origin(fact["span"]["start"])
            function = enclosing_function(source_set.record, fact["span"]["start"])
            function_name = function["name"] if function else "<file>"
            problems.append(
                f"{path.name}:{line}: {function_name}() appends unknown tag {tag} with data {member}"
            )
            continue
        if member != expected:
            path, line = source_set.origin(fact["span"]["start"])
            function = enclosing_function(source_set.record, fact["span"]["start"])
            function_name = function["name"] if function else "<file>"
            problems.append(
                f"{path.name}:{line}: {function_name}() appends {tag} with data {member}, "
                f"schema names {expected}"
            )
    return problems


def payload_reader_problems(source_set, modeled):
    """Report raw reads of an `Air` record and raw takes of `air_extra`.

    On the record side only the raw layer, the decoder and the audit walk may call a raw helper;
    every other call goes through `InstView.payloadAs`, so the member and the record come from one
    row. A call naming a record no payload form models is red too: the schema has to name the
    shape before a consumer may decode it. The table side is `air_extra_problems`.
    """
    record = source_set.record
    text = source_set.source
    expressions = Expressions(record, text)
    whole = text.whole()
    problems = []
    for helper in RAW_HELPERS:
        for fact in expressions.calls_named(whole, helper):
            parts = expressions.parts(fact)
            name = next((part[len("Air."):] for part in parts if part.startswith("Air.")), None)
            if name is None:
                continue
            path, line = source_set.origin(fact["span"]["start"])
            function = enclosing_function(record, fact["span"]["start"])
            function_name = function["name"] if function else "<file>"
            if path.name in RAW_READER_FILES:
                continue
            if name not in modeled:
                problems.append(
                    f"{path.name}:{line}: {function_name}() reads {name} with the raw helper, "
                    f"but no payload form models it: add the form before decoding it"
                )
                continue
            problems.append(
                f"{path.name}:{line}: {function_name}() reads {name} with the raw helper, "
                f"the schema models it: use {DECODER}"
            )
    problems.extend(air_extra_problems(source_set, expressions, whole))
    return problems


def writer_ownership_problems(source_set):
    """Report raw write primitives used outside their writer layers.

    The `Data` column and `air_extra` are read through typed entries above the decode layer; the
    write side has the same shape. `AirWriter` owns the raw primitives and `InstWriter` is its
    typed caller; the reserved-word backfill is the one construction-site exception, pinned by
    function so a new caller cannot inherit it. Every allowed site must still exist.
    """
    expressions = Expressions(source_set.record, source_set.source)
    whole = expressions.source.whole()
    receivers = {
        member["name"]["start"]: expressions.text(member["base"])
        for member in expressions.of_kind(whole, "member")
    }
    problems = []
    for primitive, allowed in WRITER_PRIMITIVE_FILES.items():
        seen = set()
        for fact in call_sites(expressions, source_set.record, primitive):
            if receivers.get(fact["name"]["start"]) == "InstWriter":
                continue
            path, line = source_set.origin(fact["span"]["start"])
            seen.add(path.name)
            if path.name not in allowed:
                problems.append(
                    f"{path.name}:{line}: {primitive}() is a writer primitive, "
                    f"use an AirWriter appender or InstWriter"
                )
        for name in sorted(allowed - seen):
            problems.append(f"{name}: allowed {primitive}() call no longer exists")

    seen_functions = set()
    for fact in call_sites(expressions, source_set.record, WRITE_EXTRA_PRIMITIVE):
        if receivers.get(fact["name"]["start"]) == "InstWriter":
            continue
        path, line = source_set.origin(fact["span"]["start"])
        function = enclosing_function(source_set.record, fact["span"]["start"])
        function_name = function["name"] if function else "<file>"
        key = (path.name, function_name)
        if path.name != "AirWriter.zig" and key not in WRITER_EXTRA_FUNCTIONS:
            problems.append(
                f"{path.name}:{line}: {function_name}() writes an extra word directly; "
                f"reserved placeholders go through InstWriter or a pinned backfill"
            )
        seen_functions.add(key)
    for key in sorted(WRITER_EXTRA_FUNCTIONS - seen_functions):
        problems.append(f"{key[0]}: allowlisted function {key[1]} no longer writes an extra word")
    return problems


def module_dependency_problems(source_set):
    """Report imports that invert the raw/typed module direction.

    The boundary is a property of the modules themselves, not of one call name: a lower layer
    gaining an import of a higher one drags its payload knowledge down with it. Only imports
    between the five modules are judged; upstream imports and the shared leaf helpers stay as the
    source says. Both directions of each required edge are checked, so a layer that stops using a
    dependency does not leave a stale claim in this table.
    """
    expressions = Expressions(source_set.record, source_set.source)
    imports = {}
    for fact in expressions.of_kind(expressions.source.whole(), "call"):
        if expressions.text(fact["name"]) != "@import":
            continue
        parts = expressions.parts(fact)
        if len(parts) != 1:
            continue
        target = Path(parts[0].strip('"')).name
        if target not in DEPENDENCY_MODULES | DEPENDENCY_LEAVES:
            continue
        path, _line = source_set.origin(fact["span"]["start"])
        if path.name in DEPENDENCY_MODULES:
            imports.setdefault(path.name, set()).add(target)

    problems = []
    for importer, expected in REQUIRED_INTERNAL_IMPORTS.items():
        actual = imports.get(importer, set())
        for target in sorted(actual - expected):
            problems.append(f"{importer} imports {target}, inverting the raw/typed direction")
        for target in sorted(expected - actual):
            problems.append(f"{importer} no longer imports {target}, the dependency pin is stale")
    return problems


def main(argv: list[str]) -> int:
    # The two source paths may be overridden for fault injection: a doctored copy has to
    # make this gate name the drift, which is the only evidence the check is live. The
    # walk lockstep gate takes its injections the same way.
    parser_paths = argv
    lower_path = Path(parser_paths[0]) if len(parser_paths) > 0 else Z_LOWER_ZIG
    air_path = Path(parser_paths[1]) if len(parser_paths) > 1 else AIR_ZIG

    try:
        source_set = lowering_sources.load(lower_path)
        source_record = source_set.record
        air_record = load_file(air_path)
        docs = air_tag_docs(air_record)
    except SourceAstError as error:
        print(f"FAIL: {error}", file=sys.stderr)
        return 1
    # The bridge indexes the pass source set as one record, with every span rebased into the
    # concatenation; the expressions reader consumes that record and its matching source text.
    lower_text = source_set.source
    expressions = Expressions(source_record, lower_text)
    schema, schema_payloads, schema_cited = parse_schema(
        expressions, schema_span(lower_text), lower_text
    )
    walk_forms = parse_walk_forms(source_record, lower_text)
    modeled = modeled_records(expressions, source_record, source_set)

    if len(docs) < MIN_TAGS:
        print(f"FAIL: parsed {len(docs)} tags from Air.zig, expected at least {MIN_TAGS}",
              file=sys.stderr)
        return 1
    if len(walk_forms) < MIN_REFLECT_FORMS:
        print(f"FAIL: resolved {len(walk_forms)} form to member mappings, expected at least "
              f"{MIN_REFLECT_FORMS}", file=sys.stderr)
        return 1
    if len(schema) < MIN_TAGS:
        print(f"FAIL: parsed {len(schema)} tags from InstSchema, expected at least {MIN_TAGS}",
              file=sys.stderr)
        return 1

    problems = data_reader_problems(source_set)
    problems.extend(switch_reader_problems(source_set))
    problems.extend(payload_reader_problems(source_set, modeled))
    problems.extend(append_inst_problems(source_set, schema))
    problems.extend(writer_ownership_problems(source_set))
    problems.extend(module_dependency_problems(source_set))
    schema_forms = set(schema.values())
    for form in sorted(set(walk_forms) - schema_forms):
        problems.append(f"{form}: operand walk decodes a form InstSchema never assigns")
    for form, member in sorted(walk_forms.items()):
        if member != form:
            problems.append(f"{form}: operand walk reads {member}, the form names that member")
    for tag in sorted(set(docs) - set(schema)):
        problems.append(f"{tag}: Air.zig declares this tag, InstSchema has no row")
    for tag in sorted(set(schema) - set(docs)):
        problems.append(f"{tag}: InstSchema names a tag Air.zig does not declare")
    for tag, member in schema.items():
        documented = docs.get(tag)
        if documented is not None and documented != member:
            problems.append(f"{tag}: InstSchema says {member}, Air.zig documents {documented}")
        narrow = member in NARROW_MEMBERS
        if documented is None and narrow and not schema_cited[tag]:
            problems.append(f"{tag}: undocumented tag with narrow member {member} carries no "
                            "writer citation")
        if documented is None and not narrow and schema_cited[tag]:
            problems.append(f"{tag}: writer citation on full-width member {member}")
        if documented is not None and schema_cited[tag]:
            problems.append(f"{tag}: writer citation on a row Air.zig documents as {documented}")
    for tag, payload in schema_payloads.items():
        if payload == "data":
            continue
        expected = PAYLOAD_DATA_FORMS.get(payload)
        if expected is None:
            problems.append(f"{tag}: InstSchema names unknown payload form {payload}")
        elif schema[tag] != expected:
            problems.append(f"{tag}: payload form {payload} needs data form {expected}, "
                            f"InstSchema says {schema[tag]}")

    if problems:
        print("FAIL: AIR payload table out of lockstep:")
        for problem in problems:
            print(f"  {problem}")
        return 1
    narrow_rows = sum(1 for member in schema.values() if member in NARROW_MEMBERS)
    print(
        f"air data lockstep OK: tags={len(docs)} narrow={narrow_rows} "
        f"cited={sum(1 for cited in schema_cited.values() if cited)} schema={len(schema)} "
        f"payloads={sum(1 for payload in schema_payloads.values() if payload != 'data')} "
        f"forms={len(walk_forms)} modeled={len(modeled)}"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
