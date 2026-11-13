#!/usr/bin/env python3
"""Keep the z_lowering debug transcript on one vocabulary.

The pass writes one class of lines that tools parse (failure origins, count events, the
operand walk's always-on error) and one class that only a reader follows. Both are useless if the
event header or the field spelling changes per author, so this gate pins the lexical contract:

  * every `log.debug`/`log.err` line starts with a known kebab-case event and a colon;
  * the failure and self-check events put one kebab subject (or `{s}` placeholder) after the colon;
  * every field key is lower snake_case and comes from the declared vocabulary;
  * the promotion vocabulary is closed: `LocalAddress.PromotionReason` members, the `.note` producers and
    `PROMOTION_REASONS` are one set;
  * the debug environment switches stay gone: no `getenv` and no `ZIG_CO_*` in the pass.

The gate reads the format-string literals, including the `fmt` argument of the failure and self-check
helpers (`decodeAirFailureFmt`, `decodeDriveFailure`, `emittedBodyFailure`, `logLoweredAirViolation`).
A key that appears only in a helper's own body is checked there (`instructionFailure` writes `tag=`).
Both directions are checked: a declared event or key must still be printed, and
`docs/failure-handling.md` must name exactly the events in `EVENTS`.

Usage:
    python3 work/tools/gates/check-log-schema.py [--file src/z_lowering.zig] [--doc docs/failure-handling.md]
"""

import argparse
import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from repo import REPO_ROOT  # noqa: E402 (sibling helper, located by its own marker)

# Events a reader or a tool may grep for. Failure records are ordinary events here: the
# `failure:` line carries the origin as a field, and `spawn-refusal:` is its own family.
EVENTS = {
    "abi-size-fail",
    "alloc-placement",
    "call-result-placement",
    "live-across-suspend",
    "drive-expansion-failures",
    "emit",
    "failure",
    "frame-bytes",
    "frame-padding",
    "local-promotion",
    "local-promotion-also",
    "local-state-join",
    "locals-placement",
    "operand-walk-miss",
    "param-cleanup-load",
    "param-root-set",
    "plan",
    "plan-audit-fail",
    "unlowered",
    "rewrite-unmodeled",
    "rollback",
    "self-check",
    "loop-switch-placement",
    "spills-placement",
    "spill-rewrite",
    "spawn-refusal",
    "store-of-alloc",
    "body-tree",
    "value-container-placement",
    "verify-operand",
    "verify-dominance",
    "verify-store",
    "walk-unmodeled",
    "resume-value-placement",
    "z-inst-counts",
}
# These events put their subject before the fields: `failure: decode`, `self-check: unlowered-z-inst`.
# A helper may pass the subject through `{s}`; the gate accepts that placeholder and the runtime
# value is covered by the enum that produced it.
SUBJECT_EVENTS = {"abi-size-fail", "failure", "self-check", "spawn-refusal"}
# The promotion reasons the pass may print. The enum in `z_lowering.zig` and at least one `.note`
# producer must name exactly these; a member the counts cannot print is a dead rule in the schema.
PROMOTION_REASONS = {"crosses_suspend", "address_escape"}
# The enum is a member of the `LocalAddress` namespace, so the pattern starts at that declaration and
# requires the enum inside it. Anchoring at the bare `const PromotionReason = enum {` would match
# whichever declaration of that name comes first in the file, so a namespace added earlier -- or a
# decoy someone writes while debugging -- would silence the vocabulary check while the real enum
# drifted. The closing brace is matched by indentation because the namespace's own `};` follows it.
PROMOTION_ENUM = re.compile(
    r"const LocalAddress = struct \{.*?\n    const PromotionReason = enum \{(.*?)\n    \};",
    re.S,
)
PROMOTION_MEMBER = re.compile(r"^\s{8}([a-z_][a-z0-9_]*),$", re.M)
PROMOTION_PRODUCER = re.compile(r"\.note\(\.([a-z_][a-z0-9_]*)\b")
# Every key that may appear in a log format string or a failure helper's `fmt`. Grouped by the
# question the reader asks, not by the line that prints it.
FIELD_KEYS = {
    # identity and instruction position
    "func",
    "body_id",
    "inst",
    "use_inst",
    "use_tag",
    "candidate_inst",
    "candidate_tag",
    "target_inst",
    "payload_offset",
    "anchor",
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
    # failure / self-check
    "reason",
    "failure_class",
    "failure_detail",
    "err",
    # counts and phase
    "is_zfn",
    "z_insts",
    "z_yield",
    "z_call",
    "z_spawn",
    "z_resume",
    "z_cancel",
    "z_task",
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
    "spills",
    "child",
    # `frame-bytes: total=` is a byte count; placement events use `total` as a count.
    "total",
    "direct",
    "stack",
    "frame",
    "off_frame",
    "align",
    "tail",
    "arg_count",
    "frame_slots",
    "max_slot_bytes",
    "stack_bytes",
    "frame_bytes",
    "direct_bytes",
    # promotion and placement detail
    "context",
    "also_reason",
    "existing",
    "incoming",
    "kind",
    # parameter-load placement: one cycle reader's drive roots, one cleanup entry's shared load,
    # and the chosen placement
    "container",
    "reader",
    "reader_count",
    "roots",
    "entry",
    "placement",
    "param_inst",
    "first_inst",
    # verification positions
    "def_pos",
    "use_pos",
    "def_block",
    "use_block",
    "pos",
    "block",
    # shared-exit check: the two native returns and the labels they follow
    "native_ret",
    "done_label",
    "yield_label",
    "ret_pos",
}
# The failure and self-check helpers whose `fmt` argument reaches a log line. The key check has to
# read their call sites because the log literal lives in the helper, not at the call.
FMT_HELPERS = ("decodeAirFailureFmt", "decodeDriveFailure", "emittedBodyFailure", "logLoweredAirViolation")
# These helpers take only the field format after the enum/token, so the first literal in the call is
# the format; the decoders name the failure origin first.
FMT_FIRST_HELPERS = {"emittedBodyFailure", "logLoweredAirViolation"}
LOG_START = re.compile(r"\blog\.(?:debug|err|info|warn)\(")
STRING_LIT = re.compile(r'"((?:[^"\\]|\\.)*)"')
KEY_RE = re.compile(r"(?:^|\s)([a-z][a-z0-9_]*)=")
KEBAB_RE = re.compile(r"^[a-z][a-z0-9-]*$")
SUBJECT_RE = re.compile(r"^(?:[a-z][a-z0-9-]*|\{s\})$")
SNAKE_RE = re.compile(r"^[a-z][a-z0-9_]*$")


