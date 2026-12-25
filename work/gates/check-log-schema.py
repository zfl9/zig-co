#!/usr/bin/env python3
"""Keep the z_lowering debug transcript on one vocabulary.

The pass writes one class of lines that tools parse (failure origins, count events, the
operand walk's diagnostic checks) and one class that only a reader follows. Both are useless if the
event header or the field spelling changes per author, so this gate pins the lexical contract:

  * every `log.debug` line starts with a known kebab-case event and a colon; any other log level
    is rejected;
  * the failure and air-check events put one kebab subject (or `{s}` placeholder) after the colon;
  * every field key is lower snake_case and comes from the declared vocabulary;
  * the promotion vocabulary is closed: `PointerFlow.PromotionReason` members, the `.note` producers and
    `PROMOTION_REASONS` are one set;
  * the debug environment switches stay gone: no `getenv` and no `ZIG_CO_*` in the pass.

The gate reads the format-string literals through the AST bridge, including the `fmt` argument of the
failure and air-check helpers (`decodeAirFmt`, `decodeDrive`, `emittedBody`,
`logViolation`). A key that appears only in a helper's own body is checked there
(`operandWalk` writes `tag=`). Both directions are checked: a declared event or key must still
be printed, and `docs/failure-handling.md` must name exactly the events in `EVENTS`.

The call's own `span` is what bounds the read, not a window of following lines. Reading a window
counted a neighbouring call's format string as this one's: `emittedBody(.exit_pair,
"native_ret={d}", ...)` ends in `});` rather than `);`, so the old window ran on through the two
calls below it and reported 62 helper fields where there are 53. The extra keys were duplicates, so
the vocabulary check could not see the difference -- but a key that only ever appears in the call
*after* a helper would have been accepted here without ever being printed by that helper.

Usage:
    python3 work/gates/check-log-schema.py [--file src/z_lowering.zig] [--doc docs/failure-handling.md]
"""

import argparse
import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "source-ast"))

import lowering_sources  # noqa: E402 (sibling helper, located by its own marker)
from repo import REPO_ROOT  # noqa: E402 (sibling helper, located by its own marker)
from zig_source_ast_client import container_path, innermost_container  # noqa: E402

