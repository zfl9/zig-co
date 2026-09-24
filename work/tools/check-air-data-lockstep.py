#!/usr/bin/env python3
"""Lockstep check for the AIR payload window table in z_lower.zig.

The reference scans in z_lower.zig may only read the bytes the active `Air.Inst.Data` member
occupies. Which member a tag activates is upstream's own statement: every tag documents it in
Air.zig ("Uses the `X` field."). Two tables in z_lower.zig restate the narrow part of
that mapping: narrow_window_tags follows the docs, code_cited_window_tags follows
the writer where docs are absent. This gate re-derives the mapping from
Air.zig, compares it with the table, and compares both with the member the operand walk consults.

Two independent statements have to agree, because either one alone can go stale:
  * the tag's documentation (upstream) - a doc that drifted from the writer would silently
    narrow the window and hide a real miss;
  * the operand walk's arm (this fork) - an arm walking a member the writer does not use means the
    pass is looking at the wrong bytes.
Disagreement is a red gate, never a quiet default.

Checks are named for what they verify (rule numbers stay out: no new designations).

Four checks:
  tag_shape: the tag set parsed from Air.zig must match the pinned shape (a failing
      parse must be loud);
  doc_table: every tag documented with a narrow member must appear in the override
      table, with that member, and no other tag may be overridden;
  walker_agreement: for every overridden tag, the operand walk's first member reference
      must be the same member;
  cited_rows: every code-cited row must name a narrow member, must stay undocumented
      (the doc table owns documented tags), must carry its writer-site comment, and a
      present walker arm must agree.
"""

import re
import sys
from pathlib import Path

from zig_source_ast_client import SourceAstError, load_file

ROOT = Path(__file__).resolve().parents[2]
AIR_ZIG = ROOT / "work" / "zig-src" / "src" / "Air.zig"
Z_LOWER_ZIG = ROOT / "work" / "zig-src" / "src" / "z_lower.zig"

# Members narrower than `air_data_payload_bytes`: those are the only tags whose window changes, so
# they are the only ones the table has to name. The sizes themselves are computed by the compiler
# (`@sizeOf(@FieldType(...))`), never copied here.
NARROW_MEMBERS = {"no_op": 0, "un_op": 4, "ty": 4, "repeat": 4}

# Pinned shape of the two parsed sources: a changed upstream or a broken parse has to fail loudly
# instead of reporting a clean sweep over an empty set.
MIN_TAGS = 200
MIN_MAPPED_TAGS = 100

USES_RE = re.compile(r"Uses the `([a-z_0-9]+)` field")
TAG_LINE_RE = re.compile(r'^ {8}(@"[^"]+"|[a-zA-Z_][a-zA-Z_0-9]*)(?: = \d+)?,$')
OVERRIDE_RE = re.compile(r'\.\{\s*\.tag\s*=\s*\.([a-zA-Z_][a-zA-Z_0-9]*)\s*,\s*\.member\s*=\s*"([a-z_0-9]+)"')
DATAS_MEMBER_RE = re.compile(
    r"datas\s*\[\s*@intFromEnum\(idx\)\s*\]\s*\.\s*([a-z_][a-z_0-9]*)"
)
DOC_TABLE = "const narrow_window_tags"
CITED_TABLE = "const code_cited_window_tags"
WINDOW_TABLES_END = "const payload_window"


def split_tables(text):
    """Split z_lower.zig into (doc-table region, cited-table region) by declaration order."""
    doc_start = text.index(DOC_TABLE)
    cited_start = text.index(CITED_TABLE)
    end = text.index(WINDOW_TABLES_END)
    if not (doc_start < cited_start < end):
        sys.exit("FAIL: window tables out of declaration order in z_lower.zig")
    return text[doc_start:cited_start], text[cited_start:end]


def normalize_tag(token):
    token = token.strip()
    if token.startswith("."):
        token = token[1:]
    return token[2:-1] if token.startswith('@"') else token


def parse_tag_docs(text):
    """Return {tag: documented member or None} for every tag in the Tag enum."""
    lines = text.splitlines()
    start = next(i for i, line in enumerate(lines) if line.strip() == "pub const Tag = enum(u8) {")
    docs = {}
    pending = []
    for line in lines[start + 1 :]:
        if line.strip() == "};":
            break
        doc_match = USES_RE.search(line)
        if doc_match:
            pending.append(doc_match.group(1))
            continue
        tag_match = TAG_LINE_RE.match(line)
        if tag_match:
            docs[normalize_tag(tag_match.group(1))] = pending[-1] if pending else None
            pending = []
    return docs


def parse_overrides(text):
    """Return {tag: member} from the generated override table in z_lower.zig."""
    overrides = {}
    for tag, member in OVERRIDE_RE.findall(text):
        if tag in overrides:
            sys.exit(f"FAIL: tag {tag} appears twice in the override table")
        overrides[tag] = member
    return overrides


def parse_walk_members(text, record):
    """Return {tag: member} from the AST-bounded visit() switch."""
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
        arm = text[target["start"]:target["end"]]
        found = DATAS_MEMBER_RE.search(arm)
        if found is None:
            continue
        member = found.group(1)
        for label in case["labels"]:
            tag = normalize_tag(label)
            if tag in members:
                sys.exit(f"FAIL: tag {tag} appears in multiple visit prongs")
            members[tag] = member
    return members


def main():
    lower_text = Z_LOWER_ZIG.read_text()
    try:
        source_record = load_file(Z_LOWER_ZIG)
    except SourceAstError as error:
        sys.exit(f"FAIL: {error}")

    docs = parse_tag_docs(AIR_ZIG.read_text())
    doc_region, cited_region = split_tables(lower_text)
    overrides = parse_overrides(doc_region)
    cited = parse_overrides(cited_region)
    arms = parse_walk_members(lower_text, source_record)

    if len(docs) < MIN_TAGS:
        sys.exit(f"FAIL: parsed {len(docs)} tags from Air.zig, expected at least {MIN_TAGS}")
    if len(arms) < MIN_MAPPED_TAGS:
        sys.exit(f"FAIL: resolved {len(arms)} tag to member mappings, expected at least {MIN_MAPPED_TAGS}")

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
    for line in cited_region.splitlines():
        tag_match = re.search(r"\.tag\s*=\s*\.([a-zA-Z_][a-zA-Z_0-9]*)", line)
        if tag_match and "writer:" not in line:
            problems.append(f"{tag_match.group(1)}: cited row lacks its writer-site comment")

    if problems:
        print("FAIL: AIR payload window table out of lockstep:")
        for problem in problems:
            print(f"  {problem}")
        sys.exit(1)
    print(
        f"air data lockstep OK: tags={len(docs)} narrow={len(expected)} overrides={len(overrides)} "
        f"cited={len(cited)} arms={len(arms)}"
    )


if __name__ == "__main__":
    main()
