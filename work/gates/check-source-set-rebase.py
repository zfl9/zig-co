#!/usr/bin/env python3
"""Keep the merged pass source set faithful to the per-file index it is built from.

`lowering_sources` concatenates the facade and every internal module into one record so a gate can
ask about the whole pass at once, and every span in that record is supposed to be a byte offset into
the concatenation. The rebase runs per file, which means it has to know *which* fields hold spans. A
key whitelist is the failure mode: the bridge gains a fact, the whitelist keeps naming the old ones,
and the new fact's offsets stay file-local while every reader treats them as merged offsets.

That happened. `first_param_type_span` arrived with schema 10 and was never added to the list, so 458
functions carried unshifted spans. Nothing failed loudly because no consumer read that particular
fact out of the merged record -- the error was invisible by luck, not by design.

This gate makes the rule a measurement instead of a promise: for every entity in every file, each
`{start, end}` span the bridge publishes in the merged record must equal the per-file span plus that
file's offset. It derives the set of span fields from the bridge's own output rather than naming
them, so a fact added later is covered the first time this runs.

Usage: python3 work/gates/check-source-set-rebase.py [--file PATH]
Exit status is 0 when every span rebases exactly, 1 on a mismatch, 2 on an index error.
"""

from __future__ import annotations

import argparse
import pathlib
import sys

sys.dont_write_bytecode = True

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "lib"))
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "source-ast"))

import lowering_sources  # noqa: E402 (sibling helper, located by its own marker)
from repo import REPO_ROOT  # noqa: E402 (sibling helper, located by its own marker)
from zig_source_ast_client import SourceAstError, load_files  # noqa: E402

DEFAULT_FACADE = REPO_ROOT / "src" / "z_lowering.zig"

# `token_facts` is rebased the same way as the entity arrays but holds no ids, so it is checked for
# spans only. The entity list itself is derived from the records on every run rather than imported,
# because a list this gate inherited could be wrong for the same reason the merge's list was.
FACT_ARRAYS = ("token_facts",)


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument("--file", type=pathlib.Path, default=DEFAULT_FACADE)
    return parser.parse_args(argv)


def spans(value, path: tuple[str, ...] = ()):
    """Yield `(key path, span)` for every `{start, end}` dict in a fact structure."""
    if isinstance(value, list):
        for index, item in enumerate(value):
            yield from spans(item, path + (f"[{index}]",))
        return
    if not isinstance(value, dict):
        return
    if isinstance(value.get("start"), int) and isinstance(value.get("end"), int):
        yield (".".join(path), value)
        return
    for key, item in value.items():
        if key in (
            "id",
            "parent",
            "container_id",
            "anonymous_container_id",
            "function",
            "switch_id",
            "field_start",
        ):
            continue
        yield from spans(item, path + (key,))


def shifted(span: dict, delta: int) -> dict:
    return {**span, "start": span["start"] + delta, "end": span["end"] + delta}


def main(argv: list[str]) -> int:
    args = parse_args(argv)
    facade = pathlib.Path(args.file).resolve()
    try:
        source_set = lowering_sources.load(facade)
        paths = lowering_sources.pass_paths(facade)
        records = load_files([str(path) for path in paths])
    except SourceAstError as error:
        print(f"source-set rebase: cannot run -- {error}", file=sys.stderr)
        return 2

    problems: list[str] = []
    checked = 0
    for path in paths:
        path = path.resolve()
        try:
            delta = source_set.offset_of(path, 0)
        except SourceAstError as error:
            problems.append(f"{path}: {error}")
            continue
        record = records[str(path)]
        label = path.relative_to(REPO_ROOT) if path.is_relative_to(REPO_ROOT) else path
        begin = delta
        end = delta + len(record and path.read_bytes()) + 1

        for name in (*lowering_sources.entity_arrays(records), *FACT_ARRAYS):
            merged_items = [
                item
                for item in source_set.record.get(name, ())
                if item.get("span", {}).get("start", -1) >= begin
                and item.get("span", {}).get("end", -1) < end
            ]
            for file_item in record[name]:
                want_span = shifted(file_item["span"], delta)
                match = [
                    item for item in merged_items if item["span"] == want_span
                ]
                if not match:
                    problems.append(
                        f"{label}: {name} entity at file-local {file_item['span']} "
                        f"is absent from the merged set (want {want_span})"
                    )
                    continue
                merged_item = match[0]
                for key_path, span in spans(file_item):
                    got = merged_item
                    for part in key_path.split(".") if key_path else ():
                        if part.startswith("[") and part.endswith("]"):
                            got = got[int(part[1:-1])]
                        else:
                            got = got.get(part, {})
                    want = shifted(span, delta)
                    checked += 1
                    if got != want:
                        problems.append(
                            f"{label}: {name} {key_path} is {got}, "
                            f"expected {want} (file-local {span} + {delta})"
                        )

    for problem in problems:
        print(f"source-set rebase: FAIL -- {problem}", file=sys.stderr)
    if problems:
        print(f"source-set rebase: FAIL ({len(problems)} problem(s))", file=sys.stderr)
        return 1
    print(f"source-set rebase: OK files={len(paths)} spans={checked}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
