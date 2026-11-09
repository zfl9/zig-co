#!/usr/bin/env python3
"""Group the forward corpus into one compilation unit per compatible ZTaskContext.

The matrix used to pay one compiler start per case. stage3 is a Debug build whose fixed start cost
is several seconds, while the marginal cost of one more zfn is a few tens of milliseconds, so the
compiler invocations are the expensive part. This tool keeps every case file untouched and writes a
hidden batch root that imports the cases sharing one `ZTaskContext` contract:

    tests/.z-batch-<hash>.zig

The root declares the context once, imports the cases as modules, and dispatches on argv[1] so the
engine can still run one case per process. Cases whose context cannot be shared safely stay
standalone; the plan marks them `legacy` and the engine compiles them exactly as before.

The plan is a tab-separated file consumed by work/run.sh:

    # case<TAB>unit_path<TAB>unit<TAB>run_arg
    basic-yield<TAB>tests/basic-yield.zig<TAB>basic-yield<TAB>-
    nested-2level<TAB>tests/.z-batch-<hash>.zig<TAB>batch-<hash><TAB>nested-2level

`run_arg` is `-` for a legacy unit (run the binary with no arguments). A batch unit receives the
case name, which is what its generated `main` dispatches on.

The classifier is deliberately conservative. It batches a case only when its `ZTaskContext` body
consists solely of `Result` and `ResumeArg` declarations whose types are canonical/interned, when
the case does not otherwise mention `ZTaskContext`, and when no root-level hook (`panic`, cImport,
std_options) changes the meaning of being an imported module. Everything else is legacy. A case
that is not understood therefore loses speed, never semantics.
"""

from __future__ import annotations

import argparse
import hashlib
import os
import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parent / "lib"))

from repo import REPO_ROOT, anchor  # noqa: E402

PLAN_HEADER = "# case\tunit_path\tunit\trun_arg"
BATCH_PREFIX = ".z-batch-"
BATCH_VERSION = "v1"
# A unit that carries many error-union cases has exposed the stage3 InternPool function-declaration
# assertion in getFuncDeclIes. The cap is mechanical, not thematic: it keeps one compilation below
# the observed shape while leaving every case standalone. Raise it only with a full-matrix reading.
MAX_CASES_PER_UNIT = 12

# Types whose identity is canonical across modules: primitives, error unions of primitives, slices,
# optionals and arrays of those. A named type (including an inline struct/enum) is not included: two
# files' declarations are distinct types, and `Result` in particular must match the spawn target's
# return type exactly.
PRIMITIVES = {
    "void",
    "bool",
    "u0",
    "u1",
    "u2",
    "u3",
    "u4",
    "u5",
    "u6",
    "u7",
    "u8",
    "u16",
    "u32",
    "u64",
    "u128",
    "usize",
    "i8",
    "i16",
    "i32",
    "i64",
    "i128",
    "isize",
    "f16",
    "f32",
    "f64",
    "f80",
    "f128",
}

TYPE_DECL = re.compile(r"(?:pub\s+)?const\s+(Result|ResumeArg)\s*=\s*([^;]+);")
MAIN_SIGNATURE = re.compile(r"pub\s+fn\s+main\s*\(\s*\)\s*(!void|void)\s*\{")
IDENTIFIER = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")


