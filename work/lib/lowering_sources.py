"""The lowering pass as one indexed source set.

The root facade and the files under `src/z_lowering/` are one pass. Source-reading gates used to
index the single monolith; after the split they have to ask about the whole set at once. This module
is the one place that defines the set and rebases the source index into a single record:

  * byte spans are shifted by each file's start in the concatenation;
  * ids are shifted per namespace (containers, fields, members, functions, switches, loops,
    conditionals, root declarations, root fields), so `function`/`container_id`/`parent`
    references still name the right entity;
  * `field_start` is shifted because it indexes the concatenated `fields` or
    `anonymous_fields` array;
  * an offset can be mapped back to its real file and line, so a gate's finding still names the
    file that holds it.

The bridge still does the parsing and still owns every span; this module only translates offsets and
ids. A raw text prefilter is not used here: the set is the facade plus every `.zig` in its directory,
which is exactly the boundary `import-boundaries` checks.
"""

from __future__ import annotations

import pathlib
import sys
from typing import Any

sys.dont_write_bytecode = True

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "source-ast"))

from repo import REPO_ROOT  # noqa: E402 (sibling helper, located by its own marker)
from zig_source_ast_client import SourceAstError, load_files  # noqa: E402

FACADE = REPO_ROOT / "src" / "z_lowering.zig"
DIRECTORY = REPO_ROOT / "src" / "z_lowering"

# Arrays the merge does not treat as entities: they hold no id, so nothing to rebase.
NON_ENTITY_ARRAYS = frozenset({"token_facts"})

# The scalar record fields a file record carries besides its arrays.
SCALAR_FIELDS = frozenset({"path", "parse_errors", "source_length"})

ID_KEYS = ("id", "parent", "container_id", "anonymous_container_id", "function", "switch_id")


def pass_paths(
    facade: pathlib.Path = FACADE, *, require_internal: bool = False
) -> list[pathlib.Path]:
    """Return the facade first, then the internal files in deterministic order.

    `--file` on a gate names the facade, so a teeth case can point at a copied pass tree.
    `require_internal` is for gates whose question has no answer without internal modules.
    """
    facade = pathlib.Path(facade).resolve()
    if not facade.is_file():
        raise SourceAstError(f"lowering source set: missing facade {facade}")
    directory = facade.with_suffix("")
    children = sorted(directory.glob("*.zig")) if directory.is_dir() else []
    if require_internal:
        if not directory.is_dir():
            raise SourceAstError(f"{facade}: no internal directory at {directory}")
        if not children:
            raise SourceAstError(f"{directory}: no internal modules")
    return [facade, *children]


def shift(value: Any, delta: int) -> Any:
    """Rebase every span in an arbitrarily nested fact structure."""
    if isinstance(value, list):
        return [shift(item, delta) for item in value]
    if isinstance(value, dict):
        if "start" in value and "end" in value:
            return {
                **value,
                "start": value["start"] + delta,
                "end": value["end"] + delta,
            }
        return {key: shift(item, delta) for key, item in value.items()}
    return value


def entity_arrays(records: dict[str, dict[str, Any]]) -> tuple[str, ...]:
    """Return the fact arrays the merge rebases, derived from what the bridge actually publishes.

    A file record is its scalar fields plus its arrays, and every array but the ones in
    `NON_ENTITY_ARRAYS` holds facts that carry an id or a span. Deriving the set is what keeps a
    new fact from being silently left out: the previous version listed the arrays by hand, and
    `return_statements`/`test_declarations`/`initializers` were absent from the merged record for
    as long as they have existed.
    """
    names: set[str] = set()
    for record in records.values():
        for name, value in record.items():
            if name in SCALAR_FIELDS or name in NON_ENTITY_ARRAYS:
                continue
            if not isinstance(value, list):
                raise SourceAstError(
                    f"source AST record field {name!r} is neither a scalar nor an array"
                )
            names.add(name)
    return tuple(sorted(names))


def max_identifier(items: list[dict], key: str = "id") -> int:
    return max((item.get(key, -1) for item in items if isinstance(item.get(key), int)), default=-1)


def identifier_namespace(array_name: str, key: str) -> str:
    if key == "id":
        return array_name
    if key == "parent":
        return "functions" if array_name == "functions" else "containers"
    if key == "container_id":
        return "containers"
    if key == "anonymous_container_id":
        return "anonymous_containers"
    if key == "function":
        return "functions"
    if key == "switch_id":
        return "switches"
    raise ValueError(f"unknown identifier key {key}")


def rebase_identifiers(items: list[dict], bases: dict[str, int], array_name: str) -> None:
    for item in items:
        for key in ID_KEYS:
            if isinstance(item.get(key), int):
                item[key] += bases[identifier_namespace(array_name, key)]


