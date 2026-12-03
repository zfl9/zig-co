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

Three checks:
  tag_shape: the tag set parsed from Air.zig and `InstSchema.rows` must each answer MIN_TAGS, and
      the walk must expose MIN_REFLECT_FORMS form arms (a failing parse must be loud, not a clean
      sweep over an empty set);
  schema_agreement: every `Air.Inst.Tag` has exactly one row, its `DataForm` agrees with Air.zig's
      doc, the operand walk's form decode reads each reflected form's own member, and a row's
      optional `PayloadForm` names the form its `DataForm` can carry. The row is what consumers
      decode through, so a drift here is the silent wrong-member read the other checks exist to
      prevent.
  writer_citations: a row whose member is narrower than the full payload carries a `// writer:`
      citation exactly when Air.zig documents nothing for that tag. For a narrow member the row is
      the only statement of the window's width, and a wrong row widens the scans into the slot's
      leftovers; a citation on a row Air.zig documents is a second ledger nobody reconciles.
"""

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

    problems = []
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
        f"forms={len(walk_forms)}"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
