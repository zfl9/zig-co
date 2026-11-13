#!/usr/bin/env python3
"""Report @spawn targets whose return type cannot match a unit's ZTaskContext.Result.

The spawn contract requires the spawn target's user return type to equal the unit's
`ZTaskContext.Result` exactly (Sema compares interned types, so no coercion is admitted), and the
default when a file declares none is `void`. A case that spawns a target with a different return
type can never compile, which has already happened twice: once when a revert rewrote a worker's
signature to a narrower error set, once when a migration gave a case one file-level
`ZTaskContext.Result` while it drives several instantiations.

The comparison here is textual, so two things are left unjudged or intentionally noisy: an aliased
Result can produce a false positive, and a return type that is only concrete at the spawn site
(comptime type parameter, `anytype`) is reported as unjudged rather than guessed. The tool is a
candidate finder, not a decision -- confirm a hit by compiling the case.

Scan the forward corpora only. `tests-reject/` pins the guard on purpose (see
`rej-spawn-result-type-mismatch.zig`), so its hits are the expected verdict, not a defect.

Usage: work/tools/instruments/spawn-result.py DIR [DIR...]
"""
import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "source-ast"))

from strip_comments import strip_comments  # noqa: E402
from zig_source_ast_client import (  # noqa: E402
    SourceText,
    container_path,
    fields_for_container,
    load_file,
    members_for_container,
)

DEFAULT_RESULT = "void"

# A top-level comma separates @spawn's three arguments; commas inside parens, brackets or
# braces stay nested (the allocator expression and the argument tuple both nest).
NESTING_OPEN = "([{"
NESTING_CLOSE = ")]}"


def split_args(args: str) -> list[str]:
    """Split a call's argument list on top-level commas."""
    parts = []
    depth = 0
    current = []
    i = 0
    while i < len(args):
        char = args[i]
        if char in "\"'":
            quote = char
            end = i + 1
            while end < len(args):
                if args[end] == "\\":
                    end += 2
                    continue
                if args[end] == quote:
                    break
                end += 1
            current.append(args[i : end + 1])
            i = end + 1
            continue
        if char in NESTING_OPEN:
            depth += 1
        elif char in NESTING_CLOSE:
            depth -= 1
        if char == "," and depth == 0:
            parts.append("".join(current).strip())
            current = []
        else:
            current.append(char)
        i += 1
    tail = "".join(current).strip()
    if tail:
        parts.append(tail)
    return parts


def zfn_signatures(record, source: SourceText) -> dict[str, tuple[str, set[str]]]:
    """Map every in-file zfn name to its return type text and its generic parameter names.

    The `zfn`/`fn` distinction and both spans come from the index: upstream parses the two keywords
    into one node and keeps the source keyword on `main_token`, and `return_type_span` states where
    the type sits, so no brace is counted and no header is re-lexed here.

    A return type that mentions a comptime type parameter (`T`) or an `anytype` parameter
    (`@TypeOf(a + b)`) is only concrete at the spawn site, so a textual comparison cannot
    judge it; those names travel with the entry to keep the check honest.
    """
    returns = {}
    for function in record["functions"]:
        if not function["is_zfn"]:
            continue
        header = source.slice(function["span"])
        generics = set(re.findall(r"comptime\s+([A-Za-z_][A-Za-z0-9_]*)\s*:\s*type", header))
        generics |= set(re.findall(r"([A-Za-z_][A-Za-z0-9_]*)\s*:\s*anytype", header))
        # Whitespace is normalised away between tokens but kept between words: `[]const T` collapsed
        # to `[]constT` no longer holds `T` as a word, so the generic check would miss it and the
        # comparison would report a mismatch the corpus does not have.
        return_ty = " ".join(source.slice(function["return_type_span"]).split())
        returns[function["name"]] = (return_ty, generics)
    return returns


def is_generic(return_ty: str, generics: set[str]) -> bool:
    """Report whether the return type is only concrete at the spawn site."""
    if "@TypeOf" in return_ty:
        return True
    return any(re.search(rf"\b{re.escape(name)}\b", return_ty) for name in generics)


def result_type(record, source: SourceText) -> str:
    """Return the unit's Result text, or the void default when undeclared.

    The declaration may be a field of a top-level `ZTaskContext` or a file-scope `const`, and the
    index carries the declared type of both. A regex for the file-scope form answers the default
    for the field form, which reads as "the unit declares no Result" and turns every spawn into a
    false mismatch.
    """
    for container in record["containers"]:
        if container_path(record, container) != "ZTaskContext":
            continue
        for field in fields_for_container(record, container):
            if field["name"] == "Result" and field["type_text"]:
                return " ".join(field["type_text"].split())
        for member in members_for_container(record, container):
            if member["name"] == "Result":
                return " ".join(source.slice(member["type_span"]).split())
    for member in record["members"]:
        if member["name"] == "Result" and member["container_id"] is None:
            return " ".join(source.slice(member["type_span"]).split())
    return DEFAULT_RESULT


def spawn_targets(src: str):
    """Yield (target name, source offset) for every @spawn call in the file."""
    code = strip_comments(src)
    for match in re.finditer(r"@spawn\s*\(", code):
        open_paren = match.end() - 1
        depth = 0
        end = open_paren
        while end < len(code):
            if code[end] == "(":
                depth += 1
            elif code[end] == ")":
                depth -= 1
                if depth == 0:
                    break
            end += 1
        args = split_args(code[open_paren + 1 : end])
        if len(args) >= 2 and re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", args[1]):
            yield args[1], match.start()


def scan(path: Path) -> tuple[list[str], int]:
    """Return one message per spawn whose target return type cannot match the unit's,
    plus the number of spawns left unjudged because their return type is generic."""
    record = load_file(path)
    src = SourceText(path, record)
    declared = result_type(record, src)
    returns = zfn_signatures(record, src)
    problems = []
    skipped = 0
    for target, offset in spawn_targets(src.text):
        if target not in returns:
            continue  # defined elsewhere; the corpus keeps spawn targets local
        return_ty, generics = returns[target]
        if is_generic(return_ty, generics):
            skipped += 1
            continue
        line = src.text.count("\n", 0, offset) + 1
        if return_ty != declared:
            problems.append(
                f"{path}:{line}: @spawn {target} returns '{return_ty}' but ZTaskContext.Result is '{declared}'"
            )
    return problems, skipped


def main(argv: list[str]) -> int:
    # Usage errors are reported rather than asserted: `python -O` strips asserts, and a check that
    # silently covers no file (and exits 0) reads exactly like a clean corpus.
    if not argv:
        sys.exit("usage: work/tools/instruments/spawn-result.py DIR [DIR...]")
    files = []
    for arg in argv:
        directory = Path(arg)
        if not directory.is_dir():
            sys.exit(f"not a directory: {directory}")
        files.extend(sorted(directory.glob("*.zig")))
    if not files:
        sys.exit("no .zig files found in " + " ".join(argv))
    problems = []
    skipped = 0
    for path in files:
        found, unjudged = scan(path)
        problems.extend(found)
        skipped += unjudged
    for problem in problems:
        print(problem)
    print(f"checked {len(files)} files, {len(problems)} mismatches, {skipped} unjudged (generic)")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
