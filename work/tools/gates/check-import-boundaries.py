#!/usr/bin/env python3
"""Hold the facade/internal-directory boundary of fork-owned Zig modules.

Zig's `pub` is visibility on a declaration in one file's top-level container; there is no
package-level privacy. The community convention is structural instead: `foo.zig` is the module's
public facade and `foo/*.zig` are its internal implementation. Outside code imports the facade,
never a file in the directory. Internal files may be `pub` to each other -- that visibility stops
at the facade, because nobody outside is supposed to import them directly.

This gate enforces that shape for module pairs the fork added. Upstream already has nested facade
exceptions (a facade inside another facade's directory importing its siblings), so retrofitting
every upstream pair would be a divergence, not a check. A pair is fork-owned when its facade is
absent from the pinned upstream tag; the baseline decides, so there is no file-name allowlist.

An import is read from the source index's call fact and its `arg_literals`, never from a regex over
source lines. Raw bytes are used only to choose which files to index: a file that does not mention
the facade stem cannot contain a path into that facade's directory. The verdict is always read from
the AST bridge. Both external imports and internal reachability are checked: an internal file no
facade can reach is dead code that imports nothing, which is the same boundary failure from the
other side. The scanned importers are the compiler's source trees, `src/` and `lib/`.

Usage: python3 work/tools/gates/check-import-boundaries.py [--root DIR] [--baseline DIR]
Exit status is 0 when the boundary holds, 1 when it is broken, 2 on a usage or index error.
"""

from __future__ import annotations

import argparse
import pathlib
import subprocess
import sys

sys.dont_write_bytecode = True

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "lib"))
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "source-ast"))

from repo import REPO_ROOT  # noqa: E402 (sibling helper, located by its own marker)
from zig_source_ast_client import SourceAstError, SourceText, load_files  # noqa: E402

DEFAULT_TAG = "0.15.2"
SOURCE_DIRS = ("src", "lib")


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument("--root", type=pathlib.Path, default=REPO_ROOT)
    parser.add_argument("--baseline", type=pathlib.Path, default=None)
    parser.add_argument("--tag", default=DEFAULT_TAG)
    return parser.parse_args(argv)


def git(baseline: pathlib.Path, *args: str) -> subprocess.CompletedProcess[bytes]:
    return subprocess.run(
        ["git", f"--git-dir={baseline}", *args], capture_output=True, check=False
    )


def require_baseline(baseline: pathlib.Path, tag: str) -> None:
    if not (baseline / "HEAD").exists():
        raise SystemExit(f"import boundaries: no baseline clone at {baseline}")
    done = git(baseline, "rev-parse", "--verify", f"refs/tags/{tag}^{{commit}}")
    if done.returncode != 0:
        raise SystemExit(f"import boundaries: baseline has no tag {tag}: {done.stderr.decode().strip()}")


def in_baseline(baseline: pathlib.Path, tag: str, relative: str) -> bool:
    return git(baseline, "cat-file", "-e", f"{tag}:{relative}").returncode == 0


def source_files(root: pathlib.Path) -> list[pathlib.Path]:
    files: list[pathlib.Path] = []
    for directory in SOURCE_DIRS:
        base = root / directory
        if base.is_dir():
            files.extend(path.resolve() for path in sorted(base.rglob("*.zig")))
    return files


def fork_facades(
    files: list[pathlib.Path], baseline: pathlib.Path, tag: str, root: pathlib.Path
) -> list[tuple[pathlib.Path, pathlib.Path]]:
    """Return (facade, internal directory) pairs the upstream tag does not declare."""
    pairs = []
    for path in files:
        internal_dir = path.with_suffix("")
        if not internal_dir.is_dir() or not any(internal_dir.glob("*.zig")):
            continue
        relative = path.relative_to(root).as_posix()
        if in_baseline(baseline, tag, relative):
            continue
        pairs.append((path, internal_dir.resolve()))
    return pairs


def import_facts(
    path: pathlib.Path, record: dict, source: SourceText
) -> list[tuple[str, int]]:
    """Return (literal path, line) for every `@import` in one indexed source file."""
    facts = []
    for fact in record["token_facts"]:
        if fact["kind"] != "call" or source.slice(fact["name"]) != "@import":
            continue
        literals = fact["arg_literals"]
        if len(literals) != 1 or not literals[0]["complete"]:
            raise SourceAstError(
                f"{path}: an @import path is not one complete string literal; "
                "the boundary cannot be read from a concatenated or computed path"
            )
        text = source.slice(literals[0]["span"])
        if len(text) < 2 or text[0] != '"' or text[-1] != '"':
            raise SourceAstError(f"{path}: an @import argument is not a string literal: {text!r}")
        facts.append((text[1:-1], source.line_of(fact["span"]["start"])))
    return facts


def internal_target(literal: str, importer: pathlib.Path):
    if not literal.endswith(".zig"):
        return None
    return (importer.parent / literal).resolve()


def main(argv: list[str]) -> int:
    args = parse_args(argv)
    root = pathlib.Path(args.root).resolve()
    baseline = (args.baseline if args.baseline is not None else root / ".git-upstream").resolve()
    require_baseline(baseline, args.tag)

    files = source_files(root)
    facades = fork_facades(files, baseline, args.tag, root)
    internal_by_facade = {
        directory: sorted(path for path in files if directory in path.parents)
        for _, directory in facades
    }
    internal_files = {path for paths in internal_by_facade.values() for path in paths}
    facade_paths = {path for path, _ in facades}

    # Bytes decide only which files are worth indexing. The verdict below comes from call facts.
    stems = {directory.name.encode() for _, directory in facades}
    candidates = set(internal_files) | facade_paths
    for path in files:
        if path in candidates:
            continue
        raw = path.read_bytes()
        if any(stem in raw for stem in stems):
            candidates.add(path)

    if not candidates:
        print("import boundaries OK: 0 facade(s), 0 internal file(s), 0 external import(s)")
        return 0

    try:
        records = load_files([str(path) for path in sorted(candidates)])
    except SourceAstError as error:
        print(f"import boundaries: cannot read source index: {error}", file=sys.stderr)
        return 2

    problems: list[str] = []
    edges: dict[pathlib.Path, set[pathlib.Path]] = {}
    for path in sorted(candidates):
        source = SourceText(path, records[str(path)])
        for literal, line in import_facts(path, records[str(path)], source):
            target = internal_target(literal, path)
            if target is None:
                continue
            for facade, directory in facades:
                if target != directory and directory not in target.parents:
                    continue
                relative = target.relative_to(root).as_posix()
                if path == facade or path.parent == directory or directory in path.parents:
                    edges.setdefault(path, set()).add(target)
                else:
                    problems.append(
                        f"{path.relative_to(root).as_posix()}:{line}: external import of "
                        f"internal module {relative} from outside "
                        f"{facade.relative_to(root).as_posix()}; import the facade instead"
                    )
                break

    for facade, directory in facades:
        reached = {facade}
        frontier = [facade]
        while frontier:
            current = frontier.pop()
            for target in edges.get(current, ()):
                if target not in reached:
                    reached.add(target)
                    frontier.append(target)
        missing = sorted(set(internal_by_facade[directory]) - reached)
        for path in missing:
            problems.append(
                f"{facade.relative_to(root).as_posix()}: internal file "
                f"{path.relative_to(root).as_posix()} is not reachable from the facade"
            )

    for problem in problems:
        print(f"import boundaries: FAIL -- {problem}", file=sys.stderr)
    if problems:
        return 1
    print(
        f"import boundaries OK: {len(facades)} facade(s), "
        f"{len(internal_files)} internal file(s), 0 external import(s)"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
