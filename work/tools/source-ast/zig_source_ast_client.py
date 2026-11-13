"""Load source-index records from the AST bridge."""

from __future__ import annotations

import json
import subprocess
from collections.abc import Iterable
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parents[3]
WRAPPER = ROOT / "work" / "tools" / "source-ast" / "run.sh"
SCHEMA_VERSION = 3
TOOL_NAME = "zig-source-ast"
MAX_DIAGNOSTIC_CHARS = 4096


class SourceAstError(RuntimeError):
    """Report a failed or invalid source-index invocation."""


def load_files(paths: Iterable[str | Path]) -> dict[str, dict[str, Any]]:
    """Load and validate one source-index record per input path."""
    path_list = [str(Path(path)) for path in paths]
    if not path_list:
        raise SourceAstError("no source files were requested")
    if len(path_list) != len(set(path_list)):
        raise SourceAstError("duplicate source file paths were requested")

    completed = subprocess.run(
        [str(WRAPPER), *path_list],
        cwd=ROOT,
        capture_output=True,
        text=True,
        errors="replace",
        check=False,
    )
    if completed.returncode != 0:
        detail = (completed.stderr or completed.stdout).strip()
        if len(detail) > MAX_DIAGNOSTIC_CHARS:
            detail = detail[-MAX_DIAGNOSTIC_CHARS:]
        raise SourceAstError(
            f"source AST tool failed with status {completed.returncode}: {detail}"
        )

    try:
        payload = json.loads(completed.stdout)
    except json.JSONDecodeError as error:
        raise SourceAstError(f"source AST tool returned invalid JSON: {error}") from error

    if not isinstance(payload, dict):
        raise SourceAstError("source AST output is not a JSON object")
    if payload.get("schema") != SCHEMA_VERSION:
        raise SourceAstError(
            f"unsupported source AST schema: {payload.get('schema')!r}"
        )

    tool = payload.get("tool")
    if not isinstance(tool, dict) or tool.get("name") != TOOL_NAME:
        raise SourceAstError("source AST output has an unexpected tool identity")

    file_records = payload.get("files")
    if not isinstance(file_records, list):
        raise SourceAstError("source AST output has no files array")

    records: dict[str, dict[str, Any]] = {}
    for record in file_records:
        if not isinstance(record, dict) or not isinstance(record.get("path"), str):
            raise SourceAstError("source AST output contains an invalid file record")
        path = record["path"]
        if path in records:
            raise SourceAstError(f"source AST output repeats {path}")
        if record.get("parse_errors") != 0:
            raise SourceAstError(f"source AST reported parse errors for {path}")
        for field in ("functions", "switches", "containers", "members", "fields", "token_facts"):
            if not isinstance(record.get(field), list):
                raise SourceAstError(f"source AST output has no {field} array for {path}")
        for fact in record["token_facts"]:
            if fact.get("kind") not in (
                "member", "index", "call", "struct_literal", "array_literal"
            ):
                raise SourceAstError(f"source AST output has an unknown fact kind for {path}")
            if fact.get("kind") == "struct_literal" and len(fact.get("parts", ())) != len(
                fact.get("values", ())
            ):
                raise SourceAstError(
                    f"source AST struct literal parts and values disagree in length for {path}"
                )
        records[path] = record

    expected_paths = set(path_list)
    actual_paths = set(records)
    if actual_paths != expected_paths:
        missing = sorted(expected_paths - actual_paths)
        extra = sorted(actual_paths - expected_paths)
        raise SourceAstError(
            f"source AST file set mismatch; missing={missing}, extra={extra}"
        )

    return records


def load_file(path: str | Path) -> dict[str, Any]:
    """Load one source-index record."""
    return load_files([path])[str(Path(path))]


