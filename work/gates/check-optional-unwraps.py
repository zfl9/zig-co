#!/usr/bin/env python3
"""Check that the lowering pass does not spell `.?`, `unreachable`, or eager type queries.

`.?` is `x orelse unreachable`, and both disappear under optimized compiler builds. Use
`requirePresent` for optional lookups and `abortCompilation`/`alwaysAssert` elsewhere; use the
Sema-backed `abiSizeSema`/`abiAlignmentSema`/`hasRuntimeBitsSema` queries for types. Comments and
string literals are blanked; `test` declarations are exempt via indexed spans, and the gate checks
that both test and non-test regions were found.

Usage:
    check-optional-unwraps.py [--facade PATH] [--list]
"""

import argparse
import pathlib
import re
import sys

sys.dont_write_bytecode = True

TOOL_DIR = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(TOOL_DIR / "lib"))
sys.path.insert(0, str(TOOL_DIR / "source-ast"))

from lowering_sources import pass_paths  # noqa: E402 (sibling helper, located by its own marker)
from repo import REPO_ROOT  # noqa: E402 (sibling helper, located by its own marker)
from strip_comments import strip_comments  # noqa: E402 (sibling helper, located by its own marker)
from zig_source_ast_client import SourceAstError, SourceText, load_files  # noqa: E402

DEFAULT_FACADE = REPO_ROOT / "src" / "z_lowering.zig"

# `.?` is the optional unwrap and nothing else in Zig's grammar. `unreachable` is matched as a bare
# word so a longer identifier that contains it is not a hit.
OPTIONAL_UNWRAP = re.compile(r"\.\?")
UNREACHABLE = re.compile(r"\bunreachable\b")
EAGER_ABI_QUERY = re.compile(r"\.(?:abiSize|abiAlignment)\s*\(")
EAGER_RUNTIME_BITS_QUERY = re.compile(r"\.(?:hasRuntimeBits|hasRuntimeBitsIgnoreComptime)\s*\(")

FIX_OPTIONAL = (
    '`x.?` is `x orelse unreachable`; spell FailureChannel.requirePresent(x, "...", .{}) '
    'for a lookup the pass proved present, or return/fail on the optional'
)
FIX_UNREACHABLE = (
    "`unreachable` is undefined behaviour in a Release-built compiler; spell "
    'FailureChannel.abortCompilation("...", .{}) or alwaysAssert'
)
FIX_EAGER_ABI = (
    "eager abiSize/abiAlignment assert the layout is resolved and hit unreachable for a lazy type; "
    "use abiSizeSema(pt)/abiAlignmentSema(pt)"
)
FIX_EAGER_RUNTIME_BITS = (
    "eager hasRuntimeBits/hasRuntimeBitsIgnoreComptime assert the type is resolved and hit "
    "unreachable for a lazy aggregate; use hasRuntimeBitsSema(pt)"
)


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument("--facade", type=pathlib.Path, default=DEFAULT_FACADE)
    parser.add_argument("--list", action="store_true", help="print every file scanned")
    return parser.parse_args(argv)


def char_spans(source: SourceText, spans: list[dict[str, int]]) -> list[tuple[int, int]]:
    """Convert byte-offset spans to character offsets in the decoded text.

    `strip_comments` works on `str`, so the scan reports character offsets; the index reports bytes.
    The two differ after the first non-ASCII character, so the conversion goes through the exact
    bytes rather than assuming they agree.
    """
    result: list[tuple[int, int]] = []
    for span in spans:
        start = len(source.slice({"start": 0, "end": span["start"]}))
        end = len(source.slice({"start": 0, "end": span["end"]}))
        result.append((start, end))
    return result


def inside(offset: int, spans: list[tuple[int, int]]) -> bool:
    return any(start <= offset < end for start, end in spans)


def main(argv: list[str]) -> int:
    args = parse_args(argv)
    facade = pathlib.Path(args.facade).resolve()
    try:
        paths = pass_paths(facade)
        records = load_files([str(path) for path in paths])
    except SourceAstError as error:
        print(f"unwrap: cannot run -- {error}", file=sys.stderr)
        return 2

    optional_unwraps = 0
    bare_unreachable = 0
    eager_abi_queries = 0
    eager_runtime_bits_queries = 0
    test_count = 0
    code_bytes = 0
    total_bytes = 0
    findings: list[str] = []

    for path in paths:
        record = records[str(path)]
        try:
            label = path.relative_to(REPO_ROOT)
        except ValueError:
            label = path
        if args.list:
            print(label)
        source = SourceText(path, record)
        text = source.text
        if len(text.encode("utf-8")) != len(source):
            raise SourceAstError(f"{label}: decoded text does not round-trip the indexed bytes")
        blanked = strip_comments(text)
        if len(blanked) != len(text):
            raise SourceAstError(f"{label}: the comment stripper changed the text length")

        tests = record["test_declarations"]
        test_count += len(tests)
        byte_spans = [test["span"] for test in tests]
        spans = char_spans(source, byte_spans)
        total_bytes += len(source)
        code_bytes += len(source) - sum(span["end"] - span["start"] for span in byte_spans)

        for pattern, kind, fix in (
            (OPTIONAL_UNWRAP, "optional unwrap", FIX_OPTIONAL),
            (UNREACHABLE, "bare `unreachable`", FIX_UNREACHABLE),
            (EAGER_ABI_QUERY, "eager ABI query", FIX_EAGER_ABI),
            (EAGER_RUNTIME_BITS_QUERY, "eager runtime-bits query", FIX_EAGER_RUNTIME_BITS),
        ):
            for match in pattern.finditer(blanked):
                offset = match.start()
                if inside(offset, spans):
                    continue
                if kind == "optional unwrap":
                    optional_unwraps += 1
                elif kind == "bare `unreachable`":
                    bare_unreachable += 1
                elif kind == "eager ABI query":
                    eager_abi_queries += 1
                else:
                    eager_runtime_bits_queries += 1
                byte_offset = len(text[:offset].encode("utf-8"))
                findings.append(
                    f"{label}:{source.line_of(byte_offset)}: CHECK! {kind}: {fix}"
                )

    # The exemption's two halves both have to exist: test declarations to skip, and code outside
    # them to scan. Zero tests means the index stopped publishing them (a `.?` in a test would be
    # reported, loudly); zero code means the spans cover the file and the gate would be silent.
    if test_count == 0 or code_bytes <= 0:
        print(
            f"unwrap: FAIL -- the test-span exemption is unusable: tests={test_count} "
            f"code_bytes={code_bytes} total_bytes={total_bytes}",
            file=sys.stderr,
        )
        return 2

    for finding in findings:
        print(finding)
    hits = optional_unwraps + bare_unreachable + eager_abi_queries + eager_runtime_bits_queries
    if hits:
        print(
            f"unwrap: FAIL -- optional_unwraps={optional_unwraps} "
            f"unreachable={bare_unreachable} eager_abi={eager_abi_queries} "
            f"eager_runtime_bits={eager_runtime_bits_queries} "
            f"(files={len(paths)} tests_skipped={test_count})"
        )
        return 1
    print(
        f"unwrap: OK  files={len(paths)} optional_unwraps=0 unreachable=0 eager_abi=0 "
        f"eager_runtime_bits=0 tests_skipped={test_count}"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
