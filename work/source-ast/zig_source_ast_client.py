"""Load source-index records from the AST bridge."""

from __future__ import annotations

import json
import subprocess
import sys
from collections.abc import Iterable
from pathlib import Path
from typing import Any

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from repo import REPO_ROOT  # noqa: E402 (sibling helper, located by its own marker)

WRAPPER = REPO_ROOT / "work" / "source-ast" / "run.sh"
SCHEMA_VERSION = 17
TOOL_NAME = "zig-source-ast"
MAX_DIAGNOSTIC_CHARS = 4096


class SourceAstError(RuntimeError):
    """Report a failed or invalid source-index invocation."""


class SourceText:
    """One indexed source file's exact bytes, sliced by the spans the index publishes.

    `std.zig.Ast` reports a token position as a byte offset into the file, so slicing the decoded
    text by one lands one character further right per non-ASCII character before the span. That is
    silent: the slice still starts and ends inside plausible text, so a gate compares the wrong
    bytes and reports a verdict. This type is the one place the two units meet; a consumer that
    never holds a bare `str` cannot get it wrong.

    `text` is the whole decoded source, for a scan that has no span (a line of prose, a table
    marker). `slice` and `collapsed` cut the raw bytes first and decode afterwards.
    """

    def __init__(self, path: str | Path, record: dict[str, Any]) -> None:
        self.path = Path(path)
        self._raw = self.path.read_bytes()
        length = record.get("source_length")
        if length != len(self._raw):
            raise SourceAstError(
                f"{self.path}: the index describes {length!r} bytes, the file holds {len(self._raw)}: "
                "the bytes changed after it was indexed, or the two measured different files"
            )
        self.text = self._raw.decode("utf-8")

    def __len__(self) -> int:
        """Return the source length in bytes, the unit every span is expressed in."""
        return len(self._raw)

    def slice(self, span: dict[str, int]) -> str:
        """Return the exact text of a span, whitespace and all."""
        return self._raw[span["start"] : span["end"]].decode("utf-8")

    def collapsed(self, span: dict[str, int]) -> str:
        """Return the span's text with whitespace removed."""
        return "".join(self.slice(span).split())

    def index(self, marker: str, start: int = 0) -> int:
        """Return the byte offset of a marker's first occurrence at or after `start`.

        Spans are byte offsets, so a marker's position has to be found in the bytes. Searching the
        decoded text would answer a character offset, and the two differ from the first non-ASCII
        byte onward.
        """
        found = self._raw.find(marker.encode("utf-8"), start)
        if found < 0:
            raise SourceAstError(f"{self.path}: {marker!r} does not occur in the source")
        return found

    def whole(self) -> dict[str, int]:
        """Return the span covering the whole file."""
        return {"start": 0, "end": len(self._raw)}

    def line_of(self, offset: int) -> int:
        """Return the 1-based line number of a byte offset.

        A span is a byte offset, so a line number has to be counted in the bytes. Counting in the
        decoded text agrees until the first non-ASCII character and then drifts by one line per
        newline that character happens to precede, which reports a finding on the wrong line.
        """
        if not 0 <= offset <= len(self._raw):
            raise SourceAstError(f"{self.path}: byte offset {offset} is outside the file")
        return self._raw.count(b"\n", 0, offset) + 1


def _span_bounds(span: Any, length: int, where: str) -> tuple[int, int]:
    """Validate one published span and return its `(start, end)` byte offsets."""
    if not isinstance(span, dict):
        raise SourceAstError(f"{where}: not a span object")
    start, end = span.get("start"), span.get("end")
    if (
        not isinstance(start, int)
        or not isinstance(end, int)
        or not 0 <= start <= end <= length
    ):
        raise SourceAstError(f"{where}: invalid span {span!r} for {length} bytes")
    return start, end


