"""The lowering pass's export surface, read from the source index.

`pub` on a declaration is the whole export surface of its file module: Zig has no package-level
privacy, so the only thing that keeps an internal helper internal is that no other file names it.
The split into `src/z_lowering/` gave every moved declaration `pub`, including helpers only their
own file calls, so the surface stopped saying which declarations are the module's contract.

A declaration is externally named when its identifier appears as a member or callee name in another
file. Both sets come from the source index's expression facts, so a comment or a string that
happens to spell the name does not count, and a call fact produced by a function declaration header
is dropped before counting (otherwise every `fn init(` would read as a use of every other file's
`init`). Import bindings are ordinary member facts (`@import("./x.zig").Name`), so a declaration
another file imports is named without resolving the alias.

The verdict is deliberately one-sided: a declaration is reported only when no other file can name
it. A member or callee that belongs to a different type with the same name keeps it `pub`, so a
caller removes only what the analysis proves unused; the audit never trades a false removal for a
smaller surface. That is what makes it usable as a gate: a red row is a real surplus, not a
judgement call.

The file-root alias needs its own check. The index records it as a root declaration, not as a
container, and it records the declaration span but not the initializer, so the alias is found by
reading the span the index publishes: `const Foo = @This()` is the file's own type, which an
importer already gets from `@import("Foo.zig")`. Publishing it would add a second, identical name
to the export surface, and it is the one `pub` the expression facts cannot see.

A file-root `pub const` or `pub var` is a declaration like the functions and containers above, and
the split moved data tables there too (`TagSets`, `FrameLayout`'s constants). It is audited by the
same rule: the span starts at `pub` when the declaration is public, so the visibility is the span's
first token. The `@This()` alias is skipped here because it has its own check and its own message.
"""

from __future__ import annotations

import dataclasses
import os
import pathlib
import re
import stat
import sys
import tempfile

sys.dont_write_bytecode = True

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "source-ast"))

import lowering_sources  # noqa: E402 (sibling helper, located by its own marker)
from repo import REPO_ROOT  # noqa: E402 (sibling helper, located by its own marker)
from zig_source_ast_client import SourceAstError, SourceText, load_files  # noqa: E402

DEFAULT_FACADE = REPO_ROOT / "src" / "z_lowering.zig"
DEFAULT_REFS = REPO_ROOT / "src"

DECLARATION_FN = re.compile(r"\bfn\s+([A-Za-z_][A-Za-z0-9_]*)")
PUB_TOKEN = re.compile(rb"(?<![\w@])pub(?=\s)")


@dataclasses.dataclass(frozen=True)
class Declaration:
    """One audited declaration: where its `pub` token sits and where to report it."""

    path: pathlib.Path
    name: str
    kind: str
    pub_start: int
    line: int


@dataclasses.dataclass(frozen=True)
class RootAlias:
    """A file-root `@This()` alias that kept the export keyword."""

    path: pathlib.Path
    name: str
    line: int
    pub_start: int


@dataclasses.dataclass(frozen=True)
class Audit:
    """The verdict for one facade: what was read and which declarations are private in practice."""

    files: int
    declarations: int
    candidates: tuple[Declaration, ...]
    root_aliases: tuple[RootAlias, ...]
    evidence: dict[tuple[pathlib.Path, str], pathlib.Path]


def function_pub_start(data: bytes, start: int) -> int | None:
    """Return the `pub` position of a function span, or None when it is private.

    A function span starts at `pub` when the function is public and at `fn` otherwise, so the
    visibility is the first token of the span rather than part of its line prefix.
    """
    return start if data.startswith(b"pub ", start) else None


def container_pub_start(data: bytes, start: int, name: str) -> int | None:
    """Return the `pub` position of a container declaration, or None when it is private.

    A container span starts at its literal body (`struct`/`enum`/`union`), so the keyword sits in
    the line prefix together with the `const` and the name. A prefix that does not hold both means
    the declaration is wrapped onto another line; refuse rather than guess.
    """
    line_start = data.rfind(b"\n", 0, start) + 1
    prefix = data[line_start:start]
    if b"const" not in prefix or name.encode() not in prefix:
        raise SourceAstError(
            f"container {name}: declaration header is not on the body's line; "
            "visibility cannot be read without a window"
        )
    match = PUB_TOKEN.search(prefix)
    return None if match is None else line_start + match.start()


