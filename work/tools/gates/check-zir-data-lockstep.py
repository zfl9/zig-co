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

Both tables are read from the source index, not by counting braces: the two declarations sit inside
`Inst`, their bodies carry nested braces, and `Data`'s own doc comments quote braces on purpose (the
union's fields document the shapes they carry). A brace counter cannot tell prose from structure, so
a comment containing `}` truncates the union and the field list reads empty -- which the refusal
below reports as a broken parse rather than a lockstep verdict.

Usage: check-zir-data-lockstep.py <path to Zir.zig>
"""

import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "source-ast"))

from zig_source_ast_client import (  # noqa: E402
    SourceAstError,
    fields_for_container,
    find_container,
    load_file,
)

# The two declarations are nested: `FieldEnum` is written inside `Data`, which is written inside
# `Inst`. The nesting is part of the invariant -- an enum declared outside the union it mirrors is
# not the mirror -- so both parents are checked rather than just the names.
OWNER = "Inst"
UNION = "Data"
MEMBER_ENUM = "FieldEnum"


def child_named(record: dict, parent: dict, name: str, kind: str) -> dict:
    """Return the one declaration of this name and kind written directly inside `parent`.

    A same-named declaration elsewhere in the file is not a match: reading it would compare a pair
    the cache format never uses, and the count in the message says so instead of picking one.
    """
    matches = [
        container
        for container in record["containers"]
        if container["name"] == name
        and container["kind"] == kind
        and container["parent"] == parent["id"]
    ]
    if len(matches) != 1:
        path = f"{parent['name']}.{name}"
        raise SourceAstError(f"expected one {kind} named {path}, found {len(matches)}")
    return matches[0]


def main(argv: list[str]) -> int:
    if len(argv) != 1:
        print("usage: check-zir-data-lockstep.py <path to Zir.zig>", file=sys.stderr)
        return 2
    path = argv[0]

    try:
        record = load_file(path)
        owner = find_container(record, OWNER, kind="struct")
        union = child_named(record, owner, UNION, "union")
        member_enum = child_named(record, union, MEMBER_ENUM, "enum")
        union_fields = [field["name"] for field in fields_for_container(record, union)]
        field_members = [field["name"] for field in fields_for_container(record, member_enum)]
    except SourceAstError as error:
        # A table the index cannot read is a broken input, not a lockstep verdict: reporting it as
        # "not in lockstep" would read as drift in the tables when the drift is in the parse.
        print(f"refusing: {error}", file=sys.stderr)
        return 2

    if not union_fields or not field_members:
        print(
            "refusing: read {} union fields and {} enum members; a table is empty".format(
                len(union_fields), len(field_members)
            ),
            file=sys.stderr,
        )
        return 2

    failures = []
    for index, (union_name, enum_name) in enumerate(zip(union_fields, field_members)):
        if union_name != enum_name:
            failures.append(
                "index {}: union has {} but FieldEnum has {}".format(
                    index, union_name, enum_name
                )
            )
            break
    if len(union_fields) != len(field_members):
        failures.append(
            "count mismatch: union has {} fields, FieldEnum has {} members".format(
                len(union_fields), len(field_members)
            )
        )

    if failures:
        print(
            "FAIL: Data/FieldEnum are not in lockstep ({} fields, {} members)".format(
                len(union_fields), len(field_members)
            )
        )
        for failure in failures:
            print("  " + failure)
        print("  A mapping whose value is not the field's own position is written into the union's")
        print("  implicit tag byte when a ZIR blob is loaded, so the field access traps.")
        return 1

    print(
        "PASS: Data/FieldEnum in lockstep ({} fields, {} members)".format(
            len(union_fields), len(field_members)
        )
    )
    return 0


if __name__ == "__main__":
    sys.dont_write_bytecode = True
    sys.exit(main(sys.argv[1:]))