def strip_comments(text: str) -> str:
    """Replace comments and literals with spaces, preserving newlines.

    Brace matching and reference scans must not see a `}` or `ZTaskContext` inside a comment or a
    string. Zig's nested block comments are handled with a depth counter; a multiline string (`\\`)
    runs to the end of its line.
    """
    out: list[str] = []
    i = 0
    n = len(text)
    block_depth = 0
    while i < n:
        ch = text[i]
        nxt = text[i + 1] if i + 1 < n else ""
        if block_depth:
            if ch == "/" and nxt == "*":
                block_depth += 1
                out.extend("  ")
                i += 2
            elif ch == "*" and nxt == "/":
                block_depth -= 1
                out.extend("  ")
                i += 2
            else:
                out.append("\n" if ch == "\n" else " ")
                i += 1
            continue
        if ch == "/" and nxt == "/":
            while i < n and text[i] != "\n":
                out.append(" ")
                i += 1
            continue
        if ch == "/" and nxt == "*":
            block_depth = 1
            out.extend("  ")
            i += 2
            continue
        if ch == "\\" and nxt == "\\":
            while i < n and text[i] != "\n":
                out.append(" ")
                i += 1
            continue
        if ch == '"':
            out.append(" ")
            i += 1
            while i < n:
                if text[i] == "\\":
                    out.extend("  ")
                    i += 2
                elif text[i] == '"':
                    out.append(" ")
                    i += 1
                    break
                else:
                    out.append("\n" if text[i] == "\n" else " ")
                    i += 1
            continue
        if ch == "'":
            out.append(" ")
            i += 1
            while i < n:
                if text[i] == "\\":
                    out.extend("  ")
                    i += 2
                elif text[i] == "'":
                    out.append(" ")
                    i += 1
                    break
                else:
                    out.append("\n" if text[i] == "\n" else " ")
                    i += 1
            continue
        out.append(ch)
        i += 1
    return "".join(out)


def find_context_span(text: str) -> tuple[int, int] | None:
    """Return the span of the `ZTaskContext = struct { ... }` body, braces excluded."""
    match = re.search(r"(?:pub\s+)?const\s+ZTaskContext\s*=\s*struct\s*\{", text)
    if not match:
        return None
    open_brace = match.end() - 1
    depth = 0
    i = open_brace
    n = len(text)
    block_depth = 0
    while i < n:
        ch = text[i]
        nxt = text[i + 1] if i + 1 < n else ""
        if block_depth:
            if ch == "/" and nxt == "*":
                block_depth += 1
                i += 2
            elif ch == "*" and nxt == "/":
                block_depth -= 1
                i += 2
            else:
                i += 1
            continue
        if ch == "/" and nxt == "/":
            while i < n and text[i] != "\n":
                i += 1
            continue
        if ch == "/" and nxt == "*":
            block_depth = 1
            i += 2
            continue
        if ch == "\\" and nxt == "\\":
            while i < n and text[i] != "\n":
                i += 1
            continue
        if ch == '"':
            i += 1
            while i < n:
                if text[i] == "\\":
                    i += 2
                elif text[i] == '"':
                    i += 1
                    break
                else:
                    i += 1
            continue
        if ch == "'":
            i += 1
            while i < n:
                if text[i] == "\\":
                    i += 2
                elif text[i] == "'":
                    i += 1
                    break
                else:
                    i += 1
            continue
        if ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0:
                return open_brace + 1, i
        i += 1
    return None


def normalize_type(expr: str) -> str:
    expr = re.sub(r"\s+", " ", expr.strip())
    expr = re.sub(r"\s*([!?\[\]{}(),])\s*", r"\1", expr)
    return expr


def safe_type(expr: str) -> bool:
    """True for a type whose identity is canonical across compilation modules."""
    if expr in PRIMITIVES:
        return True
    # `struct {}` is the empty ResumeArg spelling used across the corpus. It has no fields and no
    # value representation beyond zero bytes; cases that need its identity in code name
    # `ZTaskContext`, which the caller rejects below.
    if expr == "struct{}":
        return True
    if expr.startswith("anyerror!"):
        return safe_type(expr[len("anyerror!") :])
    match = re.fullmatch(r"error\{([^}]*)\}!(.+)", expr)
    if match:
        members = match.group(1)
        if members:
            for member in members.split(","):
                if not IDENTIFIER.fullmatch(member):
                    return False
        return safe_type(match.group(2))
    if expr.startswith("?"):
        return safe_type(expr[1:])
    if expr.startswith("[]const "):
        return safe_type(expr[len("[]const ") :])
    if expr.startswith("[]"):
        return safe_type(expr[2:])
    match = re.fullmatch(r"\[(\d*)\](.+)", expr)
    if match:
        return safe_type(match.group(2))
    return False


