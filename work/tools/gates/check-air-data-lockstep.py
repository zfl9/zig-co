#!/usr/bin/env python3
"""Lockstep check for the AIR payload window table in z_lowering.zig.

The reference scans in z_lowering.zig may only read the bytes the active `Air.Inst.Data` member
occupies. Which member a tag activates is upstream's own statement: every tag documents it in
Air.zig ("Uses the `X` field."). Two tables in z_lowering.zig restate the narrow part of
that mapping: PayloadWindow.narrow follows the docs, PayloadWindow.code_cited follows
the writer where docs are absent. This gate re-derives the mapping from
Air.zig, compares it with the table, and compares both with the member the operand walk consults.

Two independent statements have to agree, because either one alone can go stale:
  * the tag's documentation (upstream) - a doc that drifted from the writer would silently
    narrow the window and hide a real miss;
  * the operand walk's arm (this fork) - an arm walking a member the writer does not use means the
    pass is looking at the wrong bytes.
Disagreement is a red gate, never a quiet default.

Checks are named for what they verify (rule numbers stay out: no new designations).

Five checks:
  tag_shape: the tag set parsed from Air.zig must match the pinned shape (a failing
      parse must be loud);
  doc_table: every tag documented with a narrow member must appear in the override
      table, with that member, and no other tag may be overridden;
  walker_agreement: for every overridden tag, the operand walk's first member reference
      must be the same member;
  cited_rows: every code-cited row must name a narrow member, must stay undocumented
      (the doc table owns documented tags), must carry its writer-site comment, and a
      present walker arm must agree;
  schema_agreement: the single tag -> Data-member table (`InstSchema.rows`) must name every
      tag, and its form must agree with Air.zig's doc, the operand walk's arm and the cited rows.
      A row's optional payload form must be the form its Data member can carry. This is the table
      consumers decode through, so a drift here is the silent wrong-member read the other checks
      exist to prevent.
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

# Members narrower than `PayloadWindow.bytes`: those are the only tags whose window changes, so
# they are the only ones the table has to name. The sizes themselves are computed by the compiler
# (`@sizeOf(@FieldType(...))`), never copied here.
NARROW_MEMBERS = {"no_op": 0, "un_op": 4, "ty": 4, "repeat": 4}

# Pinned shape of the two parsed sources: a changed upstream or a broken parse has to fail loudly
# instead of reporting a clean sweep over an empty set.
MIN_TAGS = 200
MIN_MAPPED_TAGS = 100

# The override rows name a member with a string literal and a tag with a (possibly quoted)
# enum literal, so the strings are read back out of the literal tokens themselves.
STRING_LITERAL_RE = re.compile(r'^"([a-z_0-9]*)"$')
# The receiver every visit arm indexes: the walk reads the active Data member off the
# instruction's data union, never off a copy of it.
VISIT_RECEIVER = "datas[@intFromEnum(idx)]"
DOC_TABLE = "const narrow = "
CITED_TABLE = "const code_cited = "
WINDOW_TABLES_END = "const table = "
SCHEMA_ROWS = "const rows = "
SCHEMA_ENTRIES = "const data_entries: [TagSets.count]DataForm"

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
    "ty_pl_aggregate": "ty_pl",
    "ty_pl_asm": "ty_pl",
    "ty_pl_shuffle_one": "ty_pl",
    "ty_pl_shuffle_two": "ty_pl",
    "ty_pl_block": "ty_pl",
    "ty_pl_dbg_inline_block": "ty_pl",
    "pl_op_cond_br": "pl_op",
    "pl_op_try": "pl_op",
    "pl_op_switch": "pl_op",
}


def split_tables(source):
    """Return the (doc-table, cited-table) spans, in declaration order."""
    doc_span = table_span(source, DOC_TABLE, CITED_TABLE)
    cited_span = table_span(source, CITED_TABLE, WINDOW_TABLES_END)
    if doc_span["end"] > cited_span["start"]:
        sys.exit("FAIL: window tables out of declaration order in z_lowering.zig")
    return doc_span, cited_span


def normalize_tag(token):
    token = token.strip()
    if token.startswith("."):
        token = token[1:]
    return token[2:-1] if token.startswith('@"') else token


def table_span(source, start_marker, end_marker):
    """Return the span between two declarations, which is where a window table's rows live.

    The offsets come from `SourceText.index`, which searches the raw bytes: a marker found in the
    decoded string would give a character offset, and every span handed to this gate is a byte
    offset.
    """
    start = source.index(start_marker)
    end = source.index(end_marker, start)
    if end <= start:
        sys.exit(f"FAIL: {start_marker} does not precede {end_marker} in z_lowering.zig")
    return {"start": start, "end": end}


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


def parse_schema(expressions, span):
    """Return ({tag: data form}, {tag: payload form}) from `InstSchema.rows`.

    A row is a struct literal with `tag` and `data_form`; a fixed extra record adds `payload_form`,
    while a row whose payload is the `Data` member alone leaves it defaulted. The form names are the
    `Air.Inst.Data`/`InstSchema.PayloadForm` members, so they compare with the doc/walk members
    as-is. Duplicate tags fail here: the compile-time audit also rejects them, but a gate that
    silently kept the last row would hide the drift.
    """
    forms = {}
    payloads = {}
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
    return forms, payloads


def parse_overrides(expressions, span):
    """Return {tag: member} from one override table's rows.

    A row is a struct literal, so the rows are the literals inside the table and their
    designators are the row's own: a line of prose that looks like a row, or a row missing a
    member, cannot pass for one.
    """
    overrides = {}
    for fact in expressions.of_kind(span, "struct_literal"):
        values = dict(zip(expressions.names(fact["parts"]),
                          [expressions.text(value) for value in fact["values"]]))
        if set(values) != {"tag", "member"}:
            sys.exit(f"FAIL: window table row designs {sorted(values)}, expected tag and member")
        tag = normalize_tag(values["tag"])
        if not tag:
            sys.exit("FAIL: window table row names no tag")
        member_match = STRING_LITERAL_RE.match(values["member"])
        if member_match is None:
            sys.exit(f"FAIL: window table row for {tag} names member {values['member']!r} "
                     "as something other than a plain string")
        if tag in overrides:
            sys.exit(f"FAIL: tag {tag} appears twice in the override table")
        overrides[tag] = member_match.group(1)
    return overrides


def parse_walk_members(record, source):
    """Return {tag: member} from the AST-bounded visit() switch.

    An arm's member is a member read off the instruction's data union, which the expression
    facts carry as a span. A prong reading two different members of that union is a shape
    this mapping cannot express, so it fails instead of quietly taking the first.
    """
    expressions = Expressions(record, source)
    functions = [function for function in record["functions"] if function["name"] == "visit"]
    if len(functions) != 1:
        sys.exit(f"FAIL: expected one visit function, found {len(functions)}")

    visit_id = functions[0]["id"]
    switches = [switch for switch in record["switches"] if switch["function"] == visit_id]
    if not switches:
        sys.exit("FAIL: visit function has no indexed switch")

    def label_count(switch):
        return sum(len(case["labels"]) for case in switch["cases"])

    switch = max(switches, key=label_count)
    members = {}
    for case in switch["cases"]:
        target = case["target_span"]
        reads = expressions.members_on(target, VISIT_RECEIVER)
        names = sorted(set(expressions.names([read["name"] for read in reads])))
        if not names:
            continue
        if len(names) > 1:
            sys.exit(f"FAIL: one visit prong reads several members: {', '.join(names)}")
        for label in case["labels"]:
            tag = normalize_tag(label)
            if tag in members:
                sys.exit(f"FAIL: tag {tag} appears in multiple visit prongs")
            members[tag] = names[0]
    return members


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
    doc_span, cited_span = split_tables(lower_text)
    overrides = parse_overrides(expressions, doc_span)
    cited = parse_overrides(expressions, cited_span)
    schema, schema_payloads = parse_schema(expressions, schema_span(lower_text))
    arms = parse_walk_members(source_record, lower_text)

    if len(docs) < MIN_TAGS:
        print(f"FAIL: parsed {len(docs)} tags from Air.zig, expected at least {MIN_TAGS}",
              file=sys.stderr)
        return 1
    if len(arms) < MIN_MAPPED_TAGS:
        print(f"FAIL: resolved {len(arms)} tag to member mappings, expected at least "
              f"{MIN_MAPPED_TAGS}", file=sys.stderr)
        return 1
    if len(schema) < MIN_TAGS:
        print(f"FAIL: parsed {len(schema)} tags from InstSchema, expected at least {MIN_TAGS}",
              file=sys.stderr)
        return 1

    expected = {tag: member for tag, member in docs.items() if member in NARROW_MEMBERS}
    problems = []
    for tag in sorted(set(arms) - set(docs)):
        problems.append(f"{tag}: operand walk parsed a key that is not an Air.Inst.Tag")
    for tag, member in expected.items():
        got = overrides.get(tag)
        if got is None:
            problems.append(f"{tag}: documented with narrow member {member}, missing from the override table")
        elif got != member:
            problems.append(f"{tag}: table says {got}, Air.zig documents {member}")
    for tag, member in overrides.items():
        if tag not in docs:
            problems.append(f"{tag}: override for a tag Air.zig does not declare")
        elif docs[tag] != member:
            problems.append(f"{tag}: override says {member}, Air.zig documents {docs[tag]}")
    for tag, member in expected.items():
        walked = arms.get(tag)
        if walked is not None and walked != member:
            problems.append(f"{tag}: operand walk reads {walked}, Air.zig documents {member}")
    for tag, member in cited.items():
        if tag not in docs:
            problems.append(f"{tag}: cited row for a tag Air.zig does not declare")
        elif docs[tag] is not None:
            problems.append(f"{tag}: cited row duplicates the doc table (docs say {docs[tag]})")
        if member not in NARROW_MEMBERS:
            problems.append(f"{tag}: cited member {member} is not narrower than the payload")
        walked = arms.get(tag)
        if walked is not None and walked != member:
            problems.append(f"{tag}: operand walk reads {walked}, cited row says {member}")
    for tag in sorted(set(docs) - set(schema)):
        problems.append(f"{tag}: Air.zig declares this tag, InstSchema has no row")
    for tag in sorted(set(schema) - set(docs)):
        problems.append(f"{tag}: InstSchema names a tag Air.zig does not declare")
    for tag, member in schema.items():
        documented = docs.get(tag)
        if documented is not None and documented != member:
            problems.append(f"{tag}: InstSchema says {member}, Air.zig documents {documented}")
        walked = arms.get(tag)
        if walked is not None and walked != member:
            problems.append(f"{tag}: InstSchema says {member}, operand walk reads {walked}")
        cited_member = cited.get(tag)
        if cited_member is not None and cited_member != member:
            problems.append(f"{tag}: InstSchema says {member}, cited row says {cited_member}")
    for tag, payload in schema_payloads.items():
        if payload == "data":
            continue
        expected = PAYLOAD_DATA_FORMS.get(payload)
        if expected is None:
            problems.append(f"{tag}: InstSchema names unknown payload form {payload}")
        elif schema[tag] != expected:
            problems.append(f"{tag}: payload form {payload} needs data form {expected}, "
                            f"InstSchema says {schema[tag]}")
    # A writer-site citation is a trailing comment, so it stays a line check, but the rows
    # it belongs to come from the table: every row must carry one, and the counts say so.
    cited_text = lower_text.slice(cited_span)
    cited_with_writer = sum(1 for line in cited_text.splitlines() if "writer:" in line)
    if cited_with_writer != len(cited):
        problems.append(f"cited table: {len(cited)} rows, {cited_with_writer} carry a "
                        "writer-site comment")

    if problems:
        print("FAIL: AIR payload window table out of lockstep:")
        for problem in problems:
            print(f"  {problem}")
        return 1
    print(
        f"air data lockstep OK: tags={len(docs)} narrow={len(expected)} overrides={len(overrides)} "
        f"cited={len(cited)} schema={len(schema)} payloads="
        f"{sum(1 for payload in schema_payloads.values() if payload != 'data')} arms={len(arms)}"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