class MergedSourceText:
    """The interface of `SourceText`, backed by the concatenated bytes of the pass."""

    def __init__(self, path: pathlib.Path, raw: bytes, origins: list[tuple[int, int, pathlib.Path]]):
        self.path = path
        self._raw = raw
        self._origins = origins
        self.text = raw.decode("utf-8")

    def __len__(self) -> int:
        return len(self._raw)

    def slice(self, span: dict[str, int]) -> str:
        return self._raw[span["start"] : span["end"]].decode("utf-8")

    def collapsed(self, span: dict[str, int]) -> str:
        return "".join(self.slice(span).split())

    def index(self, marker: str, start: int = 0) -> int:
        found = self._raw.find(marker.encode("utf-8"), start)
        if found < 0:
            raise SourceAstError(f"{self.path}: {marker!r} does not occur in the source set")
        return found

    def whole(self) -> dict[str, int]:
        return {"start": 0, "end": len(self._raw)}

    def line_of(self, offset: int) -> int:
        if not 0 <= offset <= len(self._raw):
            raise SourceAstError(f"{self.path}: byte offset {offset} outside the source set")
        return self._raw.count(b"\n", 0, offset) + 1

    def origin(self, offset: int) -> tuple[pathlib.Path, int]:
        """Return the real file and its 1-based line for a merged byte offset."""
        for start, end, path in self._origins:
            if start <= offset < end or (offset == end and start == end):
                return path, path.read_bytes().count(b"\n", 0, offset - start) + 1
        raise SourceAstError(f"{self.path}: byte offset {offset} is outside every source file")


class LoweringSourceSet:
    """One AST record and one SourceText-like object for the whole pass."""

    def __init__(self, record: dict[str, Any], source: MergedSourceText):
        self.record = record
        self.source = source

    def origin(self, offset: int) -> tuple[pathlib.Path, int]:
        return self.source.origin(offset)

    def offset_of(self, path: pathlib.Path, local_offset: int) -> int:
        """Map a file-local byte offset into the concatenated source set."""
        path = pathlib.Path(path).resolve()
        for start, end, origin in self.source._origins:
            if origin == path and 0 <= local_offset <= end - start:
                return start + local_offset
        raise SourceAstError(f"{path}: byte offset {local_offset} is outside the source set")


def load(facade: pathlib.Path = FACADE) -> LoweringSourceSet:
    paths = pass_paths(facade)
    records = load_files([str(path) for path in paths])
    raw_parts: list[bytes] = []
    origins: list[tuple[int, int, pathlib.Path]] = []
    offset = 0
    for path in paths:
        data = path.read_bytes()
        if not data.endswith(b"\n"):
            data += b"\n"
        raw_parts.append(data)
        origins.append((offset, offset + len(data), path))
        offset += len(data)

    merged: dict[str, Any] = {
        "path": str(paths[0]),
        "parse_errors": 0,
        "source_length": offset,
    }
    # The entity arrays are whatever the bridge published minus the two known exceptions, so a
    # fact added to the bridge is merged without an edit here. Every one of them is rebased by
    # `id` (its own namespace), `function` (the `functions` array), `container_id` (the
    # `containers` array) or a span; `identifier_namespace` owns that mapping and fails loudly on a
    # key it has not been taught.
    entity_names = entity_arrays(records)
    bases = {name: 0 for name in entity_names}
    field_index = 0
    anonymous_field_index = 0
    for path in paths:
        record = records[str(path)]
        if record["parse_errors"] != 0:
            raise SourceAstError(f"{path}: source index reported parse errors")
        start = origins[[item[2] for item in origins].index(path)][0]
        file_bases = dict(bases)

        for name in entity_names:
            # Rebase the whole item, not a list of known span keys: a fact the bridge adds later
            # carries its spans under a name this module has never heard of, and a key whitelist
            # would leave those offsets file-local while reporting them as merged offsets. That is
            # the failure this replaces -- `first_param_type_span` (schema 10) was added to the
            # bridge and never to the list, so 458 functions carried unshifted spans that every
            # consumer still read as absolute.
            items = [shift(item, start) for item in record[name]]
            rebase_identifiers(items, file_bases, name)
            if name == "containers":
                for item in items:
                    item["field_start"] += field_index
            elif name == "anonymous_containers":
                for item in items:
                    item["field_start"] += anonymous_field_index
            merged.setdefault(name, []).extend(items)
            bases[name] += max_identifier(record[name]) + 1

        # Each container field window indexes its own concatenated field array, so it moves by
        # the fields of every file before this one rather than by a span rebase.
        field_index += len(record["fields"])
        anonymous_field_index += len(record["anonymous_fields"])
        facts = [shift(fact, start) for fact in record["token_facts"]]
        merged.setdefault("token_facts", []).extend(facts)

    for name in (*entity_names, "token_facts"):
        merged.setdefault(name, [])
    source = MergedSourceText(paths[0], b"".join(raw_parts), origins)
    return LoweringSourceSet(merged, source)
