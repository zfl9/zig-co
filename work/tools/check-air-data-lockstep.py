#!/usr/bin/env python3
"""Lockstep check for the AIR payload window table in z_lower.zig.

The reference scans in z_lower.zig may only read the bytes the active `Air.Inst.Data` member
occupies. Which member a tag activates is upstream's own statement: every tag documents it in
Air.zig ("Uses the `X` field."). The override table in z_lower.zig restates that mapping for the
tags whose member is narrower than the payload window, and this gate re-derives the mapping from
Air.zig, compares it with the table, and compares both with the member the operand walk consults.

Two independent statements have to agree, because either one alone can go stale:
  * the tag's documentation (upstream) - a doc that drifted from the writer would silently
    narrow the window and hide a real miss;
  * the operand walk's arm (this fork) - an arm walking a member the writer does not use means the
    pass is looking at the wrong bytes.
Disagreement is a red gate, never a quiet default.

Three sources, one rule each:
  R1 the tag set parsed from Air.zig must match the pinned shape (a failing parse must be loud);
  R2 every tag documented with a narrow member must appear in the override table, with that member,
      and no other tag may be overridden;
  R3 for every overridden tag, the operand walk's first member reference must be the same member.
"""

import re
import sys
from pathlib import Path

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

# Lines a prong may span between its tag list and the member it consults.
ARM_WINDOW = 4

USES_RE = re.compile(r"Uses the `([a-z_0-9]+)` field")
TAG_LINE_RE = re.compile(r"^ {8}([a-zA-Z_][a-zA-Z_0-9]*)(?: = \d+)?,$")
OVERRIDE_RE = re.compile(r'\.\{\s*\.tag\s*=\s*\.([a-zA-Z_][a-zA-Z_0-9]*)\s*,\s*\.member\s*=\s*"([a-z_0-9]+)"')
DATAS_MEMBER_RE = re.compile(r"\]\s*\.\s*([a-z_][a-z_0-9]*)")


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
            docs[tag_match.group(1)] = pending[-1] if pending else None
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


def parse_walk_members(text):
    """Return {tag: member} for the tags whose prong consults an Air.Inst.Data member.

    The dispatch is a switch: a prong lists tag tokens and then consults one member through
    `&datas[...].<member>`. A prong that consults nothing - a tag with no value operand - leaves its
    tags out of the result, so their window comes from the documentation alone. The window is short
    on purpose: a tag of the next prong must not borrow this prong's member.
    """
    lines = text.splitlines()
    members = {}
    token_re = re.compile(r"\.([a-zA-Z_][a-zA-Z_0-9]*)")
    prong_re = re.compile(r"(\.[a-zA-Z_][a-zA-Z_0-9]*\s*,?\s*)+")
    for i, line in enumerate(lines):
        stripped = line.strip()
        if not stripped.startswith("."):
            continue
        head = stripped.split("=>", 1)[0].strip()
        if prong_re.fullmatch(head) is None:
            continue
        tags = token_re.findall(head)
        if not tags:
            continue
        window = lines[i + 1 : i + 1 + ARM_WINDOW]
        if "=>" in stripped:
            window = [stripped.split("=>", 1)[1]] + window
        member = None
        for follow in window:
            found = DATAS_MEMBER_RE.search(follow)
            if found:
                member = found.group(1)
                break
        if member is None:
            continue
        for tag in tags:
            members.setdefault(tag, member)
    return members


def main():
    docs = parse_tag_docs(AIR_ZIG.read_text())
    overrides = parse_overrides(Z_LOWER_ZIG.read_text())
    arms = parse_walk_members(Z_LOWER_ZIG.read_text())

    if len(docs) < MIN_TAGS:
        sys.exit(f"FAIL: parsed {len(docs)} tags from Air.zig, expected at least {MIN_TAGS}")
    if len(arms) < MIN_MAPPED_TAGS:
        sys.exit(f"FAIL: resolved {len(arms)} tag to member mappings, expected at least {MIN_MAPPED_TAGS}")

    expected = {tag: member for tag, member in docs.items() if member in NARROW_MEMBERS}
    problems = []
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

    if problems:
        print("FAIL: AIR payload window table out of lockstep:")
        for problem in problems:
            print(f"  {problem}")
        sys.exit(1)
    print(
        f"air data lockstep OK: tags={len(docs)} narrow={len(expected)} overrides={len(overrides)} "
        f"arms={len(arms)}"
    )


if __name__ == "__main__":
    main()