# Events a reader or a tool may grep for. Failure records are ordinary events here: the
# `failure:` line carries the origin as a field, and `spawn-refusal:` is its own family.
EVENTS = {
    "abi-size-fail",
    "alloc-load",
    "alloc-placement",
    "alloc-escape",
    "call-result-placement",
    "live-across-suspend",
    "drive-expansion-failures",
    "emit",
    "failure",
    "frame-bytes",
    "frame-padding",
    "alloc-promotion",
    "alloc-state-join",
    "locals-placement",
    "operand-walk",
    "param-crossing",
    "param-load",
    "plan",
    "plan-audit-fail",
    "unlowered",
    "rewrite-unmodeled",
    "rollback",
    "air-check",
    "register-value-placement",
    "register-value-load",
    "resume-value-load",
    "ret-location-placement",
    "call-result-load",
    "debug-drop",
    "spill-rewrite",
    "spawn-refusal",
    "body-tree",
    "block-param-load",
    "block-param-placement",
    "walk-unmodeled",
    "resume-value-placement",
    "z-inst-counts",
}
# These events put their subject before the fields: `failure: decode`, `air-check: lowered-z-inst-remaining`.
# A helper may pass the subject through `{s}`; the gate accepts that placeholder and the runtime
# value is covered by the enum that produced it.
SUBJECT_EVENTS = {"abi-size-fail", "failure", "operand-walk", "air-check", "spawn-refusal"}
# The promotion reasons the pass may print. The enum in `z_lowering.zig` and at least one `.note`
# producer must name exactly these; a member the counts cannot print is a dead rule in the schema.
PROMOTION_REASONS = {"crosses_suspend", "address_escape"}
# The enum lives with the shared pointer-flow closure in `PointerFlow.zig`: the file root owns it.
# Anchoring on `PromotionReason` would match a decoy added earlier, so the pattern still requires the
# `enum` body and its `};`; the member scan stays inside that body.
PROMOTION_ENUM = re.compile(r"const PromotionReason = enum \{(.*?)\n\};", re.S)
PROMOTION_MEMBER = re.compile(r"^\s+([a-z_][a-z0-9_]*),$", re.M)
PROMOTION_PRODUCER = re.compile(r"\.note\(\.([a-z_][a-z0-9_]*)\b")
# Every key that may appear in a log format string or a failure helper's `fmt`. Grouped by the
# question the reader asks, not by the line that prints it.
FIELD_KEYS = {
    # identity and instruction position
    "func",
    "body_id",
    "inst",
    "label_id",
    "use_inst",
    "use_tag",
    "candidate_inst",
    "candidate_tag",
    "case_idx",
    "target_inst",
    "payload_kind",
    "payload_offset",
    "anchor",
    "anchor_kind",
    "def",
    "readers",
    "loads",
    "crossing",
    "passing",
    "tag",
    "type_tag",
    "ptr_tag",
    "value_tag",
    "task_ref",
    "z_inst",
    # body extent read back from the AIR tables
    "body_len",
    "depth",
    "cap",
    # failure / air-check
    "reason",
    "name",
    "failure_class",
    "failure_detail",
    "err",
    # counts and phase
    "is_zfn",
    "z_insts",
    "z_yield",
    "z_call",
    "z_task",
    "z_spawn",
    "z_resume",
    "z_cancel",
    "bodies",
    "yield_sites",
    "in_loop_body",
    "complete",
    "audit",
    "failed_expansions",
    "air_len",
    "suspend_points",
    # frame and slot counts
    "pc",
    "params",
    "locals",
    "child",
    # `frame-bytes: total=` is a byte count; placement events use `total` as a count.
    "total",
    "direct",
    "stack",
    "frame",
    "align",
    "tail",
    "arg_count",
    "max_slot_bytes",
    "stack_bytes",
    "frame_bytes",
    "direct_bytes",
    "alloca",
    "alloca_bytes",
    "alloca_align",
    # promotion and placement detail
    "context",
    "existing",
    "incoming",
    "state",
    "kind",
    "also_reason",
    # verification positions
    "def_pos",
    "use_pos",
    "def_block",
    "pos",
    "block",
    # shared-exit check: the two native returns, an unexpected return spelling, and the labels
    # they follow
    "native_ret",
    "done_label",
    "yield_label",
    "ret_pos",
    "ret_tag",
}
# The failure and air-check helpers whose `fmt` argument reaches a log line. The key check has to
# read their call sites because the log literal lives in the helper, not at the call.
#
# Every one of them takes `(subject, fmt, args)`: the first argument is the origin string or the
# violation enum, and the format is the second. A call site is therefore read at argument index 1,
# never at "the first literal", because `logViolation(.x, "a={d}", ...)` and
# `emittedBody(.y, "b={d}", ...)` both put an enum first.
#
# The value is the owner container of the declaration (`Failure` for the decl-literal helpers,
# `None` for the file-scope air-check helper). Calls are matched by their receiver form and
# declaring file as well as the callee name: a method named `emittedBody` on another owner is a
# different declaration and must not be mistaken for the failure helper call.
FMT_HELPERS = {
    "decodeAirFmt": "Failure",
    "decodeDrive": "Failure",
    "emittedBody": "Failure",
    "logViolation": None,
}
FMT_ARGUMENT = 1
LOG_CALLEES = ("debug",)
OTHER_LOG_CALLEES = ("err", "info", "warn")
# A key starts a word, so the byte before it is anything but an identifier byte. Anchoring on `^`
# or whitespace was not enough: in a literal run joined by `++` the next token's first key follows a
# `"` (`... total={d} " ++ "align={d}"`), and that key was silently dropped.
KEY_RE = re.compile(r"(?<![A-Za-z0-9_])([a-z][a-z0-9_]*)=")
KEBAB_RE = re.compile(r"^[a-z][a-z0-9-]*$")
SUBJECT_RE = re.compile(r"^(?:[a-z][a-z0-9-]*|\{s\})$")
SNAKE_RE = re.compile(r"^[a-z][a-z0-9_]*$")


def literal_text(source, run):
    """Return one literal run's text, quotes included, or None when the argument had no literal.

    The index publishes the span of the literal tokens as written. Whether a `\\n` means a newline
    is a decoding question this gate does not ask -- it matches keys and event headers, which are
    plain text in every producer -- so the text stays raw.
    """
    if run["span"]["end"] <= run["span"]["start"]:
        return None
    return source.slice(run["span"])


def keys_in(text):
    """Return the field keys in one literal run, quotes and `++` seams included.

    The delimiters are not stripped: a run may hold several literal tokens joined by `++`
    (`"frame-bytes: ... total={d} " ++ "align={d}"`), so cutting the first and last character would
    drop a key from the second token. `KEY_RE` only needs its key to be preceded by a non-word byte,
    and `"` and the seam both are one.
    """
    return KEY_RE.findall(text)