def declarations(path: pathlib.Path, record: dict, data: bytes) -> list[Declaration]:
    """Return the public functions, containers, and root consts/vars a file declares."""
    found: list[Declaration] = []
    for field, kind, pub_start in (
        ("functions", "fn", function_pub_start),
        ("containers", "container", container_pub_start),
    ):
        for item in record[field]:
            start = item["span"]["start"]
            owner = pub_start(data, start) if kind == "fn" else pub_start(data, start, item["name"])
            if owner is None:
                continue
            found.append(Declaration(
                path=path,
                name=item["name"],
                kind=kind,
                pub_start=owner,
                line=data.count(b"\n", 0, start) + 1,
            ))
    for item in record["root_declarations"]:
        kind = item["kind"]
        name = item["name"]
        if kind not in ("const", "var") or name is None:
            continue
        start, end = item["span"]["start"], item["span"]["end"]
        if not 0 <= start <= end <= len(data):
            raise SourceAstError(f"root declaration {name}: span {item['span']} is outside the file")
        if not data.startswith(b"pub ", start):
            continue
        if is_this_alias(data, start, end, name):
            continue
        found.append(Declaration(
            path=path,
            name=name,
            kind=kind,
            pub_start=start,
            line=data.count(b"\n", 0, start) + 1,
        ))
    return found


def is_this_alias(data: bytes, start: int, end: int, name: str) -> bool:
    """Whether a root declaration is the file's own `@This()` alias.

    The root declaration span ends before the semicolon, but keep that tolerant: the alias check is
    the one place the span shape is read as text, and a trailing semicolon is not a second name.
    """
    text = b"".join(data[start:end].split())
    if text.endswith(b";"):
        text = text[:-1]
    return text == b"pubconst" + name.encode("ascii") + b"=@This()"


def declaration_name_offsets(record: dict, source: SourceText) -> set[int]:
    """Return the name-token offsets of this file's function declarations.

    A declaration `fn foo(` lexes as a call (`foo(...)`), so its call fact would otherwise read as
    a use of `foo` and keep every other file's `foo` public.
    """
    offsets: set[int] = set()
    for function in record["functions"]:
        span = {"start": function["span"]["start"], "end": function["body_span"]["start"]}
        header = source.slice(span)
        marker = f"fn {function['name']}"
        at = header.find(marker)
        if at >= 0:
            offsets.add(span["start"] + at + len("fn "))
    return offsets


def named_by_file(record: dict, source: SourceText) -> set[str]:
    """Return the identifiers one file selects as a member or callee in an expression."""
    names: set[str] = set()
    own_declarations = declaration_name_offsets(record, source)
    for fact in record["token_facts"]:
        if fact["kind"] == "member":
            names.add(source.slice(fact["name"]))
        elif fact["kind"] == "call":
            if fact["name"]["start"] in own_declarations:
                continue
            callee = source.slice(fact["name"])
            if not callee.startswith("@"):
                names.add(callee)
    return names


def root_aliases_in(path: pathlib.Path, record: dict, source: SourceText) -> list[RootAlias]:
    """Return the public file-root `const Foo = @This();` declarations of one file.

    The span comes from the index and covers the visibility keyword, so a published alias reads
    `pub const Foo = @This()` and a private one `const Foo = @This()`. Only the initializer is read
    from the span; the index records the declaration but not the expression it is bound to.
    """
    found: list[RootAlias] = []
    for declaration in record["root_declarations"]:
        name = declaration["name"]
        if declaration["kind"] != "const" or name is None or declaration["is_import"]:
            continue
        text = source.slice(declaration["span"])
        if "".join(text.split()) != f"pubconst{name}=@This()":
            continue
        start = declaration["span"]["start"]
        found.append(RootAlias(
            path=path,
            name=name,
            line=source.line_of(start),
            pub_start=start,
        ))
    return found