def classify(path: Path) -> dict:
    """Return the classification for one case file.

    `kind` is `batch` for a case that can share a generated root, `legacy` otherwise. The legacy
    branch carries no reason into the plan: the matrix only needs to know how to run the case, and a
    refused shape is not an error.
    """
    text = path.read_text(encoding="utf-8")
    code = strip_comments(text)
    result = {
        "path": path,
        "name": path.stem,
        "kind": "legacy",
        "unit_key": None,
        "context": None,
        "main_returns_error": False,
    }
    main = MAIN_SIGNATURE.search(code)
    if not main:
        return result
    result["main_returns_error"] = main.group(1) == "!void"
    # A root can contain only one panic handler and one set of std_options; an imported module's
    # declarations of either would be ignored, which changes the case rather than speeding it up.
    if re.search(r"\bpub\s+const\s+panic\b", code) or "@cImport" in code or "std_options" in code:
        return result
    if re.search(r"\b@import\s*\(\s*\"root\"\s*\)", code):
        return result
    if re.search(r"(?m)^\s*(?:export|extern)\s+", code):
        return result
    # An inferred error-set zfn (`!T`) currently reaches an InternPool function-declaration
    # assertion when the same unit also carries certain error-union cases. Keep those cases
    # standalone; the compiler side owns the fix, and the case remains a normal one-file program.
    if re.search(r"\bzfn\s+[A-Za-z_][A-Za-z0-9_]*\s*\([^)]*\)\s*!(?!=)", code):
        return result

    span = find_context_span(text)
    if span is None:
        result["kind"] = "batch"
        result["unit_key"] = "default|void|void"
        result["context"] = None
        return result
    start, end = span
    body = strip_comments(text[start:end])
    declarations = dict(TYPE_DECL.findall(body))
    rest = TYPE_DECL.sub("", body)
    rest = re.sub(r"[\s,;]", "", rest)
    if rest:
        # Fields, hooks, nested declarations or an inline composite type in Result/ResumeArg: keep
        # the case standalone. Copying such a declaration into the root would need names that live
        # outside the context, and a named type is not interchangeable with another file's.
        return result
    result_type = normalize_type(declarations.get("Result", "void"))
    resume_type = normalize_type(declarations.get("ResumeArg", "void"))
    if not safe_type(result_type) or not safe_type(resume_type):
        return result
    # The imported case keeps its own `ZTaskContext` declaration, but Sema reads the root's. A case
    # that names its own context type in code would then see a different type and fail or, worse,
    # be pinned by a shape this shortcut did not intend.
    outside = code[:start] + code[end:]
    # The declaration prefix (`pub const ZTaskContext = struct`) lives before the body span; drop
    # it before asking whether the code mentions its own context type anywhere else.
    outside = re.sub(r"(?:pub\s+)?const\s+ZTaskContext\s*=\s*struct\s*", "", outside)
    if "ZTaskContext" in outside:
        return result
    result["kind"] = "batch"
    result["unit_key"] = f"ctx|{result_type}|{resume_type}"
    result["context"] = (result_type, resume_type)
    return result


def unit_id(key: str) -> str:
    digest = hashlib.sha256(f"{BATCH_VERSION}|{key}".encode()).hexdigest()[:16]
    return f"batch-{digest}"


def root_name(unit: str) -> str:
    # unit is `batch-<hash>`; the hidden root is `.z-batch-<hash>.zig`. Keeping the two prefixes
    # distinct makes the plan readable and the file unmistakably derived.
    return f"{BATCH_PREFIX}{unit.removeprefix('batch-')}.zig"


def zig_string_literal(value: str) -> str:
    return '"' + value.replace("\\", "\\\\").replace('"', '\\"') + '"'


