#!/usr/bin/env python3
"""Group the forward corpus into one compilation unit per compatible ZContext.

The matrix used to pay one compiler start per case. stage3 is a Debug build whose fixed start cost
is several seconds, while the marginal cost of one more zfn is a few tens of milliseconds, so the
compiler invocations are the expensive part. This tool keeps every case file untouched and writes a
hidden batch root that imports the cases sharing one `ZContext` contract:

    tests/.z-batch-<hash>.zig

The root declares the context once, imports the cases as modules, and dispatches on argv[1] so the
engine can still run one case per process. Cases whose context cannot be shared safely stay
standalone; the plan marks them `legacy` and the engine compiles them exactly as before.

The plan is a tab-separated file consumed by work/run.sh:

    # case<TAB>unit_path<TAB>unit<TAB>run_arg
    # mode-scope: -OReleaseFast excludes 1 case(s): resume-after-done-panics
    basic-yield<TAB>tests/basic-yield.zig<TAB>basic-yield<TAB>-
    nested-2level<TAB>tests/.z-batch-<hash>.zig<TAB>batch-<hash><TAB>nested-2level

`run_arg` is `-` for a legacy unit (run the binary with no arguments). A batch unit receives the
case name, which is what its generated `main` dispatches on.

A case that declares `// mode-scope: safety-only` is left out of the plan entirely when the matrix
compiles with runtime safety off: it cannot hold there, so compiling it would spend a unit slot on
an expected red. The header line above states what was left out, and the engine prints it next to
the summary so a smaller total is never silent. `--no-batch` emits one legacy unit per case so the
per-case log instruments keep their shape while the same classification and scope rules apply.

The classifier is deliberately conservative. It batches a case only when its `ZContext` body
consists solely of `Result` and `ResumeArg` declarations whose types are canonical/interned, when
the case does not otherwise mention `ZContext`, and when no root-level hook (`panic`, cImport,
std_options) changes the meaning of being an imported module. Everything else is legacy. A case
that is not understood therefore loses speed, never semantics.

Compatible cases are grouped by the exact `ZContext` contract and by nothing else: a unit may
carry any number of cases sharing that contract. Corpus size is not a reason to split a unit; the
engine's compile budget is per unit (`work/run.sh`), and a case that must be isolated is run with
`ZIG_CO_NO_BATCH=1`.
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
sys.path.insert(0, str(Path(__file__).resolve().parent / "source-ast"))

from repo import REPO_ROOT, anchor  # noqa: E402
from mode_scope import MODES, ModeScopeError, read as read_mode_scope, safety_on  # noqa: E402
from strip_comments import strip_comments  # noqa: E402
from zig_source_ast_client import (  # noqa: E402
    SourceAstError,
    SourceText,
    fields_for_container,
    load_files,
    members_for_container,
)

PLAN_HEADER = "# case\tunit_path\tunit\trun_arg"
BATCH_PREFIX = ".z-batch-"
# Part of the unit id. Bump it when the key or the root shape changes so a stale root from the
# previous generator is not reused under the same name.
BATCH_VERSION = "v2"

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

IDENTIFIER = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")
CONTEXT_NAME = "ZContext"
CONTEXT_FIELDS = ("Result", "ResumeArg")
# A case compiled inside a batch root is imported into a generated module, so a builtin that
# resolves the compilation root or the current module's source would observe the batch root
# instead of the case file. Raw text is searched (comments and strings only cost speed), and the
# local-import walk below follows helpers that spell these builtins.
RESERVED_BUILTIN_CALL = re.compile(r"@(?:import|embedFile)\s*\(\s*\"(?:root|this)\"\s*\)")
LOCAL_ZIG_IMPORT = re.compile(r"@import\s*\(\s*\"([^\"]+\.zig)\"\s*\)")
# The declaration that introduces a context container. The container's own span starts at `struct`,
# so the prefix -- which carries the name -- has to be located separately when a scan has to ignore
# the declaration as a whole.
CONTEXT_DECL = re.compile(r"(?:pub\s+)?const\s+ZContext\s*=\s*")


def mentions_reserved_builtin(path: Path, text: str, visited: set[Path] | None = None) -> bool:
    """Return true when `text` or a locally imported `.zig` file names a root/this builtin.

    The import path is only followed as a text-level conservative check: every relative `.zig`
    import is read and scanned in turn, with a visited set so a cycle terminates. Any literal
    that does not resolve to a real file under the repository root is ignored; comments and
    strings are not stripped on purpose because a false positive only costs batch speed.
    """
    if RESERVED_BUILTIN_CALL.search(text):
        return True
    if visited is None:
        visited = set()
    resolved = path.resolve()
    if resolved in visited:
        return False
    visited.add(resolved)
    repo_root = REPO_ROOT.resolve()
    for match in LOCAL_ZIG_IMPORT.finditer(text):
        target = (resolved.parent / match.group(1)).resolve()
        try:
            target.relative_to(repo_root)
        except ValueError:
            continue
        if not target.is_file():
            continue
        try:
            imported_text = target.read_text(encoding="utf-8")
        except (OSError, UnicodeDecodeError):
            continue
        if mentions_reserved_builtin(target, imported_text, visited):
            return True
    return False


def context_contract(record, source: SourceText) -> tuple[str, str] | None:
    """Return the unit's `(Result, ResumeArg)` types, or None when it cannot be shared.

    `None` covers the shapes a batch root cannot carry, and they are one answer because each would
    change what the case means rather than only how fast it runs:

      * the file declares no `ZContext`, which the shared root supplies as `void` / `void`;
      * the context declares anything besides `Result` and `ResumeArg` -- a field, a hook, a nested
        declaration -- because copying that into the root would need names living outside the case;
      * either declaration is not one of the canonical spellings, because a named type in one file
        is a different type in another.

    The container and its declarations come from the index, so the read is exact: `Result` is a
    member declaration (`pub const Result = ...`), its type is the initializer or the annotated type,
    and a `{` inside a string literal cannot move the context's end the way a brace scan's read
    would. A `ZContext` whose body holds a nested container is not a member set at all, which is
    why fields are checked as well as members.
    """
    contexts = [c for c in record["containers"] if c["name"] == CONTEXT_NAME]
    if not contexts:
        return None
    if len(contexts) != 1 or contexts[0]["kind"] != "struct":
        return None
    context = contexts[0]
    declared: dict[str, str] = {}
    for member in members_for_container(record, context):
        if member["name"] not in CONTEXT_FIELDS or member["name"] in declared:
            return None
        declared[member["name"]] = normalize_type(source.slice(member["type_span"]))
    for field in fields_for_container(record, context):
        if field["name"] not in CONTEXT_FIELDS or field["name"] in declared:
            return None
        declared[field["name"]] = normalize_type(field["type_text"] or "")
    # A nested container inside the context is neither a field nor a member, so the two lists above
    # cannot see it. Its own container fact names the context as parent, which is the check -- and
    # the empty form is not a refusal: `pub const ResumeArg = struct {};` is a zero-sized type that
    # `safe_type` accepts, so an older case written that way still batches. The corpus spells the
    # same contract as `void`; a container with fields, or a nested declaration under any other
    # name, stays a refusal.
    for nested in (c for c in record["containers"] if c["parent"] == context["id"]):
        if nested["name"] not in CONTEXT_FIELDS or nested["name"] in declared:
            return None
        if fields_for_container(record, nested):
            return None
        if members_for_container(record, nested):
            return None
        declared[nested["name"]] = "struct{}"
    # A hook is a function, and the member/field lists above do not publish functions, so a
    # context whose only extra declaration is `pub fn on_finish(...)` would otherwise look
    # shareable and the batch root would silently drop the hook. The function's span decides:
    # anything written inside the context is a declaration the root cannot copy.
    context_span = context["span"]
    for function in record["functions"]:
        span = function["span"]
        if context_span["start"] <= span["start"] and span["end"] <= context_span["end"]:
            return None
    return (declared.get("Result", "void"), declared.get("ResumeArg", "void"))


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
    # `ZContext`, which the caller rejects below.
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


def classify(path: Path, record, source: SourceText) -> dict:
    """Return the classification for one case file.

    `kind` is `batch` for a case that can share a generated root, `legacy` otherwise. The legacy
    branch carries no reason into the plan: the matrix only needs to know how to run the case, and a
    refused shape is not an error.

    The record and the text arrive already loaded, because the caller indexes the whole corpus in
    one bridge invocation: one `zig run` per case would make the generator slower than the matrix it
    exists to speed up.
    """
    text = source.text
    code = strip_comments(text)
    result = {
        "path": path,
        "name": path.stem,
        "kind": "legacy",
        "unit_key": None,
        "context": None,
        "main_returns_error": False,
        "scope": "all",
    }
    try:
        result["scope"] = read_mode_scope(text, str(path))
    except ModeScopeError as error:
        sys.exit(f"cannot read the case's mode scope: {error}")
    mains = [function for function in record["functions"] if function["name"] == "main"]
    if len(mains) != 1:
        return result
    main_return = source.collapsed(mains[0]["return_type_span"])
    if main_return not in ("!void", "void"):
        return result
    result["main_returns_error"] = main_return == "!void"
    # A root can contain only one panic handler and one set of std_options; an imported module's
    # declarations of either would be ignored, which changes the case rather than speeding it up.
    if re.search(r"\bpub\s+const\s+panic\b", code) or "@cImport" in code or "std_options" in code:
        return result
    # The raw text is searched, not `code`: strip_comments blanks string literals, so a builtin
    # spelled `@import("root")`/`@import("this")`/`@embedFile(...)` would never match there. A
    # comment or string that mentions one only costs a legacy classification, which is the safe
    # direction; local helper imports are followed for the same conservative reason.
    if mentions_reserved_builtin(path, text):
        return result
    if re.search(r"(?m)^\s*(?:export|extern)\s+", code):
        return result

    contexts = [c for c in record["containers"] if c["name"] == CONTEXT_NAME]
    if not contexts:
        result["kind"] = "batch"
        result["unit_key"] = "default|void|void"
        result["context"] = None
        return result
    contract = context_contract(record, source)
    if contract is None:
        return result
    result_type, resume_type = contract
    if not safe_type(result_type) or not safe_type(resume_type):
        return result
    # The imported case keeps its own `ZContext` declaration, but Sema reads the root's. A case
    # that names its own context type in code would then see a different type and fail or, worse,
    # be pinned by a shape this shortcut did not intend.
    #
    # The declaration to exclude is `const ZContext = struct { ... }` as a whole, and the
    # container's span starts at `struct`: the prefix carries the name, so removing only the span
    # would leave `pub const ZContext = ;` behind and refuse every case that has a context.
    context = contexts[0]
    prefix = CONTEXT_DECL.search(text, 0, context["span"]["start"])
    start = prefix.start() if prefix else context["span"]["start"]
    outside = strip_comments(text[:start]) + strip_comments(text[context["span"]["end"] :])
    if CONTEXT_NAME in outside:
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
        "// Generated by work/gen-case-batches.py; do not edit.",
        "// One compilation unit per compatible ZContext. Every case below remains a standalone",
        "// source file; this root only imports them together and dispatches on argv[1].",
        "const batch = @import(\"lib/batch.zig\");",
        "",
    ]
    if context is not None:
        result_type, resume_type = context
        lines.extend(
            [
                "pub const ZContext = struct {",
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
    temporary = path.with_name(f"{path.name}.tmp.{os.getpid()}")
    try:
        temporary.write_text(text, encoding="utf-8")
        os.replace(temporary, path)
    except BaseException:
        temporary.unlink(missing_ok=True)
        raise


def relative_to_repo(path: Path) -> str:
    return path.resolve().relative_to(REPO_ROOT).as_posix()


def build_plan(root_dir: Path) -> list[dict]:
    if not root_dir.is_dir():
        sys.exit(f"case directory not found: {root_dir}")
    files = sorted(
        path
        for path in root_dir.glob("*.zig")
        if path.is_file() and not path.name.startswith(BATCH_PREFIX) and not path.name.startswith(".")
    )
    if not files:
        sys.exit(f"no cases in {root_dir}")
    # One bridge invocation for the whole corpus: the index is a single `zig run`, and asking per
    # case would cost more than the matrix this generator accelerates.
    try:
        records = load_files([str(path) for path in files])
    except SourceAstError as error:
        sys.exit(f"cannot index the case corpus: {error}")
    cases = []
    for path in files:
        record = records[str(path)]
        cases.append(classify(path, record, SourceText(path, record)))
    names: dict[str, Path] = {}
    for case in cases:
        if case["name"] in names:
            sys.exit(f"duplicate case name {case['name']}: {names[case['name']]} and {case['path']}")
        names[case["name"]] = case["path"]
    return cases


def select_cases(cases: list[dict], mode: str) -> tuple[list[dict], list[dict]]:
    """Split the corpus into the cases this mode runs and the ones it cannot hold.

    A safety-only case is excluded only when runtime safety is off. It is not merely pointless
    there: the check it pins may be compiled out, so the case would report the absence of the
    feature it exists to prove, once per release run.
    """
    if safety_on(mode):
        return list(cases), []
    selected = [case for case in cases if case["scope"] != "safety-only"]
    excluded = [case for case in cases if case["scope"] == "safety-only"]
    return selected, excluded


def group_cases(cases: list[dict]) -> dict[str, list[dict]]:
    groups: dict[str, list[dict]] = {}
    for case in cases:
        if case["kind"] == "batch":
            groups.setdefault(case["unit_key"], []).append(case)
    for group in groups.values():
        group.sort(key=lambda item: item["name"])
    return groups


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


def plan_lines(
    cases: list[dict],
    units: dict[str, str],
    mode: str,
    excluded: list[dict],
    no_batch: bool,
) -> str:
    rows = [PLAN_HEADER]
    if excluded:
        names = " ".join(sorted(case["name"] for case in excluded))
        rows.append(f"# mode-scope: -O{mode} excludes {len(excluded)} case(s): {names}")
    for case in sorted(cases, key=lambda item: item["name"]):
        if no_batch or case["kind"] == "legacy":
            rows.append(f"{case['name']}\t{relative_to_repo(case['path'])}\t{case['name']}\t-")
        else:
            unit = units[case["unit_key"]]
            root = relative_to_repo(case["path"].parent / root_name(unit))
            rows.append(f"{case['name']}\t{root}\t{unit}\t{case['name']}")
    return "\n".join(rows) + "\n"


def check(cases: list[dict]) -> int:
    """Validate classification, the scope split and plan accounting for every mode.

    The split is checked for all four modes here, not only the one this invocation would run
    with: an exclusion that is right in Debug and wrong in ReleaseFast is exactly the defect the
    directive can introduce, and the gate has no other place to see it.
    """
    names: set[str] = set()
    for case in cases:
        if case["name"] in names:
            print(f"FAIL duplicate case name: {case['name']}", file=sys.stderr)
            return 1
        names.add(case["name"])
    for mode in MODES:
        selected, excluded = select_cases(cases, mode)
        groups = group_cases(selected)
        units = {key: unit_id(key) for key in groups}
        expected = [
            case for case in cases if case["scope"] == "safety-only" and not safety_on(mode)
        ]
        if sorted(case["name"] for case in excluded) != sorted(
            case["name"] for case in expected
        ):
            print(f"FAIL {mode}: the excluded set differs from the safety-only corpus", file=sys.stderr)
            return 1
        if len(selected) + len(excluded) != len(cases):
            print(f"FAIL {mode}: selected + excluded != total", file=sys.stderr)
            return 1
        for key, group in groups.items():
            if not group:
                print(f"FAIL empty batch group in {mode}: {key}", file=sys.stderr)
                return 1
            for case in group:
                if case["unit_key"] != key:
                    print(f"FAIL {case['name']} is filed under {key} in {mode}", file=sys.stderr)
                    return 1
        legacy = [case for case in selected if case["kind"] == "legacy"]
        batch_cases = sum(len(group) for group in groups.values())
        if batch_cases + len(legacy) != len(selected):
            print(f"FAIL {mode}: batch + legacy != total", file=sys.stderr)
            return 1
        for unit in units.values():
            if not re.fullmatch(r"batch-[0-9a-f]{16}", unit):
                print(f"FAIL malformed unit id: {unit}", file=sys.stderr)
                return 1
    selected, _ = select_cases(cases, "Debug")
    groups = group_cases(selected)
    legacy = len(selected) - sum(len(group) for group in groups.values())
    print(
        f"case-batches: {len(selected)} cases -> {len(groups) + legacy} units "
        f"({len(groups)} batch, {legacy} legacy); OK"
    )
    marked = sorted(case["name"] for case in cases if case["scope"] == "safety-only")
    if marked:
        print(f"mode-scope: {len(marked)} safety-only case(s): {' '.join(marked)}")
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
        "--optimize-mode",
        choices=MODES,
        help="optimize mode the plan is generated for; it decides which safety-only cases are "
        "left out (required unless --check)",
    )
    parser.add_argument(
        "--no-batch",
        action="store_true",
        help="emit one legacy unit per case so every case keeps its own compile log, instead of "
        "grouping compatible contexts",
    )
    parser.add_argument(
        "--check",
        action="store_true",
        help="validate the classification, the scope split and the plan accounting without "
        "writing anything",
    )
    parser.add_argument(
        "--gc",
        action="store_true",
        help="remove generated roots and leftover temporary files not named by this plan "
        "(manual cleanup; do not run concurrently)",
    )
    args = parser.parse_args(argv)

    root_dir = anchor(args.root_dir)
    cases = build_plan(root_dir)
    if args.check:
        return check(cases)

    if not args.optimize_mode:
        parser.error("--optimize-mode is required when writing a plan")
    if not args.plan:
        parser.error("--plan is required unless --check is given")
    selected, excluded = select_cases(cases, args.optimize_mode)
    groups = {} if args.no_batch else group_cases(selected)
    units = write_batch_roots(root_dir, groups) if groups else {}
    if args.gc:
        keep = {root_name(unit) for unit in units.values()}
        # Everything the generator can leave behind, not only the roots: a run killed between the
        # temporary write and the replace keeps `<root>.tmp.<pid>`, and that pattern is not a root
        # name, so a roots-only glob would never remove it (it is gitignored, so nothing else does
        # either).
        for stale in root_dir.glob(f"{BATCH_PREFIX}*"):
            if not stale.is_file() or stale.name in keep:
                continue
            stale.unlink()
    plan = plan_lines(selected, units, args.optimize_mode, excluded, args.no_batch)
    plan_path = anchor(args.plan)
    if not plan_path.parent.is_dir():
        sys.exit(f"plan directory does not exist: {plan_path.parent}")
    write_if_changed(plan_path, plan)
    legacy = len(selected) - sum(len(group) for group in groups.values())
    scope_note = ""
    if excluded:
        names = " ".join(sorted(case["name"] for case in excluded))
        scope_note = f", mode-scope: -O{args.optimize_mode} excludes {len(excluded)} ({names})"
    print(
        f"case-batches: {len(selected)} cases -> {len(groups) + legacy} units "
        f"({len(groups)} batch, {legacy} legacy){scope_note}"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
