#!/usr/bin/env python3
"""Check the lockstep invariant between `Zir.Inst.Data` and `Zir.Inst.Data.FieldEnum`.

Why this matters: the ZIR cache file format stores each instruction's 8-byte payload but not the
implicit safety tag of the `Data` union. Loading a blob therefore rebuilds that tag from
`Zir.Inst.Tag.data_tags`, whose values are `Data.FieldEnum` members. Zig's implicit union tag is a
positional value derived from the union's own field list, so `FieldEnum` must name the union's
fields in the same order: one member per field, at the same index. A member inserted into only one
of the two tables shears every mapping after it, and a member count that outgrows the union invents
values the union does not have -- which the debug union-field check then reports as "invalid enum
value", with the real diagnostic lost to a panic inside the message formatter.

Usage: check-zir-data-lockstep.py <path to lib/std/zig/Zir.zig>
"""

import re
import sys
from pathlib import Path


def braced_block(text, header_pattern):
    match = re.search(header_pattern, text)
    if match is None:
        sys.exit("header not found: " + header_pattern)
    start = text.index("{", match.start())
    depth = 0
    for index in range(start, len(text)):
        char = text[index]
        if char == "{":
            depth += 1
        elif char == "}":
            depth -= 1
            if depth == 0:
                return text[start + 1:index]
    sys.exit("unbalanced braces after: " + header_pattern)


def main(argv: list[str]) -> int:
    if len(argv) != 1:
        print("usage: check-zir-data-lockstep.py <path to Zir.zig>", file=sys.stderr)
        return 2
    path = argv[0]
    text = Path(path).read_text(encoding="utf-8")

    # Field lines are `name: ...`, member lines are bare `name,`; the indentation distinguishes
    # them from statements inside the methods that some union fields carry.
    union = braced_block(text, r"pub const Data = union \{")
    field_enum = braced_block(text, r"pub const FieldEnum = enum[^{]*\{")
    union_fields = re.findall(r"(?m)^\s{8}([A-Za-z_@\"][A-Za-z0-9_@\"]*)\s*:", union)
    field_members = re.findall(r"(?m)^\s{12}([A-Za-z_@\"][A-Za-z0-9_@\"]*)\s*,", field_enum)

    if not union_fields or not field_members:
        print("refusing: failed to parse one of the tables ({} fields, {} members)".format(
            len(union_fields), len(field_members)), file=sys.stderr)
        return 2

    failures = []
    for index, (union_name, enum_name) in enumerate(zip(union_fields, field_members)):
        if union_name != enum_name:
            failures.append("index {}: union has {} but FieldEnum has {}".format(
                index, union_name, enum_name))
            break
    if len(union_fields) != len(field_members):
        failures.append("count mismatch: union has {} fields, FieldEnum has {} members".format(
            len(union_fields), len(field_members)))

    if failures:
        print("FAIL: Data/FieldEnum are not in lockstep ({} fields, {} members)".format(
            len(union_fields), len(field_members)))
        for failure in failures:
            print("  " + failure)
        print("  A mapping whose value is not the field's own position is written into the union's")
        print("  implicit tag byte when a ZIR blob is loaded, so the field access traps.")
        return 1

    print("PASS: Data/FieldEnum in lockstep ({} fields, {} members)".format(
        len(union_fields), len(field_members)))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
