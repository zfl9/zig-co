"""Read Air tag documentation and extra-struct fields from AST facts.

Extracts each tag's documented `Air.Inst.Data` member and the fields of extra structs declared in
Air.zig, leaving each gate's policy to the gate.
"""

from __future__ import annotations

import re
from typing import Any

from zig_source_ast_client import SourceAstError, fields_for_container, find_container

# Upstream states the active member in one sentence inside the tag's doc comment.
USES_RE = re.compile(r"Uses the `([a-z_0-9]+)` field")


def tag_name(token: str) -> str:
    """Return the semantic tag name for an AST identifier token.

    A tag whose name is a Zig keyword is declared quoted (`@"try"`, `@"unreachable"`), and that is
    the only spelling the index sees. The gates' other reader, the switch labels, carries the
    same quotes, so both sides are reduced to the inner name before anything compares them.
    """
    if token.startswith('@"') and token.endswith('"') and len(token) > 2:
        return token[2:-1]
    return token


def air_tag_docs(record: dict[str, Any]) -> dict[str, str | None]:
    """Return {tag: documented member or None} for every Air.Inst.Tag field."""
    tag_enum = find_container(record, "Tag", kind="enum")
    docs: dict[str, str | None] = {}
    for field in fields_for_container(record, tag_enum):
        name = tag_name(field["name"])
        if name in docs:
            raise SourceAstError(f"Air tag {name} is declared twice")
        found = USES_RE.search(field["documentation"] or "")
        docs[name] = found.group(1) if found else None
    return docs


def air_struct_fields(record: dict[str, Any], name: str) -> list[tuple[str, str]]:
    """Return [(field, type text)] for one extra struct declaration in Air.zig."""
    container = find_container(record, name, kind="struct")
    fields: list[tuple[str, str]] = []
    for field in fields_for_container(record, container):
        if field["type_text"] is None:
            raise SourceAstError(f"Air struct {name} field {field['name']} has no type expression")
        fields.append((field["name"], field["type_text"].strip()))
    return fields
