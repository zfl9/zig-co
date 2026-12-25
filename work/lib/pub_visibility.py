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

The member fact carries the receiver span, not only its name. A declaration is externally named
only when a member fact's receiver resolves to that declaration (or the mention cannot be resolved
at all); a receiver that resolves to another declaration is that declaration's use, not this one's.
This matters because a qualified spelling such as `PointerFlow.Placement` is a member fact named
`Placement` and would otherwise keep every `Placement` in the pass public. The index publishes each
function's first parameter type. A function whose first parameter is its own namespace's value or
pointer is a method: Zig's method call syntax lets an importer write `writer.appendInst(...)` for
AirWriter's file-root function, and the local's type is outside these facts, so an unresolved
receiver keeps it public. Every other declaration is selected through its namespace and needs a
resolved receiver: static functions (including ones with no parameter), containers, and
`const`/`var` declarations. `allocator.alloc` therefore does not keep an unrelated static `alloc`
public, and a bare `entries` does not keep another container's `entries` public. `anytype` is
treated as a method because method call syntax can still rewrite `module.call(...)` to
`call(module, ...)`.

Nested declarations have no module path of their own. A `pub` inside a private container is still
reachable when that container escapes through a public signature, field, or root declaration, so
the audit first derives the containers that leave the file and reads a nested member's evidence only
when its owner chain is in that set. A member's own header cannot expose its owner: the method is
callable only after an importer can already name the container. A generic function returning a type
exposes its whole body through a public alias even though the anonymous container has no name in
the index. A member of a container no public declaration exposes is reported however often its bare
name appears elsewhere.

Two receiver shapes may keep unresolved member evidence. The first is a method: its first parameter
is its own namespace's value or pointer, so `instance.method(...)` names it without naming the
container, and the index cannot infer the receiver's type. The second is a `const`/`var` declared at
namespace level -- at the file root or directly in a container, which is the same thing to Zig, since
a file root is an ordinary struct. Such a declaration holds a value with static storage, and
`value.method(...)` calls through it. The declaration's type span (the annotation, or the
initializer when the declaration infers one) may name the container whose member the call selects:
when it resolves, the member is classified strictly, exactly like a `Namespace.member` receiver.
When it does not resolve (a call initializer, a relative alias, a type outside the indexed set), the
fact is kept by name, because the value may be an instance of the audited container or a namespace
alias. A static function, a container, and a namespace-level `const`/`var` still have to be selected
through their namespace otherwise; a bare name in another file is not enough.