def call_facts(record):
    """Return every named call fact that is not a declaration's parameter list.

    Two filters, both read off the index rather than guessed from text:

      * an unnamed group (`.{...}`, `[1..2]`) has an empty `name`; it is a bracket pair, not a call.
      * a function declaration's parameter list lexes as `name(`, so the index reports the same
        shape as a call site. `functions[].span` starts at the declaration's own `fn`, so a fact
        beginning inside one that also covers its opening paren is the declaration, and its
        arguments are parameter types rather than values.
    """
    declarations = {
        (function["span"]["start"], function["body_span"]["start"]) for function in record["functions"]
    }
    facts = []
    for fact in record["token_facts"]:
        if fact["kind"] != "call" or fact["name"]["end"] <= fact["name"]["start"]:
            continue
        # A declaration's parameter group opens at its `fn` keyword: the fact starts at the name,
        # which is inside the function's span and before its body.
        if any(
            start <= fact["span"]["start"] and fact["span"]["start"] < body_start
            for start, body_start in declarations
        ):
            continue
        facts.append(fact)
    return facts


def line_of(source, offset):
    """Return the 1-based line of a byte offset."""
    return source.line_of(offset)


def check_events(record, source, problems):
    """Read the event header and keys off each log call's format argument."""
    events = 0
    seen_events = set()
    seen_keys = set()
    for fact in call_facts(record):
        callee = source.collapsed(fact["name"])
        line_no = line_of(source, fact["span"]["start"])
        if callee in OTHER_LOG_CALLEES:
            problems.append(f"{line_no}: log.{callee} is not allowed; the pass logs only through log.debug")
            continue
        if callee not in LOG_CALLEES:
            continue
        if not fact["arg_literals"]:
            problems.append(f"{line_no}: log call without a literal format string")
            continue
        literal = literal_text(source, fact["arg_literals"][0])
        if literal is None:
            problems.append(f"{line_no}: log call without a literal format string")
            continue
        unquoted = literal[1:-1] if literal.startswith('"') else literal
        if ":" not in unquoted:
            problems.append(f"{line_no}: log line `{unquoted[:60]}` has no `event:` header")
            continue
        event = unquoted.split(":", 1)[0]
        if event not in EVENTS:
            problems.append(f"{line_no}: unknown log event `{event}` (add it to EVENTS and the live table)")
            continue
        if not KEBAB_RE.match(event):
            problems.append(f"{line_no}: event `{event}` is not lower kebab-case")
            continue
        if event in SUBJECT_EVENTS:
            payload = unquoted.split(":", 1)[1].strip()
            subject = payload.split(None, 1)[0] if payload else ""
            if not SUBJECT_RE.match(subject):
                problems.append(f"{line_no}: `{event}` needs a kebab subject or `{{s}}` after the colon")
                continue
        events += 1
        seen_events.add(event)
        for key in keys_in(literal):
            seen_keys.add(key)
            if key not in FIELD_KEYS:
                problems.append(f"{line_no}: unknown field key `{key}` in `{event}`")
            elif not SNAKE_RE.match(key):
                problems.append(f"{line_no}: field key `{key}` is not lower snake_case")
    return events, seen_events, seen_keys


def helper_declaration_files(record, source, problems):
    """Map each registered helper name to the file that declares it under its expected owner."""
    files = {}
    for name, owner in FMT_HELPERS.items():
        matches = []
        for function in record["functions"]:
            if function["name"] != name:
                continue
            container = innermost_container(record, function["span"])
            container_name = container_path(record, container) if container is not None else None
            if container_name != owner:
                continue
            matches.append(source.origin(function["span"]["start"])[0].name)
        if len(matches) != 1:
            problems.append(
                f"`{name}` helper declaration under owner {owner!r} is not unique "
                f"({len(matches)} match(es)); update this gate"
            )
            continue
        files[name] = matches[0]
    return files


def helper_call_facts(record, source, declaration_files):
    """Yield call facts that target one of the registered format helpers."""
    member_bases = {}
    for fact in record["token_facts"]:
        if fact["kind"] != "member":
            continue
        member_bases[(fact["name"]["start"], fact["name"]["end"])] = source.collapsed(fact["base"])
    for fact in call_facts(record):
        helper = source.collapsed(fact["name"])
        if helper not in FMT_HELPERS:
            continue
        owner = FMT_HELPERS[helper]
        base = member_bases.get((fact["name"]["start"], fact["name"]["end"]))
        if base is None:
            # A bare call is the same-file local/helper form; it targets this helper only in the
            # file that declares it.
            if source.origin(fact["span"]["start"])[0].name != declaration_files.get(helper):
                continue
        elif base == "":
            # A decl literal `.name(...)` is how the Failure helpers are called.
            if owner != "Failure":
                continue
        elif owner != "Failure" or not (base == "Failure" or base.endswith(".Failure")):
            continue
        yield fact, helper