def find_container(record: dict[str, Any], name: str, kind: str | None = None) -> dict[str, Any]:
    """Return the one container with this name (and kind), or fail loudly.

    A name that is missing or ambiguous is a source change the caller has to review: picking
    the first match would silently re-point a gate at the wrong declaration.
    """
    matches = [
        container
        for container in record["containers"]
        if container["name"] == name and (kind is None or container["kind"] == kind)
    ]
    if len(matches) != 1:
        wanted = name if kind is None else f"{name} ({kind})"
        raise SourceAstError(f"expected one container named {wanted}, found {len(matches)}")
    return matches[0]


def fields_for_container(record: dict[str, Any], container: dict[str, Any]) -> list[dict[str, Any]]:
    """Return the fields the index attributes to one container, range claim checked.

    The index publishes each container's field range as a start and a count. Reading that
    window without checking it would let a range that does not match the fields behind it
    pass as an empty or borrowed field set, so the window has to name this container's
    fields and nothing else.
    """
    start = container.get("field_start")
    count = container.get("field_count")
    if not isinstance(start, int) or not isinstance(count, int) or start < 0 or count < 0:
        raise SourceAstError(f"container {container['name']} publishes no usable field range")
    window = record["fields"][start : start + count]
    if len(window) != count:
        raise SourceAstError(
            f"container {container['name']} claims {count} fields from {start}, "
            f"but the record holds {len(window)}"
        )
    for field in window:
        if field.get("container_id") != container["id"]:
            raise SourceAstError(
                f"container {container['name']} field range reaches field "
                f"{field.get('name')!r} of container {field.get('container_id')!r}"
            )
    return window


def container_path(record: dict[str, Any], container: dict[str, Any]) -> str:
    """Return a container's dotted path: `Outer.Inner.Leaf`, root declaration first.

    The index publishes each container's parent as an id, so the path is read rather than guessed.
    A parent cycle would loop forever, so the walk is bounded by the container count: a cycle is a
    broken index, and reporting it beats spinning.
    """
    by_id = {candidate["id"]: candidate for candidate in record["containers"]}
    path = [container["name"]]
    current = container
    for _ in range(len(by_id)):
        parent_id = current.get("parent")
        if parent_id is None:
            return ".".join(reversed(path))
        parent = by_id.get(parent_id)
        if parent is None:
            raise SourceAstError(
                f"container {current['name']} names parent {parent_id!r}, which the record lacks"
            )
        path.append(parent["name"])
        current = parent
    raise SourceAstError(f"container {container['name']} has a parent cycle")


def declarations(record: dict[str, Any]) -> set[str]:
    """Return every dotted path this record declares: containers, their fields and members, and
    functions.

    A function's owner is the innermost container whose span holds it, which is the relation the
    index does not publish on its own (a function's `parent` is the enclosing *function*, not the
    container it is written in). Reading it from spans is exact: a container span covers its whole
    body, so the innermost one holding a function is the declaration it belongs to.

    A `member` fact is already a declaration written directly in its container, not a function's
    local, which is what keeps `Outer.loc` from resolving through the local of a function in
    `Outer`.
    """
    paths: set[str] = set()
    for container in record["containers"]:
        paths.add(container_path(record, container))
    containers_by_id = {container["id"]: container for container in record["containers"]}
    for field in record["fields"]:
        owner = containers_by_id.get(field["container_id"])
        if owner is not None:
            paths.add(f"{container_path(record, owner)}.{field['name']}")
    for member in record["members"]:
        owner = containers_by_id.get(member["container_id"])
        if owner is not None:
            paths.add(f"{container_path(record, owner)}.{member['name']}")
    for function in record["functions"]:
        owner = innermost_container(record, function["span"])
        if owner is not None:
            paths.add(f"{container_path(record, owner)}.{function['name']}")
    return paths


def innermost_container(record: dict[str, Any], span: dict[str, Any]) -> dict[str, Any] | None:
    """Return the innermost container whose span holds this span, or None at file scope."""
    best = None
    for container in record["containers"]:
        candidate = container["span"]
        if candidate["start"] <= span["start"] and span["end"] <= candidate["end"]:
            if best is None or (candidate["end"] - candidate["start"]) < (
                best["span"]["end"] - best["span"]["start"]
            ):
                best = container
    return best
