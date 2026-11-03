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

from zfn_bodies import body_open, param_close, strip_comments  # noqa: E402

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


def zfn_returns(src: str) -> dict[str, str]:
    """Map every in-file zfn name to its return type text and its generic parameter names.

    A return type that mentions a comptime type parameter (`T`) or an `anytype` parameter
    (`@TypeOf(a + b)`) is only concrete at the spawn site, so a textual comparison cannot
    judge it; those names travel with the entry to keep the check honest.
    """
    returns = {}
    for match in re.finditer(r"\bzfn\s+([A-Za-z_][A-Za-z0-9_]*)\s*\(", src):
        close = param_close(src, match.end() - 1)
        if close < 0:
            continue
        open_brace = body_open(src, close)
        if open_brace < 0:
            continue
        params = src[match.end() - 1 : close]
        generics = set(re.findall(r"comptime\s+([A-Za-z_][A-Za-z0-9_]*)\s*:\s*type", params))
        generics |= set(re.findall(r"([A-Za-z_][A-Za-z0-9_]*)\s*:\s*anytype", params))
        returns[match.group(1)] = (re.sub(r"\s+", " ", src[close:open_brace].strip()), generics)
    return returns


def is_generic(return_ty: str, generics: set[str]) -> bool:
    """Report whether the return type is only concrete at the spawn site."""
    if "@TypeOf" in return_ty:
        return True
    return any(re.search(rf"\b{re.escape(name)}\b", return_ty) for name in generics)


def result_type(src: str) -> str:
    """Return the unit's Result text, or the void default when undeclared."""
    match = re.search(r"\bResult\s*=\s*([^;]+);", strip_comments(src))
    if not match:
        return DEFAULT_RESULT
    return re.sub(r"\s+", " ", match.group(1).strip())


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
    src = path.read_text()
    declared = result_type(src)
    returns = zfn_returns(src)
    problems = []
    skipped = 0
    for target, offset in spawn_targets(src):
        if target not in returns:
            continue  # defined elsewhere; the corpus keeps spawn targets local
        return_ty, generics = returns[target]
        if is_generic(return_ty, generics):
            skipped += 1
            continue
        line = src.count("\n", 0, offset) + 1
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