def root_source(group: list[dict]) -> str:
    cases = sorted(group, key=lambda item: item["name"])
    key = cases[0]["unit_key"]
    context = cases[0]["context"]
    lines = [
        "// Generated by work/tools/gen-case-batches.py; do not edit.",
        "// One compilation unit per compatible ZTaskContext. Every case below remains a standalone",
        "// source file; this root only imports them together and dispatches on argv[1].",
        "const batch = @import(\"lib/batch.zig\");",
        "",
    ]
    if context is not None:
        result_type, resume_type = context
        lines.extend(
            [
                "pub const ZTaskContext = struct {",
                f"    pub const Result = {result_type};",
                f"    pub const ResumeArg = {resume_type};",
                "};",
                "",
            ]
        )
    for index, case in enumerate(cases):
        lines.append(f"fn run_case_{index}() anyerror!void {{")
        if case["main_returns_error"]:
            lines.append(f"    return @import({zig_string_literal(case['path'].name)}).main();")
        else:
            lines.append(f"    @import({zig_string_literal(case['path'].name)}).main();")
            lines.append("    return;")
        lines.append("}")
        lines.append("")
    lines.append("pub const z_cases = [_]batch.Case{")
    for index, case in enumerate(cases):
        lines.append(
            f"    .{{ .name = {zig_string_literal(case['name'])}, .run = run_case_{index} }},"
        )
    lines.append("};")
    lines.append("")
    lines.append("pub fn main() !void {")
    lines.append("    try batch.dispatch(&z_cases);")
    lines.append("}")
    lines.append("")
    # Keep the key visible for a reader comparing a root with the plan; it is not used by the
    # compiler and does not affect the case contract.
    lines.append(f"// unit key: {key}")
    lines.append("")
    return "\n".join(lines)


def write_if_changed(path: Path, text: str) -> None:
    try:
        if path.read_text(encoding="utf-8") == text:
            return
    except FileNotFoundError:
        pass
    temporary = path.with_name(f".{path.name}.tmp.{os.getpid()}")
    temporary.write_text(text, encoding="utf-8")
    os.replace(temporary, path)


def relative_to_repo(path: Path) -> str:
    return path.resolve().relative_to(REPO_ROOT).as_posix()


def split_groups(
    base_groups: dict[str, list[dict]], max_cases: int
) -> dict[str, list[dict]]:
    if max_cases < 1:
        sys.exit("--max-cases must be positive")
    groups: dict[str, list[dict]] = {}
    for base_key, group in base_groups.items():
        ordered = sorted(group, key=lambda item: item["name"])
        for part, start in enumerate(range(0, len(ordered), max_cases)):
            chunk = ordered[start : start + max_cases]
            key = f"{base_key}|part:{part}" if len(ordered) > max_cases else base_key
            for case in chunk:
                case["unit_key"] = key
            groups[key] = chunk
    return groups


def build_plan(
    root_dir: Path, max_cases: int
) -> tuple[list[dict], dict[str, list[dict]]]:
    if not root_dir.is_dir():
        sys.exit(f"case directory not found: {root_dir}")
    files = sorted(
        path
        for path in root_dir.glob("*.zig")
        if path.is_file() and not path.name.startswith(BATCH_PREFIX) and not path.name.startswith(".")
    )
    if not files:
        sys.exit(f"no cases in {root_dir}")
    cases = [classify(path) for path in files]
    names: dict[str, Path] = {}
    for case in cases:
        if case["name"] in names:
            sys.exit(f"duplicate case name {case['name']}: {names[case['name']]} and {case['path']}")
        names[case["name"]] = case["path"]
    base_groups: dict[str, list[dict]] = {}
    for case in cases:
        if case["kind"] == "batch":
            base_groups.setdefault(case["unit_key"], []).append(case)
    return cases, split_groups(base_groups, max_cases)