def call_text(lines, start):
    """The text from `start` through the first `);`, bounded so a malformed file is reportable."""
    parts = []
    for i in range(start, min(start + 12, len(lines))):
        parts.append(lines[i])
        if ");" in lines[i]:
            break
    return "\n".join(parts)


def check_keys(literals, event, line_no, problems):
    seen = set()
    for part in literals:
        for key in KEY_RE.findall(part):
            seen.add(key)
            if key not in FIELD_KEYS:
                problems.append(f"{line_no}: unknown field key `{key}` in `{event}`")
            elif not SNAKE_RE.match(key):
                problems.append(f"{line_no}: field key `{key}` is not lower snake_case")
    return seen


def check_events(lines, problems):
    events = 0
    seen_events = set()
    seen_keys = set()
    for i, line in enumerate(lines):
        if not LOG_START.search(line):
            continue
        text = call_text(lines, i)
        literals = STRING_LIT.findall(text)
        literal = literals[0] if literals else None
        if literal is None:
            problems.append(f"{i + 1}: log call without a literal format string")
            continue
        if ":" not in literal:
            problems.append(f"{i + 1}: log line `{literal[:60]}` has no `event:` header")
            continue
        event = literal.split(":", 1)[0]
        if event not in EVENTS:
            problems.append(f"{i + 1}: unknown log event `{event}` (add it to EVENTS and the live table)")
            continue
        if not KEBAB_RE.match(event):
            problems.append(f"{i + 1}: event `{event}` is not lower kebab-case")
            continue
        if event in SUBJECT_EVENTS:
            payload = literal.split(":", 1)[1].strip()
            subject = payload.split(None, 1)[0] if payload else ""
            if not SUBJECT_RE.match(subject):
                problems.append(f"{i + 1}: `{event}` needs a kebab subject or `{{s}}` after the colon")
                continue
        events += 1
        seen_events.add(event)
        seen_keys.update(check_keys(literals, event, i + 1, problems))
    return events, seen_events, seen_keys


def check_helper_formats(lines, problems):
    checked = 0
    seen_keys = set()
    for i, line in enumerate(lines):
        helper = next((name for name in FMT_HELPERS if name + "(" in line), None)
        if helper is None:
            continue
        text = call_text(lines, i)
        literals = STRING_LIT.findall(text)
        # `decodeAirFailureFmt` and `decodeDriveFailure` take the origin as their first literal and the
        # field format as the second; `emittedBodyFailure` and `logLoweredAirViolation` take only the
        # field format after their enum/token.
        fmt_literals = literals if helper in FMT_FIRST_HELPERS else literals[1:]
        for literal in fmt_literals:
            for key in KEY_RE.findall(literal):
                checked += 1
                seen_keys.add(key)
                if key not in FIELD_KEYS:
                    problems.append(f"{i + 1}: unknown helper field key `{key}` in `{helper}`")
                elif not SNAKE_RE.match(key):
                    problems.append(f"{i + 1}: helper field key `{key}` is not lower snake_case")
    return checked, seen_keys


def check_promotion_reasons(text, problems):
    """The declared reasons, their producers and the vocabulary must be one set.

    A member with no producer is a name the counts can never print, and a producer outside the
    vocabulary is a reason no reader of the schema was told about.
    """
    match = PROMOTION_ENUM.search(text)
    if match is None:
        problems.append("`LocalAddress.PromotionReason` enum not found; the promotion vocabulary cannot be checked")
        return 0
    members = set(PROMOTION_MEMBER.findall(match.group(1)))
    producers = set(PROMOTION_PRODUCER.findall(text))
    for name in sorted(members - producers):
        problems.append(f"promotion reason `{name}` is declared but no `.note` call produces it")
    for name in sorted(producers - members):
        problems.append(f"promotion reason `{name}` is produced but not declared in `LocalAddress.PromotionReason`")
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
    text = path.read_text()
    lines = text.splitlines()
    problems: list[str] = []

    # The user's rule: the pass keeps one scoped log, not a collection of ad-hoc switches.
    for needle in ("getenv", "ZIG_CO_"):
        if needle in text:
            problems.append(f"`{needle}` is back in {path.name}; the debug switches were removed on purpose")

    events, seen_events, seen_keys = check_events(lines, problems)
    fields, helper_keys = check_helper_formats(lines, problems)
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