def load_files(paths: Iterable[str | Path]) -> dict[str, dict[str, Any]]:
    """Load and validate one source-index record per input path."""
    path_list = [str(Path(path)) for path in paths]
    if not path_list:
        raise SourceAstError("no source files were requested")
    if len(path_list) != len(set(path_list)):
        raise SourceAstError("duplicate source file paths were requested")

    completed = subprocess.run(
        [str(WRAPPER), *path_list],
        cwd=REPO_ROOT,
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
    if payload.get("span_unit") != "byte":
        raise SourceAstError(
            f"source AST spans are in {payload.get('span_unit')!r}, and every consumer slices bytes"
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
        for field in (
            "functions",
            "switches",
            "loops",
            "conditionals",
            "return_statements",
            "containers",
            "anonymous_containers",
            "anonymous_fields",
            "members",
            "fields",
            "root_declarations",
            "test_declarations",
            "root_fields",
            "initializers",
            "token_facts",
        ):
            if not isinstance(record.get(field), list):
                raise SourceAstError(f"source AST output has no {field} array for {path}")
        source_length = record.get("source_length")
        if not isinstance(source_length, int) or source_length < 0:
            raise SourceAstError(f"source AST output has no usable source_length for {path}")
        functions_by_id = {function["id"]: function for function in record["functions"]}
        for loop in record["loops"]:
            if not isinstance(loop, dict):
                raise SourceAstError(f"source AST output contains an invalid loop record for {path}")
            if loop.get("kind") not in ("while", "for"):
                raise SourceAstError(f"source AST output has an unknown loop kind for {path}")
            function_id = loop.get("function")
            owner = None
            if function_id is not None:
                owner = functions_by_id.get(function_id)
                if owner is None:
                    raise SourceAstError(
                        f"source AST output names owner {function_id!r} for a {path} loop, "
                        "which the function list lacks"
                    )
            span_start, span_end = _span_bounds(
                loop.get("span"), source_length, f"{path}: loop span"
            )
            body_start, body_end = _span_bounds(
                loop.get("body_span"), source_length, f"{path}: loop body span"
            )
            if not (span_start <= body_start and body_end <= span_end):
                raise SourceAstError(f"{path}: a loop body lies outside the loop span")
            # An `else` on a loop runs after the last iteration, so it is its own branch; empty
            # means the loop has none rather than one the index guessed.
            else_start, else_end = _span_bounds(
                loop.get("else_span"), source_length, f"{path}: loop else span"
            )
            if else_start != else_end and not (span_start <= else_start and else_end <= span_end):
                raise SourceAstError(f"{path}: a loop else lies outside the loop span")
            if owner is not None:
                owner_start, owner_end = _span_bounds(
                    owner.get("body_span"), source_length, f"{path}: function body span"
                )
                if not (owner_start <= span_start and span_end <= owner_end):
                    raise SourceAstError(
                        f"{path}: a loop names a function whose body does not hold it"
                    )
        for conditional in record["conditionals"]:
            if not isinstance(conditional, dict):
                raise SourceAstError(
                    f"source AST output contains an invalid conditional record for {path}"
                )
            function_id = conditional.get("function")
            owner = None
            if function_id is not None:
                owner = functions_by_id.get(function_id)
                if owner is None:
                    raise SourceAstError(
                        f"source AST output names owner {function_id!r} for a {path} conditional, "
                        "which the function list lacks"
                    )
            span_start, span_end = _span_bounds(
                conditional.get("span"), source_length, f"{path}: conditional span"
            )
            body_start, body_end = _span_bounds(
                conditional.get("body_span"), source_length, f"{path}: conditional body span"
            )
            if not (span_start <= body_start and body_end <= span_end):
                raise SourceAstError(f"{path}: a conditional body lies outside its statement")
            # An `if` without an `else` publishes an empty span rather than a guessed one, so the
            # containment check only applies to a real `else`.
            else_start, else_end = _span_bounds(
                conditional.get("else_span"), source_length, f"{path}: conditional else span"
            )
            if else_start != else_end and not (span_start <= else_start and else_end <= span_end):
                raise SourceAstError(f"{path}: a conditional else lies outside its statement")
            if owner is not None:
                owner_start, owner_end = _span_bounds(
                    owner.get("body_span"), source_length, f"{path}: function body span"
                )
                if not (owner_start <= span_start and span_end <= owner_end):
                    raise SourceAstError(
                        f"{path}: a conditional names a function whose body does not hold it"
                    )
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


def load_source(path: str | Path) -> SourceText:
    """Load one file's text aligned to the spans its record publishes."""
    return SourceText(path, load_file(path))


def initializers(record: dict[str, Any]) -> list[dict[str, Any]]:
    """Return every declaration whose initializer is a struct or array literal.

    One entry per declaration, in source order, carrying the literal's kind, its own type span
    (empty for an anonymous `.{ ... }`), the brace an anonymous rewrite puts its `.` in front of,
    and the annotation and name the declaration already writes. A declaration whose initializer is
    a call, a name or a block publishes nothing, so a consumer sees the absence rather than a
    guess.
    """
    return list(record.get("initializers", ()))


def members_for_container(record: dict[str, Any], container: dict[str, Any]) -> list[dict[str, Any]]:
    """Return the member declarations the index attributes to one container.

    A container publishes a field window but no member window, so the members are selected by
    owner. The selection is exact: the index publishes a member only for a declaration written
    directly in a container body, never for a function's local.
    """
    return [
        member for member in record["members"] if member.get("container_id") == container["id"]
    ]


def anonymous_containers(record: dict[str, Any]) -> list[dict[str, Any]]:
    """Return the containers introduced by `return struct { ... }` in source order.

    Their names are visibly synthetic and they live in their own id namespace; their field window
    indexes `anonymous_fields` through `fields_for_container`. They exist for span-based ownership
    and layout questions, not for anchors or named paths.
    """
    return list(record.get("anonymous_containers", ()))


def containers_for_span_ownership(record: dict[str, Any]) -> list[dict[str, Any]]:
    """Combine named and returned-anonymous containers for a span-ownership query.

    The two fact arrays number their ids independently, so a caller that groups functions by
    owner must not see id 0 mean two different containers. Shifting the synthetic ids past every
    named id keeps one owner key per container without changing the record the path and anchor
    readers use. `source_id` preserves the original anonymous id so a field window can still be
    looked up through `fields_for_container`.
    """
    named = list(record["containers"])
    offset = max((item["id"] for item in named), default=-1) + 1
    synthetic = [
        {**item, "id": offset + position, "source_id": item["id"]}
        for position, item in enumerate(anonymous_containers(record))
    ]
    return named + synthetic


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
    """Return the fields the index attributes to one named or anonymous container.

    The index publishes each container's field range as a start and a count. Reading that
    window without checking it would let a range that does not match the fields behind it
    pass as an empty or borrowed field set, so the window has to name this container's
    fields and nothing else. Anonymous returned containers window `anonymous_fields` and own
    ids in that array's separate namespace; a container taken from
    `containers_for_span_ownership` carries its original anonymous id under `source_id` when
    its owner id was shifted, while the raw fact already holds that id in `id`.
    """
    anonymous = "function" in container and "parent" not in container
    pool_name = "anonymous_fields" if anonymous else "fields"
    owner_key = "anonymous_container_id" if anonymous else "container_id"
    owner_id = container.get("source_id", container["id"]) if anonymous else container["id"]
    start = container.get("field_start")
    count = container.get("field_count")
    if not isinstance(start, int) or not isinstance(count, int) or start < 0 or count < 0:
        raise SourceAstError(f"container {container['name']} publishes no usable field range")
    window = record[pool_name][start : start + count]
    if len(window) != count:
        raise SourceAstError(
            f"container {container['name']} claims {count} fields from {start}, "
            f"but the record holds {len(window)}"
        )
    for field in window:
        if field.get(owner_key) != owner_id:
            raise SourceAstError(
                f"container {container['name']} field range reaches field "
                f"{field.get('name')!r} of container {field.get(owner_key)!r}"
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


def innermost_container(
    record: dict[str, Any],
    span: dict[str, Any],
    containers: list[dict[str, Any]] | None = None,
) -> dict[str, Any] | None:
    """Return the innermost container whose span holds this span, or None at file scope.

    Pass `containers_for_span_ownership` when a returned literal's own methods need an owner;
    the default reads only named containers, which is what anchor and visibility questions ask.
    """
    best = None
    for container in record["containers"] if containers is None else containers:
        candidate = container["span"]
        if candidate["start"] <= span["start"] and span["end"] <= candidate["end"]:
            if best is None or (candidate["end"] - candidate["start"]) < (
                best["span"]["end"] - best["span"]["start"]
            ):
                best = container
    return best