def analyze(facade: pathlib.Path = DEFAULT_FACADE, refs: pathlib.Path = DEFAULT_REFS) -> Audit:
    """Index the pass and its referencers, then return every declaration no other file names."""
    facade = pathlib.Path(facade).resolve()
    refs = pathlib.Path(refs).resolve()
    decl_paths = [pathlib.Path(path) for path in lowering_sources.pass_paths(facade)]
    # A file that never spells the facade stem cannot import the pass or one of its internal
    # modules, so it cannot name a declaration the audit sees. This is a raw-bytes prefilter for
    # which files to index, not a verdict: every name still comes from the expression facts.
    stem = facade.stem.encode()
    referencers = [
        path.resolve() for path in sorted(refs.rglob("*.zig")) if stem in path.read_bytes()
    ]
    ref_paths = sorted(set(decl_paths) | set(referencers))
    records = load_files([str(path) for path in ref_paths])
    names = {
        path: named_by_file(records[str(path)], SourceText(path, records[str(path)]))
        for path in ref_paths
    }

    candidates: list[Declaration] = []
    root_aliases: list[RootAlias] = []
    evidence: dict[tuple[pathlib.Path, str], pathlib.Path] = {}
    declaration_count = 0
    for path in decl_paths:
        data = path.read_bytes()
        source = SourceText(path, records[str(path)])
        root_aliases.extend(root_aliases_in(path, records[str(path)], source))
        for decl in declarations(path, records[str(path)], data):
            declaration_count += 1
            for other in ref_paths:
                if other != path and decl.name in names[other]:
                    evidence[(path, decl.name)] = other
                    break
            else:
                candidates.append(decl)
    candidates.sort(key=lambda decl: (str(decl.path), decl.line))
    root_aliases.sort(key=lambda alias: (str(alias.path), alias.line))
    return Audit(
        files=len(decl_paths),
        declarations=declaration_count,
        candidates=tuple(candidates),
        root_aliases=tuple(root_aliases),
        evidence=evidence,
    )


def apply(declarations_to_fix: tuple[Declaration, ...] | list[Declaration]) -> int:
    """Remove each reported `pub` token; return how many bytes the rewrite removed."""
    by_file: dict[pathlib.Path, list[int]] = {}
    for decl in declarations_to_fix:
        by_file.setdefault(decl.path, []).append(decl.pub_start)
    removed = 0
    for path, starts in sorted(by_file.items()):
        removed += rewrite(path, starts)
    return removed


def rewrite(path: pathlib.Path, starts: list[int]) -> int:
    """Remove the `pub` token and its trailing space at each offset; return the bytes removed."""
    data = path.read_bytes()
    out: list[bytes] = []
    previous = 0
    removed = 0
    for start in sorted(starts):
        if data[start:start + 3] != b"pub":
            raise SourceAstError(f"{path}: offset {start} no longer holds `pub`")
        end = start + 3
        while end < len(data) and data[end:end + 1] in (b" ", b"\t"):
            end += 1
        out.append(data[previous:start])
        previous = end
        removed += end - start
    out.append(data[previous:])
    rewritten = b"".join(out)
    # mkstemp creates 0600 and os.replace keeps that, so carry the original mode over; a source
    # file that lost its mode in a rewrite is the shape `work-tree` refuses to let pass.
    mode = stat.S_IMODE(os.stat(path).st_mode)
    handle, tmp_path = tempfile.mkstemp(dir=path.parent, prefix=".audit-pub-", suffix=".tmp")
    try:
        with os.fdopen(handle, "wb") as stream:
            stream.write(rewritten)
        os.chmod(tmp_path, mode)
        os.replace(tmp_path, path)
    except BaseException:
        if os.path.exists(tmp_path):
            os.unlink(tmp_path)
        raise
    return removed