A nested declaration is held to the same rule as a file-root one. Zig's grammar already says how each
kind is reached: a static function, a container, and a `const`/`var` member are spelled
`Namespace.name` at any depth, so their receiver is a type the resolver knows -- including the
namespace a builder's `return struct` introduces (`pub const Exposed = Builder(void)` makes
`Exposed.visit()` name that literal's `visit`). Exactly four shapes stay conservative:

  * a **method** reached through an instance (`instance.method(...)` becomes
    `method(instance, ...)`, so only the callee's name is left to go on);
  * a **member read** (`Alias.entries` where `Alias` is a local type alias or a `comptime` type
    parameter -- Zig refuses the same spelling on a value, so a local receiver of a read is a
    namespace and may name the declaration);
  * any **member fact through a namespace-level `const`/`var`** whose declared type the facts
    cannot resolve (`const value = load();` then `value.method()`, or a field chain off such a
    value). The value may be an instance of the audited container or a namespace alias, so the
    name is kept; a resolvable type is classified strictly instead;
  * a **decl literal call** (`.name(args...)`), whose expected type selects the namespace and is
    not inferred here: its empty-receiver call fact keeps a same-named static function on an
    exposed container; non-call `.name` literals stay ignored because enum literals and struct
    designators resolve no declaration.

The owner-exposure check still bounds what a nested `pub` can expose: the container must leave the
file through a public signature, field, or root alias.

The verdict is deliberately one-sided: a declaration is reported only when no other file can name
it. The audit never trades a false removal for a smaller surface, so a red row is a real surplus,
not a judgement call.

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

THIS_ALIAS = re.compile(rb"\b(?:pub\s+)?const\s+([A-Za-z_]\w*)\s*=\s*@This\(\)")
# `Builder(args)`, the initializer shape that binds a name to a builder-returned container.
BUILDER_CALL = re.compile(r"([A-Za-z_]\w*)\s*\(.*\)", re.S)
# A namespace-level value declaration may hold a pointer to its container (`const it: *Counter`);
# a method call through the value auto-derefs it, so the pointer spelling names the same container.
POINTER_TYPE_PREFIX = re.compile(r"^\*\s*(?:const\s+)?(?:align\s*\([^)]*\)\s*)?")

DEFAULT_FACADE = REPO_ROOT / "src" / "z_lowering.zig"
DEFAULT_REFS = REPO_ROOT / "src"

PUB_TOKEN = re.compile(rb"(?<![\w@])pub(?=\s)")


def nonempty_span(span: dict | None) -> dict | None:
    """Return `span` when it covers bytes, else `None` (the index spells "absent" as `{0, 0}`)."""
    if span is None or span["end"] <= span["start"]:
        return None
    return span


@dataclasses.dataclass(frozen=True)
class Declaration:
    """One audited declaration: where its `pub` token sits and where to report it."""

    path: pathlib.Path
    name: str
    kind: str
    pub_start: int
    line: int
    owner: tuple[str, ...] = ()
    root: bool = True
    receiver_callable: bool = False

    @property
    def identity(self) -> tuple[pathlib.Path, tuple[str, ...], str]:
        """Return the declaration's owner-qualified identity.

        A root container and its `pub const` spelling share this identity; the owner path says
        which container a method or nested container belongs to. The receiver resolver compares
        this value, not the bare name, so a same-named declaration elsewhere is not evidence.
        """
        return (self.path, self.owner, self.name)

    @property
    def requires_resolved_receiver(self) -> bool:
        """Whether every use must select this declaration through its namespace.

        Only a method can be called as `instance.name(...)` on a local whose type the index does
        not infer. Static functions, containers, and nested `const`/`var` declarations need a
        member fact whose receiver resolves to this declaration.
        """
        return not (self.kind == "fn" and self.receiver_callable)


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


@dataclasses.dataclass(frozen=True)
class Symbol:
    """A declaration or container visible from a file or container scope."""

    path: pathlib.Path
    owner: tuple[str, ...]
    name: str
    kind: str

    @property
    def identity(self) -> tuple[pathlib.Path, tuple[str, ...], str]:
        return (self.path, self.owner, self.name)


@dataclasses.dataclass(frozen=True)
class Scope:
    """A file root (`owner == ()`) or a container scope within that file."""

    path: pathlib.Path
    owner: tuple[str, ...] = ()


@dataclasses.dataclass(frozen=True)
class Target:
    """What a receiver path resolves to: a scope, a declaration, or a non-pass module.

    `unresolved_value` marks the one conservative answer: the path stopped at a namespace-level
    `const`/`var` whose declared type the facts cannot resolve. The caller then keeps the member by
    name instead of treating the unresolved receiver as missing evidence.
    """

    scope: Scope | None = None
    symbol: Symbol | None = None
    external: bool = False
    unresolved_value: bool = False


@dataclasses.dataclass(frozen=True)
class ReceiverPath:
    """The qualified selector before a member fact's dot.

    `start` is the index in the trimmed fact text where the selector starts. It is zero for a
    pure `<path>` or `@import("...")` receiver and nonzero when the index's broad receiver span
    carries a function header in front of the selector (`settle(self: *ValueRequests, plan: *Plan, result_ty: Type) Zcu.SemaError!void`);
    callers that need a whole declaration initializer require zero, while member facts use the
    selector wherever it starts.
    """

    start: int
    import_spec: str | None
    parts: tuple[str, ...]


@dataclasses.dataclass
class FileSymbols:
    """The per-file scope map and expression facts used to resolve member receivers.

    `base` on a member fact is a span, not a parsed selector, and the index's run start can include
    a preceding function-header `)` (`settle(self: *ValueRequests, plan: *Plan, result_ty: Type) Zcu.SemaError!void`). `parse_receiver` therefore
    reads only the trailing selector from the fact text; the rest of this class builds the symbol
    table those selectors resolve against.
    """

    path: pathlib.Path
    data: bytes
    record: dict
    source: SourceText
    container_paths: dict[int, tuple[str, ...]] = dataclasses.field(default_factory=dict)
    anonymous_paths: dict[int, tuple[str, ...]] = dataclasses.field(default_factory=dict)
    function_owners: dict[int, tuple[str, ...]] = dataclasses.field(default_factory=dict)
    scopes: dict[tuple[str, ...], dict[str, Symbol]] = dataclasses.field(default_factory=dict)
    root_declarations: dict[str, dict] = dataclasses.field(default_factory=dict)
    facts_by_name: dict[str, list[dict]] = dataclasses.field(default_factory=dict)
    initializer_by_span: dict[tuple[int, int], dict] = dataclasses.field(default_factory=dict)
    member_by_identity: dict[tuple[tuple[str, ...], str], dict] = dataclasses.field(default_factory=dict)
    member_by_span: dict[tuple[int, int], dict] = dataclasses.field(default_factory=dict)
    call_spans: set[tuple[int, int]] = dataclasses.field(default_factory=set)
    call_header_offsets: set[int] = dataclasses.field(default_factory=set)

    def __post_init__(self) -> None:
        self.root_declarations = {
            item["name"]: item
            for item in self.record["root_declarations"]
            if item["name"] is not None
        }
        self.build_containers()
        self.initializer_by_span = {
            (fact["span"]["start"], fact["span"]["end"]): fact
            for fact in self.record.get("initializers", ())
        }
        # A declaration's type span is published on the member fact (or the root fact); a literal
        # initializer fact carries the literal's own type expression, so it is preferred when it
        # exists. The identity map answers the member lookup below without rescanning the list.
        for member in self.record["members"]:
            owner = self.container_paths.get(member["container_id"])
            if owner is None:
                continue
            self.member_by_identity[(owner, member["name"])] = member
        self.build_scopes()
        self.build_facts()

    def build_containers(self) -> None:
        containers = {item["id"]: item for item in self.record["containers"]}

        def container_path(container_id: int, seen: set[int]) -> tuple[str, ...]:
            known = self.container_paths.get(container_id)
            if known is not None:
                return known
            if container_id in seen:
                raise SourceAstError(f"container {container_id}: parent chain is cyclic")
            item = containers[container_id]
            parent = item.get("parent")
            prefix = container_path(parent, seen | {container_id}) if parent in containers else ()
            path_tuple = prefix + (item["name"],)
            self.container_paths[container_id] = path_tuple
            return path_tuple

        for container_id in containers:
            container_path(container_id, set())
        # A `return struct { ... }` has no declaration to name it, so the index publishes it apart
        # from `containers` and its members would otherwise get no owner. Giving it a path is what
        # lets `Exposed.visit()` resolve: the alias `Exposed = Builder(void)` names a builder, and
        # the builder's returned literal is the namespace that holds `visit`. The synthetic name is
        # the index's own (`<return struct in Builder#1>`), which cannot collide with an identifier.
        builders = {item["id"]: item["name"] for item in self.record["functions"]}
        container_by_id = {item["id"]: item for item in self.record["containers"]}
        for container in self.record.get("anonymous_containers", ()):
            builder = builders.get(container["function"])
            if builder is None:
                raise SourceAstError(
                    f"anonymous container {container['name']}: no function {container['function']}"
                )
            # A builder written inside a named container nests its returned literal there, so the
            # synthetic path carries that prefix and resolves through the same chain.
            owner = self.builder_owner(container["function"], container_by_id)
            self.anonymous_paths[container["id"]] = owner + (container["name"],)
            for function in self.record["functions"]:
                start, end = function["span"]["start"], function["span"]["end"]
                if container["span"]["start"] <= start and end <= container["span"]["end"]:
                    self.function_owners[function["id"]] = self.anonymous_paths[container["id"]]
        for function in self.record["functions"]:
            if function["id"] in self.function_owners:
                continue
            start, end = function["span"]["start"], function["span"]["end"]
            owners = [
                item
                for item in self.record["containers"]
                if item["span"]["start"] <= start and end <= item["span"]["end"]
            ]
            if not owners:
                self.function_owners[function["id"]] = ()
                continue
            # A nested container is the function's owner; the path length is the nesting depth.
            owner = max(
                owners,
                key=lambda item: (
                    len(self.container_paths[item["id"]]),
                    -(item["span"]["end"] - item["span"]["start"]),
                ),
            )
            self.function_owners[function["id"]] = self.container_paths[owner["id"]]

    def builder_owner(
        self, builder_id: int, container_by_id: dict[int, dict]
    ) -> tuple[str, ...]:
        """Return the namespace a builder function is written in, or `()` at the file root."""
        builder = next(
            (item for item in self.record["functions"] if item["id"] == builder_id), None
        )
        if builder is None:
            return ()
        start, end = builder["span"]["start"], builder["span"]["end"]
        owners = [
            item
            for item in container_by_id.values()
            if item["span"]["start"] <= start and end <= item["span"]["end"]
        ]
        if not owners:
            return ()
        owner = max(
            owners,
            key=lambda item: (
                len(self.container_paths[item["id"]]),
                -(item["span"]["end"] - item["span"]["start"]),
            ),
        )
        return self.container_paths[owner["id"]]

    def build_scopes(self) -> None:
        def add(symbol: Symbol) -> None:
            self.scopes.setdefault(symbol.owner, {})[symbol.name] = symbol

        for container in self.record["containers"]:
            path_tuple = self.container_paths[container["id"]]
            add(Symbol(self.path, path_tuple[:-1], container["name"], "container"))
        for member in self.record["members"]:
            owner = self.container_paths.get(member["container_id"])
            if owner is None:
                raise SourceAstError(
                    f"member {member['name']}: no container {member['container_id']} in the index"
                )
            add(Symbol(self.path, owner, member["name"], member["kind"]))
        for function in self.record["functions"]:
            # `parent` names the enclosing function, so only a nested *function* is excluded here:
            # a method written in a builder's `return struct` has a parent too, and that literal is
            # exactly the namespace its owner path names.
            if function.get("parent") is not None and function["id"] not in self.function_owners:
                continue
            owner = self.function_owners.get(function["id"], ())
            add(Symbol(self.path, owner, function["name"], "fn"))
        root_containers = {
            container["name"]
            for container in self.record["containers"]
            if container.get("parent") is None
        }
        for item in self.record["root_declarations"]:
            name = item["name"]
            kind = item["kind"]
            if kind not in ("const", "var") or name is None or item.get("is_import"):
                continue
            if name in root_containers:
                continue
            add(Symbol(self.path, (), name, kind))

    def build_facts(self) -> None:
        self.call_header_offsets = declaration_name_offsets(self.record, self.source)
        for fact in self.record["token_facts"]:
            if fact["kind"] not in ("member", "call"):
                continue
            name = self.source.slice(fact["name"])
            self.facts_by_name.setdefault(name, []).append(fact)
            if fact["kind"] == "member":
                self.member_by_span[(fact["name"]["start"], fact["name"]["end"])] = fact
            else:
                self.call_spans.add((fact["name"]["start"], fact["name"]["end"]))

    def symbol_at(self, scope: Scope, name: str) -> Symbol | None:
        found = self.scopes.get(scope.owner, {}).get(name)
        if found is not None:
            return found
        if scope.owner == () and name in self.root_declarations:
            # An imported alias has no scope symbol by construction, but the receiver resolver
            # still needs it to reach the declaration behind `pub const name = @import(...).name`.
            return Symbol(self.path, (), name, self.root_declarations[name]["kind"])
        return None

    def initializer(self, item: dict) -> str:
        text = self.source.slice(item["span"]).strip()
        equals = text.find("=")
        if equals < 0:
            return ""
        value = text[equals + 1:].strip()
        if value.endswith(";"):
            value = value[:-1].rstrip()
        return value

    def declaration_type_text(self, symbol: Symbol) -> str | None:
        """Return the declared type of a namespace-level `const`/`var`, when the index publishes one.

        The type is the annotation, or the initializer for a declaration that infers it. The index
        publishes it for a root and a container-level declaration alike; a literal initializer fact
        carries the literal's own type expression, which is more precise than the inferred span on
        the declaration (that one covers the whole initializer expression), so the initializer fact
        wins when it exists. A declaration whose type is neither annotated nor a literal of a known
        type answers `None`, and the caller stays conservative.
        """
        span = None
        if symbol.owner == () and symbol.name in self.root_declarations:
            item = self.root_declarations[symbol.name]
            fact = self.initializer_by_span.get((item["span"]["start"], item["span"]["end"]))
            if fact is not None:
                span = nonempty_span(fact.get("type_span")) or nonempty_span(fact.get("annotation_span"))
            if span is None:
                # A non-literal initializer has no initializer fact; the declaration still
                # publishes its annotation (or the inferred initializer) as `type_span`.
                span = nonempty_span(item.get("type_span"))
        else:
            member = self.member_by_identity.get((symbol.owner, symbol.name))
            if member is None:
                return None
            fact = self.initializer_by_span.get((member["span"]["start"], member["span"]["end"]))
            if fact is not None:
                span = nonempty_span(fact.get("type_span")) or nonempty_span(fact.get("annotation_span"))
            if span is None:
                span = nonempty_span(member.get("type_span"))
        if span is None:
            return None
        text = self.source.slice(span).strip()
        return text or None

    def namespace_value_type(self, symbol: Symbol, workspace: Workspace, seen: frozenset = frozenset()) -> Target | None:
        """Return the container a namespace-level `const`/`var` value's declared type names.

        The declaration holds a value with static storage: at the file root or directly in a
        container, which is the same namespace shape to Zig because a file root is an ordinary
        struct. `value.method(...)` selects the member through that value, so a resolvable type
        gives the member the same owner-qualified identity a `Namespace.member` receiver has. A
        type the facts cannot name answers `None`, and the caller keeps the member by name; an
        alias that itself resolves to a value is followed until it names a container or stops.

        The annotation is spelled where the value is declared, so both the type text and the scope
        that resolves it come from the declaring file. Reading them through the referencing file
        would answer a same-named declaration there -- a different type with the same member name
        would then classify the member as somebody else's, and `--apply` would remove a `pub` the
        caller needs.
        """
        if symbol.kind not in ("const", "var"):
            return None
        key = (symbol.path, symbol.owner, symbol.name)
        if key in seen:
            return None
        file = self if symbol.path == self.path else workspace.file(symbol.path)
        text = file.declaration_type_text(symbol)
        if text is None:
            return None
        text = POINTER_TYPE_PREFIX.sub("", text, count=1).strip()
        receiver = parse_receiver(text)
        if receiver is None or receiver.start != 0:
            return None
        target = file.resolve_receiver(receiver, workspace, frozenset(), Scope(symbol.path, symbol.owner))
        if target is None or target.external:
            return None
        if target.scope is not None:
            return target
        if target.symbol is not None:
            return self.namespace_value_type(target.symbol, workspace, seen | {key})
        return None

    def root_target(self, name: str, workspace: Workspace, seen: frozenset, scope: Scope | None = None) -> Target | None:
        scope = scope or Scope(self.path)
        item = self.root_declarations.get(name) if scope.owner == () else None
        if item is not None and item.get("is_import"):
            # The initializer's trailing selector is part of the answer: `pub const Counter =
            # @import("./internal.zig").Counter` names the container, not the imported file's
            # root. Stopping at the import call would make `Counter.make()` look like a call of
            # a file-root `make` that does not exist, and the real `make` would lose its caller.
            target = self.initializer_target(item, workspace, seen)
            # An initializer that is not a plain import-and-select chain is not a namespace the
            # facts can name; the caller must treat it as outside the indexed set.
            return target if target is not None else Target(external=True)
        symbol = self.symbol_at(scope, name)
        if symbol is None and scope.owner != ():
            # A container body also sees the file's declarations; a name it does not declare itself
            # resolves at the root, the way Zig's lexical lookup does.
            return self.root_target(name, workspace, seen, Scope(self.path))
        if symbol is None:
            return None
        if symbol.kind == "container":
            return container_target(symbol)
        if symbol.kind == "fn":
            return Target(symbol=symbol)
        if symbol.kind not in ("const", "var"):
            return None
        key = (self.path, name)
        if key in seen:
            return None
        target = self.initializer_target(item, workspace, seen | {key})
        return target if target is not None else Target(symbol=symbol)

    def initializer_target(self, item: dict | None, workspace: Workspace, seen: frozenset) -> Target | None:
        if item is None:
            return None
        text = self.initializer(item)
        if "".join(text.split()) == "@This()":
            return Target(scope=Scope(self.path))
        # A call to a builder names the namespace its `return struct` introduces:
        # `pub const Exposed = Builder(void)` makes `Exposed.visit()` a use of the `visit` that
        # literal holds. Stopping at the callee would call every member of the returned container
        # unused. `parse_receiver` reads selectors and rejects a trailing call, so the callee is
        # matched here; the argument list is what makes it a type expression, not a value.
        builder = BUILDER_CALL.fullmatch(text.strip())
        if builder is not None:
            target = self.root_target(builder.group(1), workspace, seen)
            if target is not None and target.symbol is not None and target.symbol.kind == "fn":
                container = anonymous_container_of(workspace.file(target.symbol.path), target.symbol)
                if container is not None:
                    return container
        receiver = parse_receiver(text)
        if receiver is None or receiver.start != 0:
            return None
        return self.resolve_receiver(receiver, workspace, seen)

    def import_target(self, spec: str, workspace: Workspace) -> Target:
        resolved = resolve_import(self.path, spec)
        if resolved is None or resolved not in workspace.files:
            return Target(external=True)
        return Target(scope=Scope(resolved))

    def resolve_receiver(
        self,
        receiver: ReceiverPath,
        workspace: Workspace,
        seen: frozenset,
        start: Scope | None = None,
    ) -> Target | None:
        if receiver.import_spec is not None:
            target = self.import_target(receiver.import_spec, workspace)
            parts = receiver.parts
        else:
            if not receiver.parts:
                return None
            target = self.root_target(receiver.parts[0], workspace, seen, start)
            parts = receiver.parts[1:]
        for part in parts:
            if target is None or target.external:
                return target
            if target.scope is None:
                # The path runs through a value with static storage: its declared type may name the
                # container the next selector belongs to. When the type cannot be resolved the
                # answer is not "missing evidence" -- the value may be an instance or a namespace
                # alias -- so the marker sends the caller to the name-only fallback.
                if target.symbol is not None and target.symbol.kind in ("const", "var"):
                    resolved = self.namespace_value_type(target.symbol, workspace, seen)
                    if resolved is not None:
                        target = resolved
                    else:
                        return Target(symbol=target.symbol, unresolved_value=True)
                else:
                    return None
            other = workspace.file(target.scope.path)
            symbol = other.symbol_at(target.scope, part)
            if symbol is None:
                return None
            # A receiver's last selector can be a root alias re-exporting a container; follow it so
            # `facade.Exposed.member` names the member, not the alias.
            target = followed_symbol_target(other, symbol, workspace, seen)
        return target

    def classify_member(
        self,
        fact: dict,
        identity: tuple[pathlib.Path, tuple[str, ...], str],
        workspace: Workspace,
        read: bool,
    ) -> tuple[str, bool]:
        """Return how this member fact relates to the audited declaration.

        The first value is one of three answers, because two of them need opposite handling
        downstream: `exact` names the audited declaration, `other` names a different declaration
        the resolver could reach, and `unknown` means these facts cannot say -- no receiver at all,
        or a receiver rooted in a name no file-level fact types (`self.helper`, a function-local
        alias, a generic factory call). The second value marks the one `unknown` that must stay
        conservative: the receiver is a namespace-level `const`/`var` whose declared type the facts
        cannot resolve, so the member may name this declaration through a value or namespace alias.
        `read` separates a member read from a call, because a read off a value whose type resolved is
        a field access, and a field is not a declaration.
        """
        receiver = parse_receiver(self.source.slice(fact["base"]))
        if receiver is None:
            # A member read with no receiver (`entries`) is a local or an implicit `self`; it cannot
            # spell another file's declaration, so it is no evidence either way.
            return "unknown", False
        target = self.resolve_receiver(receiver, workspace, frozenset())
        if target is None:
            return "unknown", False
        if target.external:
            return "other", False
        if target.unresolved_value:
            return "unknown", True
        if target.scope is None:
            if target.symbol is not None and target.symbol.kind in ("const", "var"):
                resolved = self.namespace_value_type(target.symbol, workspace)
                if resolved is None:
                    return "unknown", True
                if read:
                    # The receiver is a value of that container type, not the type itself: a
                    # member read off it is a field access, and a field is not a declaration.
                    return "unknown", False
                target = resolved
            else:
                return "unknown", False
        other = workspace.file(target.scope.path)
        symbol = other.symbol_at(target.scope, self.source.slice(fact["name"]))
        if symbol is None:
            return "unknown", False
        if symbol.identity == identity:
            return "exact", False
        if not read and symbol.kind != "fn":
            # A call selects a function (or an alias of one); a container has no call value.
            return "unknown", False
        resolved = followed_symbol_target(other, symbol, workspace, frozenset())
        if resolved.symbol is not None and resolved.symbol.identity == identity:
            return "exact", False
        if resolved.symbol is not None and resolved.symbol.kind != "container":
            return "other", False
        if resolved.scope is not None:
            target = resolved
            other = workspace.file(target.scope.path)
            symbol = other.symbol_at(target.scope, self.source.slice(fact["name"]))
            if symbol is not None:
                return ("exact", False) if symbol.identity == identity else ("other", False)
        return "other", False


@dataclasses.dataclass
class Workspace:
    """All indexed files; import paths resolve against this set, not against the current file."""

    files: dict[pathlib.Path, FileSymbols]

    def file(self, path: pathlib.Path) -> FileSymbols:
        found = self.files.get(path)
        if found is None:
            raise SourceAstError(f"symbols: {path} is not part of the indexed set")
        return found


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


def resolve_import(path: pathlib.Path, spec: str) -> pathlib.Path | None:
    """Resolve a path import against its file; a named module (`std`, `root`) is external.

    Zig accepts a path import without the `./` prefix (`@import("foo.zig")`), so the extension is
    the discriminator. This matches `check-import-boundaries.py`, which owns the same boundary.
    """
    if not spec.endswith(".zig"):
        return None
    return (path.parent / spec).resolve()


def container_target(symbol: Symbol) -> Target:
    return Target(scope=Scope(symbol.path, symbol.owner + (symbol.name,)), symbol=symbol)


def anonymous_container_of(file: FileSymbols, symbol: Symbol) -> Target | None:
    """Return the namespace of the literal a builder function returns, when it returns one.

    `pub const Exposed = Builder(void)` binds a name to a type whose members live in the builder's
    `return struct { ... }`. The index publishes that literal apart from `containers` and records
    which function introduced it, so the answer is a lookup and not a guess. A builder that returns
    something else (a plain type, or a named container) has no `anonymous_containers` entry, and
    the caller then keeps whatever the alias itself resolved to.
    """
    builders = {
        item["id"]: item["name"]
        for item in file.record["functions"]
    }
    for container_id, path_tuple in file.anonymous_paths.items():
        container = next(
            item for item in file.record["anonymous_containers"] if item["id"] == container_id
        )
        if builders.get(container["function"]) == symbol.name and container["function"] in builders:
            owner = path_tuple[-1]
            return Target(
                scope=Scope(file.path, path_tuple),
                symbol=Symbol(file.path, path_tuple[:-1], owner, "container"),
            )
    return None


def target_for_symbol(symbol: Symbol) -> Target:
    if symbol.kind == "container":
        return container_target(symbol)
    return Target(symbol=symbol)


def followed_symbol_target(
    file: FileSymbols, symbol: Symbol, workspace: Workspace, seen: frozenset
) -> Target:
    """Resolve a root `const` alias to the declaration it is bound to.

    The facade re-exports pass declarations as `pub const name = @import("...").name`. Reading only
    the alias's identity would call every facade re-export a use of the facade declaration and
    discard the real declaration's evidence. Only root aliases are followed: a container-level
    alias has no initializer fact in this index, and treating it as a scope would be a guess.
    """
    target = target_for_symbol(symbol)
    if target.scope is not None or symbol.kind not in ("const", "var") or symbol.owner:
        return target
    item = file.root_declarations.get(symbol.name)
    if item is None:
        return target
    key = (file.path, symbol.name)
    if key in seen:
        return target
    followed = file.initializer_target(item, workspace, seen | {key})
    return followed if followed is not None else target


def is_identifier_char(char: str) -> bool:
    return char == "_" or ("0" <= char <= "9") or ("a" <= char <= "z") or ("A" <= char <= "Z")


def skip_space_back(text: str, position: int) -> int:
    while position > 0 and text[position - 1] in " \t\r\n":
        position -= 1
    return position


def identifier_back(text: str, end: int) -> tuple[int, str] | None:
    """Read one Zig identifier (plain or quoted) ending at `end`."""
    position = skip_space_back(text, end)
    if position == 0:
        return None
    if text[position - 1] == '"':
        index = position - 2
        while index >= 0:
            if text[index] == '"' and (index == 0 or text[index - 1] != "\\"):
                break
            index -= 1
        if index < 1 or text[index - 1] != "@":
            return None
        return (index - 1, text[index - 1:position])
    start = position
    while position > 0 and is_identifier_char(text[position - 1]):
        position -= 1
    if position == start:
        return None
    if not (text[position].isalpha() or text[position] == "_"):
        return None
    return (position, text[position:start])


def import_ending_at(text: str, close: int, *, bare_allowed: bool = False) -> tuple[str, int] | None:
    """Parse an `@import("...")` whose closing parenthesis is at `close`.

    A receiver span can start at the opening parenthesis, leaving `@import` outside it. That bare
    form is accepted only when the caller says the span starts there, so an arbitrary `(expr)` is
    still not taken for an import.
    """
    depth = 0
    open_index = None
    for index in range(close, -1, -1):
        if text[index] == ")":
            depth += 1
        elif text[index] == "(":
            depth -= 1
            if depth == 0:
                open_index = index
                break
    if open_index is None:
        return None
    marker = "@import"
    if open_index == 0:
        if not bare_allowed:
            return None
        prefix_end = 0
        spec_start = 0
    else:
        prefix_end = skip_space_back(text, open_index)
        if prefix_end < len(marker) or text[prefix_end - len(marker):prefix_end] != marker:
            return None
        if prefix_end > len(marker) and is_identifier_char(text[prefix_end - len(marker) - 1]):
            return None
        spec_start = prefix_end - len(marker)
    index = open_index + 1
    while index < close and text[index] in " \t\r\n":
        index += 1
    if index >= close or text[index] != '"':
        return None
    index += 1
    chars: list[str] = []
    while index < close:
        char = text[index]
        if char == '"':
            if text[index + 1:close].strip():
                return None
            return ("".join(chars), spec_start)
        if char == "\\":
            index += 1
            if index >= close:
                return None
            escaped = text[index]
            if escaped in ('"', "\\"):
                chars.append(escaped)
            else:
                chars.append("\\")
                chars.append(escaped)
            index += 1
            continue
        chars.append(char)
        index += 1
    return None


def parse_receiver(base: str) -> ReceiverPath | None:
    """Extract the trailing selector from a member fact's receiver span.

    Fact spans start where the index's run starts, which can be a function header rather than the
    selector (`settle(self: *ValueRequests, plan: *Plan, result_ty: Type) Zcu.SemaError!void`). Reading from the end keeps the selector and
    rejects a receiver that is a plain expression (`foo()`), whose member does not name a file or
    container declaration. An import is recognized only when the selector ends with its `)`.
    """
    text = base.strip()
    if not text:
        return None
    position = len(text)
    parts: list[str] = []
    while True:
        identifier = identifier_back(text, position)
        if identifier is None:
            break
        position, name = identifier
        parts.append(name)
        position = skip_space_back(text, position)
        if position > 0 and text[position - 1] == ".":
            position -= 1
            continue
        break
    parts.reverse()
    before = skip_space_back(text, position)
    if before > 0 and text[before - 1] == ")":
        imported = import_ending_at(text, before - 1, bare_allowed=text.startswith("("))
        if imported is not None:
            spec, start = imported
            return ReceiverPath(start=start, import_spec=spec, parts=tuple(parts))
    if not parts:
        return None
    return ReceiverPath(start=position, import_spec=None, parts=tuple(parts))


def receiver_callable_function(file: FileSymbols, function: dict, owner: tuple[str, ...]) -> bool:
    """Whether Zig's method call syntax can call this function through an instance of its own namespace.

    A function is a method when its first parameter is its enclosing namespace's value or pointer:
    `@This()` for a file root, an alias of `@This()`, or the containing container's name. Those
    calls can be written on a local whose type the index does not infer, so the audit keeps its
    unresolved member evidence. `anytype` is included because method call syntax can rewrite an instance call to
    `f(instance, ...)` and still type-check. Every other first parameter makes the function static:
    an importer must name its namespace, and that receiver resolves from the source facts.
    """
    if function.get("first_param_is_anytype"):
        return True
    span = function.get("first_param_type_span") or {}
    if not span.get("start", 0):
        return False
    text = " ".join(file.source.slice(span).split())
    while text.startswith("?"):
        text = text[1:].lstrip()
    while text.startswith("*"):
        text = text[1:].lstrip()
        if text.startswith("const "):
            text = text[len("const "):].lstrip()
    if not text:
        return False
    aliases = {match.group(1).decode("ascii") for match in THIS_ALIAS.finditer(file.data)}
    names = {"@This()"} | aliases
    if owner:
        names.add(owner[-1])
    return text in names


def declarations(path: pathlib.Path, record: dict, data: bytes, symbols: FileSymbols) -> list[Declaration]:
    """Return the public functions, containers, and consts/vars a file declares.

    A `pub const X = struct { ... };` is both a root declaration and a container; the two views
    share the same `pub` token and must produce one audit row, or `--apply` would remove the token
    twice. The first view (the container) is kept. Nested `const`/`var` declarations come from the
    member facts, which already publish their owner and the span starting at `pub`.
    """
    found: dict[int, Declaration] = {}
    for item in record["functions"]:
        start = item["span"]["start"]
        pub_start = function_pub_start(data, start)
        if pub_start is None:
            continue
        owner = symbols.function_owners.get(item["id"], ())
        root = item.get("parent") is None and owner == ()
        found.setdefault(pub_start, Declaration(
            path=path,
            name=item["name"],
            kind="fn",
            pub_start=pub_start,
            line=data.count(b"\n", 0, start) + 1,
            owner=owner,
            root=root,
            receiver_callable=receiver_callable_function(symbols, item, owner),
        ))
    for item in record["containers"]:
        start = item["span"]["start"]
        pub_start = container_pub_start(data, start, item["name"])
        if pub_start is None:
            continue
        owner = symbols.container_paths[item["id"]][:-1]
        root = item.get("parent") is None
        found.setdefault(pub_start, Declaration(
            path=path,
            name=item["name"],
            kind="container",
            pub_start=pub_start,
            line=data.count(b"\n", 0, start) + 1,
            owner=owner,
            root=root,
        ))
    for item in record["members"]:
        start = item["span"]["start"]
        if not data.startswith(b"pub ", start):
            continue
        owner = symbols.container_paths.get(item["container_id"])
        if owner is None:
            raise SourceAstError(
                f"member {item['name']}: no container {item['container_id']} in the index"
            )
        found.setdefault(start, Declaration(
            path=path,
            name=item["name"],
            kind=item["kind"],
            pub_start=start,
            line=data.count(b"\n", 0, start) + 1,
            owner=owner,
            root=False,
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
        found.setdefault(start, Declaration(
            path=path,
            name=name,
            kind=kind,
            pub_start=start,
            line=data.count(b"\n", 0, start) + 1,
            owner=(),
            root=True,
        ))
    return list(found.values())


def exposed_containers(file: FileSymbols) -> tuple[set[str], list[tuple[int, int]]]:
    """Containers and type-building functions a public declaration exposes.

    The source index publishes each container's parent, each field's type text, and each function's
    header span, so the closure follows declared types rather than guessing from bare names. A
    generic function that returns a type produces an anonymous container with no name in the index;
    a root `pub const WritableWalker = OperandWalker(*Sema)` exposes that function's whole body, so the
    second result carries the spans of type builders named by root public declarations. A type text
    that names a root alias (`const RefWindow = Window(Air.Inst.Ref)`) follows the alias to the
    builder it calls, and an exposed builder's body is followed in turn: that is the only view of a
    value whose type the index cannot name, and it is what makes a field of an exposed container
    reachable. Both sides are over-approximated on purpose: a collision keeps a member public
    instead of hiding one an importer can reach.
    """
    containers = {item["id"]: item for item in file.record["containers"]}
    names = {container_id: item["name"] for container_id, item in containers.items()}
    functions = file.record["functions"]
    by_name = {item["name"]: item for item in functions}
    exposed: set[str] = set()
    exposed_spans: list[tuple[int, int]] = []

    def function_body(function: dict) -> str:
        return file.source.slice({
            "start": function["body_span"]["start"],
            "end": function["span"]["end"],
        })

    # A type-building function's `return struct` has no declaration of its own, so exposing the
    # builder's body is the only way to say its members can leave the file. Only functions that
    # build a type qualify: a call to an ordinary function in a field's type text is not an escape.
    builders = {
        item["id"]: item
        for item in functions
        if (item.get("return_type_span") or {}).get("start", 0)
        and file.source.slice(item["return_type_span"]) == "type"
        or "return struct" in function_body(item)
    }
    # A root alias can bind a builder's result (`const RefWindow = Window(Air.Inst.Ref)`), and the
    # type text that carries the escape usually names the alias, not the builder: `Payload`'s fields
    # name `RefWindow`. Following the alias is what turns that field into the builder's exposure.
    aliases = {}
    for item in file.record["root_declarations"]:
        if item["name"] is None or item["kind"] not in ("const", "var"):
            continue
        text = file.source.slice(item["span"])
        aliases[item["name"]] = text.split("=", 1)[1] if "=" in text else ""
    exposed_builders: set[int] = set()

    def note_builders(text: str) -> None:
        for builder_id, builder in builders.items():
            if builder_id in exposed_builders:
                continue
            if re.search(rf"\b{re.escape(builder['name'])}\s*\(", text):
                exposed_builders.add(builder_id)

    def note(text: str, exclude: frozenset[str] = frozenset()) -> None:
        for name in names.values():
            if name not in exclude and re.search(rf"\b{re.escape(name)}\b", text):
                exposed.add(name)
        for alias, initializer in aliases.items():
            if re.search(rf"\b{re.escape(alias)}\b", text):
                note_builders(initializer)
        note_builders(text)

    def header(function: dict) -> str:
        return file.source.slice({
            "start": function["span"]["start"],
            "end": function["body_span"]["start"],
        })

    # The file's own type is already public through `@import`, so its fields expose whatever types
    # they name without a `pub` keyword on the field.
    for field in file.record["root_fields"]:
        note(file.source.slice(field["span"]))
    for function in functions:
        if function_pub_start(file.data, function["span"]["start"]) is not None:
            note(
                header(function),
                frozenset(file.function_owners.get(function["id"], ())),
            )
            return_span = function.get("return_type_span") or {}
            if return_span.get("start", 0) and file.source.slice(return_span) == "type":
                exposed_spans.append((function["span"]["start"], function["span"]["end"]))
    for container in containers.values():
        if container_pub_start(file.data, container["span"]["start"], container["name"]) is not None:
            exposed.add(container["name"])
    for item in file.record["root_declarations"]:
        if item["name"] is None or item["kind"] not in ("const", "var"):
            continue
        start = item["span"]["start"]
        if file.data.startswith(b"pub ", start):
            text = file.source.slice(item["span"])
            note(text)
            for name, builder in by_name.items():
                if not re.search(rf"\b{re.escape(name)}\b", text):
                    continue
                return_span = builder.get("return_type_span") or {}
                body = file.source.slice({
                    "start": builder["body_span"]["start"],
                    "end": builder["span"]["end"],
                })
                returns_type = return_span.get("start", 0) and file.source.slice(return_span) == "type"
                if returns_type or "return struct" in body:
                    exposed_spans.append((builder["span"]["start"], builder["span"]["end"]))

    while True:
        before = len(exposed)
        before_builders = len(exposed_builders)
        for builder_id in sorted(exposed_builders):
            builder = builders[builder_id]
            note(
                file.source.slice({
                    "start": builder["span"]["start"],
                    "end": builder["body_span"]["start"],
                }),
                frozenset(()),
            )
            note(function_body(builder))
        for container_id, container in containers.items():
            name = container["name"]
            if name in exposed:
                continue
            parent = container.get("parent")
            while parent in containers:
                if containers[parent]["name"] in exposed:
                    exposed.add(name)
                    break
                parent = containers[parent].get("parent")
        for field in file.record["fields"]:
            if names.get(field.get("container_id")) in exposed:
                note(field.get("type_text") or "")
        for function in functions:
            if any(part in exposed for part in file.function_owners.get(function["id"], ())):
                note(header(function))
        if len(exposed) == before and len(exposed_builders) == before_builders:
            exposed_spans.extend(
                (builders[builder_id]["span"]["start"], builders[builder_id]["span"]["end"])
                for builder_id in sorted(exposed_builders)
            )
            return exposed, exposed_spans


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


def local_rooted_receiver(file: FileSymbols, fact: dict) -> bool:
    """Whether a member fact's receiver is rooted in a name no file-scope fact declares.

    A receiver root that is not a file-scope symbol is a function-local binding: a parameter, a
    `const` inside a body, or the implicit `self` of a method. Its type is not in the index, so a
    member read off it can be a method call on an instance and nothing in these facts can say which
    declaration answers it -- the one shape that has to stay conservative.

    Any other root is a name the resolver does know: a namespace-level declaration, an import, or
    `@import("...")` directly. A namespace-level `const`/`var` is the one known root whose type may
    still be missing; `classify_member` answers that case separately (a resolvable type classifies
    strictly, an unresolvable one keeps the fact by name).
    """
    receiver = parse_receiver(file.source.slice(fact["base"]))
    if receiver is None or receiver.import_spec is not None or not receiver.parts:
        return False
    root = receiver.parts[0]
    return file.symbol_at(Scope(file.path), root) is None and root not in file.root_declarations


def keeps_declaration(decl: Declaration, workspace: Workspace, other: pathlib.Path) -> bool:
    """Whether one other file names this declaration.

    `exact` is the only unconditionally accepted verdict: it means the fact's receiver resolved to
    this declaration's owner-qualified identity, so a same-named member of another container is not
    evidence.

    What stays conservative are the facts whose receiver is a function-local binding
    (`local_rooted_receiver`) or a namespace-level `const`/`var` whose declared type the facts
    cannot resolve (`classify_member`'s second value):

      * a **method** called through an instance -- `value.method(...)` is rewritten to
        `method(value, ...)`, so the callee's name is the only handle these facts have;
      * a **member read** -- `Alias.entries` where `Alias` is a local type alias or a `comptime`
        type parameter. Zig refuses the same spelling on a value (`no field named 'entries' in
        struct`), so a read whose receiver is local must be a namespace and can name this
        declaration;
      * any **member fact through a namespace-level `const`/`var`** whose declared type is not in
        the facts -- the value may be an instance of this declaration's container or a namespace
        alias. When the declared type resolves, the fact is classified strictly like a
        `Namespace.member` receiver, so a same-named member of another container is not evidence;
      * a **decl literal call** -- `.name(args...)` selects `name` from the expected type's
        namespace, which these facts do not carry. A call fact whose member has an empty receiver
        keeps a same-named static function on an exposed container; a member read without a call
        stays ignored because an enum literal or struct designator resolves no declaration.

    Every other shape is spelled `Namespace.name` by the language and must resolve. In particular a
    **static function** is never callable through an instance (`instance.staticFn()` does not
    compile), so an unresolved call of a static function's name is missing evidence, not a use.
    Nested declarations are held to the same rule: the owner-exposure check in `analyze` bounds what
    a nested `pub` may expose, it does not relax how a use is proven.
    """
    file = workspace.file(other)
    for fact in file.facts_by_name.get(decl.name, ()):
        member = file.member_by_span.get((fact["name"]["start"], fact["name"]["end"]))
        if fact["kind"] == "call":
            if fact["name"]["start"] in file.call_header_offsets:
                continue
            if member is None:
                # An unqualified call of this name resolves through scope, never through a
                # namespace, so it can only name a local or this same file. Not evidence.
                continue
            # A decl literal call `.name(args...)` has an empty member receiver: the expected type
            # names the namespace, which these facts do not infer. Count it only for a static
            # function on an exposed container; the caller has already filtered unexposed owners.
            if not nonempty_span(member.get("base")) and decl.kind == "fn" and decl.owner:
                return True
            probe = member
            # `other.add()` emits both a call fact and its receiver's member fact. The member
            # alone is not a read: the call is what makes the receiver a value, and only a method
            # can be called through a value.
            read = False
        else:
            # A member fact with a matching call fact is half of that call; skip it here so the
            # call decides, once, whether the receiver may be an instance.
            if (fact["name"]["start"], fact["name"]["end"]) in file.call_spans:
                continue
            probe = fact
            read = True
        decision, unresolved_value = file.classify_member(probe, decl.identity, workspace, read)
        if decision == "exact":
            return True
        if decision == "other":
            continue
        # A namespace-level `const`/`var` whose declared type the facts cannot resolve is kept by
        # name: the value may be an instance of the audited container or a namespace alias, and
        # proving otherwise is exactly what the missing type would have answered.
        if unresolved_value:
            return True
        if not local_rooted_receiver(file, probe):
            continue
        if read or decl.receiver_callable:
            return True
    return False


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
    files = {
        path: FileSymbols(
            path=path,
            data=path.read_bytes(),
            record=records[str(path)],
            source=SourceText(path, records[str(path)]),
        )
        for path in ref_paths
    }
    workspace = Workspace(files)

    candidates: list[Declaration] = []
    root_aliases: list[RootAlias] = []
    evidence: dict[tuple[pathlib.Path, str], pathlib.Path] = {}
    exposed_by_path: dict[pathlib.Path, tuple[set[str], list[tuple[int, int]]]] = {}
    declaration_count = 0
    for path in decl_paths:
        file = files[path]
        root_aliases.extend(root_aliases_in(path, file.record, file.source))
        for decl in declarations(path, file.record, file.data, file):
            declaration_count += 1
            kept_by = None
            for other in ref_paths:
                if other == path:
                    continue
                if not decl.root:
                    exposure = exposed_by_path.get(path)
                    if exposure is None:
                        exposure = exposed_containers(file)
                        exposed_by_path[path] = exposure
                    exposed, exposed_spans = exposure
                    if not any(part in exposed for part in decl.owner) and not any(
                        start <= decl.pub_start <= end for start, end in exposed_spans
                    ):
                        continue
                if keeps_declaration(decl, workspace, other):
                    kept_by = other
                    break
            if kept_by is not None:
                evidence[(path, decl.name)] = kept_by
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
    by_file: dict[pathlib.Path, set[int]] = {}
    for decl in declarations_to_fix:
        by_file.setdefault(decl.path, set()).add(decl.pub_start)
    removed = 0
    for path, starts in sorted(by_file.items()):
        removed += rewrite(path, sorted(starts))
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