def check_helper_formats(record, source, problems):
    """Read the format argument of every failure/air-check helper call site."""
    checked = 0
    seen_keys = set()
    declaration_files = helper_declaration_files(record, source, problems)
    for fact, helper in helper_call_facts(record, source, declaration_files):
        line_no = line_of(source, fact["span"]["start"])
        if len(fact["arg_literals"]) <= FMT_ARGUMENT:
            problems.append(f"{line_no}: `{helper}` is called without its format argument")
            continue
        literal = literal_text(source, fact["arg_literals"][FMT_ARGUMENT])
        if literal is None:
            problems.append(f"{line_no}: `{helper}` format argument is not a literal")
            continue
        for key in keys_in(literal):
            checked += 1
            seen_keys.add(key)
            if key not in FIELD_KEYS:
                problems.append(f"{line_no}: unknown helper field key `{key}` in `{helper}`")
            elif not SNAKE_RE.match(key):
                problems.append(f"{line_no}: helper field key `{key}` is not lower snake_case")
    return checked, seen_keys


def check_promotion_reasons(text, problems):
    """The declared reasons, their producers and the vocabulary must be one set.

    A member with no producer is a name the counts can never print, and a producer outside the
    vocabulary is a reason no reader of the schema was told about.
    """
    match = PROMOTION_ENUM.search(text)
    if match is None:
        problems.append("`PointerFlow.PromotionReason` enum not found; the promotion vocabulary cannot be checked")
        return 0
    members = set(PROMOTION_MEMBER.findall(match.group(1)))
    producers = set(PROMOTION_PRODUCER.findall(text))
    for name in sorted(members - producers):
        problems.append(f"promotion reason `{name}` is declared but no `.note` call produces it")
    for name in sorted(producers - members):
        problems.append(f"promotion reason `{name}` is produced but not declared in `PointerFlow.PromotionReason`")
    for name in sorted(members ^ PROMOTION_REASONS):
        problems.append(f"promotion reason `{name}` is not in `PROMOTION_REASONS`")
    return len(members)


def check_doc_table(path, problems):
    """The reader-facing log table and `EVENTS` must be one set.

    The table is the half of the contract a reader follows; an event that exists only in code
    cannot be found there, and a documented row without a producer is a promise nobody keeps.
    The markers keep the extraction on the table itself, so prose before or after it cannot
    contribute tokens and a heading edit cannot move the boundary.
    """
    begin = "<!-- log-schema-table: begin -->"
    end = "<!-- log-schema-table: end -->"
    text = path.read_text()
    start = text.find(begin)
    stop = text.find(end, start + 1) if start >= 0 else -1
    if start < 0 or stop < 0:
        problems.append(f"`log-schema-table` markers not found in {path.name}")
        return 0
    section = text[start + len(begin):stop]
    documented = set(re.findall(r"`([a-z][a-z0-9-]*):", section))
    for name in sorted(EVENTS - documented):
        problems.append(f"event `{name}` is in EVENTS but not documented in {path.name}")
    for name in sorted(documented - EVENTS):
        problems.append(f"event `{name}` is documented in {path.name} but not in EVENTS")
    return len(documented)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--file", default=str(REPO_ROOT / "src" / "z_lowering.zig"))
    parser.add_argument("--doc", default=str(REPO_ROOT / "docs" / "failure-handling.md"))
    args = parser.parse_args()

    path = Path(args.file)
    source_set = lowering_sources.load(path)
    record = source_set.record
    source = source_set.source
    text = source.text
    problems: list[str] = []

    # The user's rule: the pass keeps one scoped log, not a collection of ad-hoc switches.
    for needle in ("getenv", "ZIG_CO_"):
        if needle in text:
            problems.append(f"`{needle}` is back in {path.name}; the debug switches were removed on purpose")

    events, seen_events, seen_keys = check_events(record, source, problems)
    fields, helper_keys = check_helper_formats(record, source, problems)
    seen_keys |= helper_keys
    for event in sorted(EVENTS - seen_events):
        problems.append(f"event `{event}` is in EVENTS but no log line emits it")
    for key in sorted(FIELD_KEYS - seen_keys):
        problems.append(f"field key `{key}` is in FIELD_KEYS but no log line prints it")
    reasons = check_promotion_reasons(text, problems)
    check_doc_table(Path(args.doc), problems)

    if problems:
        for problem in problems:
            print(problem)
        print(f"log schema: FAIL  {len(problems)} problem(s), {events} event line(s), {fields} helper field(s)")
        return 1
    print(f"log schema: OK  {events} event line(s), {fields} helper field(s), {len(EVENTS)} event names, {reasons} promotion reasons")
    return 0


if __name__ == "__main__":
    sys.exit(main())