def write_batch_roots(root_dir: Path, groups: dict[str, list[dict]]) -> dict[str, str]:
    units: dict[str, str] = {}
    for key, group in groups.items():
        unit = unit_id(key)
        if unit in units.values():
            sys.exit(f"unit id collision for {key!r} and {units[unit]!r}")
        units[key] = unit
        path = root_dir / root_name(unit)
        write_if_changed(path, root_source(group))
    return units


def plan_lines(cases: list[dict], units: dict[str, str]) -> str:
    rows = [PLAN_HEADER]
    for case in sorted(cases, key=lambda item: item["name"]):
        if case["kind"] == "batch":
            unit = units[case["unit_key"]]
            root = relative_to_repo(case["path"].parent / root_name(unit))
            rows.append(f"{case['name']}\t{root}\t{unit}\t{case['name']}")
        else:
            rows.append(f"{case['name']}\t{relative_to_repo(case['path'])}\t{case['name']}\t-")
    return "\n".join(rows) + "\n"


def check(cases: list[dict], groups: dict[str, list[dict]], units: dict[str, str]) -> int:
    names: set[str] = set()
    for case in cases:
        if case["name"] in names:
            print(f"FAIL duplicate case name: {case['name']}", file=sys.stderr)
            return 1
        names.add(case["name"])
    for key, group in groups.items():
        if not group:
            print(f"FAIL empty batch group: {key}", file=sys.stderr)
            return 1
        for case in group:
            if case["unit_key"] != key:
                print(f"FAIL {case['name']} is filed under {key}", file=sys.stderr)
                return 1
    legacy = [case for case in cases if case["kind"] == "legacy"]
    batch_cases = sum(len(group) for group in groups.values())
    if batch_cases + len(legacy) != len(cases):
        print("FAIL accounting: batch + legacy != total", file=sys.stderr)
        return 1
    for unit in units.values():
        if not re.fullmatch(r"batch-[0-9a-f]{16}", unit):
            print(f"FAIL malformed unit id: {unit}", file=sys.stderr)
            return 1
    print(
        f"case-batches: {len(cases)} cases -> {len(groups) + len(legacy)} units "
        f"({len(groups)} batch, {len(legacy)} legacy); OK"
    )
    return 0


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--root-dir",
        default="tests",
        help="case directory, relative to the repository root (default: tests)",
    )
    parser.add_argument("--plan", help="write the TSV plan here (required unless --check)")
    parser.add_argument(
        "--check",
        action="store_true",
        help="validate the classification and plan construction without writing anything",
    )
    parser.add_argument(
        "--max-cases",
        type=int,
        default=MAX_CASES_PER_UNIT,
        help=f"mechanical unit-size cap (default: {MAX_CASES_PER_UNIT})",
    )
    parser.add_argument(
        "--gc",
        action="store_true",
        help="remove generated roots not named by this plan (manual cleanup; do not run concurrently)",
    )
    args = parser.parse_args(argv)

    root_dir = anchor(args.root_dir)
    cases, groups = build_plan(root_dir, args.max_cases)
    if args.check:
        # Unit ids are a pure function of the key, so the check does not need to write roots.
        units = {key: unit_id(key) for key in groups}
        return check(cases, groups, units)

    if not args.plan:
        parser.error("--plan is required unless --check is given")
    units = write_batch_roots(root_dir, groups)
    if args.gc:
        keep = {root_name(unit) for unit in units.values()}
        for stale in root_dir.glob(f"{BATCH_PREFIX}*.zig"):
            if stale.name not in keep:
                stale.unlink()
    plan = plan_lines(cases, units)
    plan_path = anchor(args.plan)
    if not plan_path.parent.is_dir():
        sys.exit(f"plan directory does not exist: {plan_path.parent}")
    write_if_changed(plan_path, plan)
    batch_cases = sum(len(group) for group in groups.values())
    legacy = len(cases) - batch_cases
    print(
        f"case-batches: {len(cases)} cases -> {len(groups) + legacy} units "
        f"({len(groups)} batch, {legacy} legacy)"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
