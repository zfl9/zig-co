#!/usr/bin/env python3
"""Borrow-lifetime audit for src/z_lowering.zig.

Seven rules police this file. Two more were retired with the handle refactor, not renamed: no
primitive returns a bare body slice any more, and a `BodyRef` is `(end, len)` offsets that survive
an append, so binding one is not a hazard. The slice paths that survive are the ones below.

  bound_get. No `.get()` result is ever bound to a name (every consumption calls get itself).
  cursorless_loop. Every `for (body)` loop over an AIR-sourced body must go through a
      BodyCursor when the enclosing function is impure. A body-named variable
      re-bound from an owned buffer (`x = local.items`) no longer borrows AIR,
      so later loops over it are not flagged.
  use_after_growth. In any function that (transitively) grows the AIR tables, no named
      slice/view bind may have a use textually after a growth that touches its
      own table. The binds are whole-table slices, sub-slices taken from them,
      Air views (a view snapshots both arrays), and switch views/case iterators
      (their Air holds the extra snapshot). `*AssumeCapacity` appends and
      `addExtraAssumeCapacity` cannot move the store -- the reservation covered
      them -- so they do not count as growth. Read live per use
      (AirView wrappers/InstView.dataAs) instead.
  map_mutation. A hash-map iterator or `getPtr` result is not used after the same map is mutated
      (`put`/`getOrPut`/`remove`/... can rehash and move its metadata). A loop condition runs
      again after the body, so the body sits inside the iterator's live window even though its
      text follows the condition.
  slab_mutation. A named owned `ArrayListUnmanaged` slice, or a `for (list.items)` range input, is
      not used after the same list grows. The range form reports `slab_range_mutation` and is why
      the index publishes loop spans: the input is evaluated once and stays live through the body,
      and the body's end is not the whole node's end (an `else` runs after the last iteration).
  slice_return. A function returning `[]const Air.Inst.Index`/`[]const Air.Inst.Ref` (or an
      optional of one) must prove every return is an owned pass container getter: the index's
      return facts and field facts must show `self.<owned-list-field>.items` from an
      `ArrayList`/`ArrayListUnmanaged` field of the function's own container (or its file-root
      type), or `local.items` where that local's nearest preceding declaration in the same
      function is a top-level `const local = self.<owned-map-list-field>.get(...)`/`getPtr(...)`
      on a map field of the same container whose value type is an owned list, with no block close,
      reassignment, map-field mutation, or nested-control binding between it and the return. A
      body/extra/AIR borrow or any unproven return expression is rejected; return a
      `BodyRef`/`Window` handle instead so callers cannot bind a slice across a growth point.
      The reviewed handle reads (BodyRef.get/Window.get) are allowlisted. Anonymous returned
      containers publish their own field window, so a method inside one is judged against that
      container's fields rather than the file root's same-named variables.
  wrapper_slice. Nor may it return the slice hidden in a wrapper type (a `const T = []const
      Air.Inst.Index`/`[]const Air.Inst.Ref` alias, or a struct/union with such a field):
      the caller binding `t.field` across its own appends is the same hazard.

Purity model: scopes are the index's function list, each with the byte span of its body, so a
nested `fn` method is a scope and a `{` inside a format string is not. A scope is IMPURE when the
lines its body occupies contain a direct growth pattern (AirWriter appends, a growing addExtra,
ensureUnusedCapacity, writeBodyAt, spliceAtLoc, *Rewrite commits, setMainBody, rollback shrink,
direct table appends) or call an IMPURE scope (fixpoint over the call graph, with the callees taken
from the index's call facts rather than from a regex over the text). OperandWalker.visit/extra come
out PURE automatically (in-place writes only, callees pure) - no allowlist. Same-name binds in one
scope attach uses to the nearest preceding bind (lexical shadowing).
Cross-file calls are assumed pure: every AIR append reachable from this pass
goes through a direct pattern textually in this file (the pass owns its
tables); the reviewed query-only externals are resolveValue/typeOfIndex/
zigTypeTag/abiSize family (InternPool growth never moves AIR slices).

Anchor check: every rule here is a textual pattern, so the words they key on are counted before the
scan and a zero count fails the audit. Without that, a rename that misses this file turns a rule into
a no-op that still reports a clean sweep - which is how two rules retired unnoticed.

use_after_growth is deliberately branch-insensitive (bind < growth < use textually = flag):
safety must not depend on which branch ran. A returning branch that appends
mid-walk is legal but one edit away from a live dangling read, so the rule
flags the textual order and keeps the walk provably pure regardless of
control flow.

Exit nonzero with CHECK! lines when a rule is violated.
"""
import re
import sys
from dataclasses import dataclass
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "source-ast"))

import lowering_sources  # noqa: E402 (sibling helper, located by its own marker)
from repo import REPO_ROOT  # noqa: E402 (sibling helper, located by its own marker)
from strip_comments import strip_comments  # noqa: E402
from zig_source_ast_client import (  # noqa: E402
    SourceAstError,
    containers_for_span_ownership,
    fields_for_container,
    innermost_container,
)

SRC = sys.argv[1] if len(sys.argv) > 1 else str(REPO_ROOT / "src/z_lowering.zig")
KEYWORDS = {
    "if", "for", "while", "switch", "return", "try", "catch", "defer",
    "errdefer", "unreachable", "break", "continue", "and", "or", "orelse",
    "async", "await", "suspend", "resume", "usingnamespace", "comptime",
    "inline", "noinline", "callconv", "addrspace", "align", "linksection",
    "threadlocal", "test",
}

@dataclass(frozen=True)
class LoopSpan:
    """One indexed loop, in the units its two consumers need.

    `first_line`/`last_line` are the whole node (header, body, and `else`); the body lines are the
    repeating part. `header_start`/`body_start` are byte offsets, so the header is an exact slice
    even when a one-line loop puts its body on the same line as the header.
    """

    scope: int | None
    first_line: int
    last_line: int
    body_first_line: int
    body_last_line: int
    kind: str
    header_start: int
    body_start: int


# Growth is tracked per table: 'i' = air_instructions (tag/data arrays move on
# realloc), 'e' = air_extra (body slices move). `writer.` covers AirWriter,
# whose methods can touch both tables. Capacity-checked appends cannot move the
# store -- the reservation that preceded them is the growth line -- so they are
# not growth here.
INSTR_GROWTH = re.compile(
    r"writer\.|air_instructions\.(?:append(?!AssumeCapacity)|ensureUnusedCapacity)"
)
EXTRA_GROWTH = re.compile(
    r"writer\.|addExtra(?!AssumeCapacity)|air_extra\.(?:append(?!AssumeCapacity|NTimesAssumeCapacity|SliceAssumeCapacity)|ensureUnusedCapacity)|"
    r"writeBodyAt|spliceAtLoc|zSwitchRewrite\(|zCondRewrite\(|setMainBody|shrinkRetainingCapacity|\.restore\("
)
# Body names whose `for (...)` iteration is a borrow risk when AIR-sourced.
BODY_NAMES = {
    "body", "arm", "loop_body", "block_body", "then_body", "else_body",
    "child_body", "cond", "then_arm", "else_arm", "main_body", "other_arm",
}
# A body-named bind is AIR-sourced when its RHS comes from a borrow constructor;
# an owned buffer (`x = local.items`) re-binds the name away from AIR.
AIR_SRC = re.compile(
    r"borrowBody\(|bodyRefFromOwner\(|bodyRefById\(|getMainBody\("
)
# Reviewed slice-returning primitive (see slice_return): the handle read. Any other body-slice
# return is a materialization hazard. Both checks read the return type only: a parameter spelled
# `[]const Air.Inst.Index` is a borrowed input the caller still owns, while the danger is handing
# one back across an append. Searching the whole signature flagged every helper that took a body
# right after a generic argument list (`...(Air.Inst.Index), main: []const Air.Inst.Index`).
RET_SLICE_OK = {"get"}
RET_SLICE = re.compile(r"\??\[\]const Air\.Inst\.(?:Index|Ref)")
RET_PARAMS_BODY_SLICE = re.compile(r"\[\](?:const )?Air\.Inst\.(?:Index|Ref)")
# wrapper_slice support: a wrapper type holds the body/window slice behind a name, so a helper
# can return it without the return type ever spelling the slice out.
BODY_SLICE_TXT = re.compile(r"\[\](?:const )?Air\.Inst\.(?:Index|Ref)")
BORROW_SRC = re.compile(
    r"borrowBody\(|bodyRefFromOwner\(|bodyRefById\(|getMainBody\("
)
OWNED_SLICE_FIELD_TYPE = re.compile(r"\b(?:std\.)?(?:ArrayList|ArrayListUnmanaged|MultiArrayList)\b")
OWNED_MAP_LIST_FIELD_TYPE = re.compile(
    r"\b(?:std\.)?(?:AutoHashMap|AutoHashMapUnmanaged|HashMap|HashMapUnmanaged)\b"
    r".*\b(?:ArrayList|ArrayListUnmanaged|MultiArrayList)\b",
    re.S,
)
OWNED_SLICE_GETTER_EXPR = re.compile(r"^self\s*\.\s*([A-Za-z_]\w*)\s*\.\s*items$")
OWNED_LOCAL_SLICE_GETTER_EXPR = re.compile(r"^([A-Za-z_]\w*)\s*\.\s*items$")
# Methods that only observe a map; any other call on the borrowed map after the getter binding is
# treated as a mutation because insertion/growth paths can rehash or replace the entry the slice
# borrows. A whitelist stays safe when the map grows a new mutating method; an explicit mutator list
# would silently reopen the hazard (for example ensureUnusedCapacity or putAssumeCapacity).
MAP_READ_ONLY_METHODS = frozenset({
    "capacity",
    "clone",
    "cloneWithAllocator",
    "cloneWithAllocatorAndContext",
    "cloneWithContext",
    "contains",
    "containsAdapted",
    "count",
    "get",
    "getAdapted",
    "getEntry",
    "getEntryAdapted",
    "getKey",
    "getKeyAdapted",
    "getKeyPtr",
    "getKeyPtrAdapted",
    "getPtr",
    "getPtrAdapted",
    "iterator",
    "keyIterator",
    "valueIterator",
})


def classify_owned_field(field_type):
    """Classify a field type as a directly owned list or a map whose values are owned lists."""
    if not field_type:
        return None
    if OWNED_MAP_LIST_FIELD_TYPE.search(field_type):
        return "map_list"
    if OWNED_SLICE_FIELD_TYPE.search(field_type):
        return "list"
    return None


def root_field_parts(text):
    """Return the field name and type text from a root-field source span, or None."""
    match = re.match(r"^\s*([A-Za-z_]\w*)\s*:\s*(.*)$", text, re.S)
    if not match:
        return None
    field_name, rest = match.group(1), match.group(2)
    rest = rest.split("=", 1)[0].rstrip()
    if rest.endswith(","):
        rest = rest[:-1].rstrip()
    return field_name, rest


def main() -> int:
    # Two views of the same bytes, both keeping offsets: `raw` is the file as lines for the textual
    # rules, `code` is the same lines with prose and literals blanked so a `//` in a doc comment or a
    # `{` in a format string is not read as code. `strip_comments` blanks to spaces rather than
    # cutting, so a line index in `code` is the line index in `raw`. Its predecessor here was a
    # hand-rolled `line.split("//")[0]`, which truncated a line whose string literal contained `//`
    # and could not see a multiline string at all.
    try:
        source_set = lowering_sources.load(SRC)
    except SourceAstError as error:
        print(f"borrow lifetimes: {error}")
        return 1
    record = source_set.record
    source = source_set.source
    raw = source.text.split("\n")
    stripped_text = strip_comments(source.text)
    code = stripped_text.split("\n")
    if len(code) != len(raw):
        print(f"borrow lifetimes: blanking changed the line count ({len(code)} != {len(raw)})")
        return 1

    # Scopes come from the index: every `fn` declaration, with its body's span and its parent
    # function. A brace counter cannot answer this -- it reads the `{` in a format string
    # (`log.debug("failure: {d}", ...)`) as a body brace, and the shifted window still looks like a
    # function, so the purity model then attributes growth to the wrong scope.
    def line_of(offset):
        """Return the 0-based line holding this byte offset."""
        return source.line_of(offset) - 1

    scopes = []  # (name, start0, end0excl), index by function id
    index_to_scope = {}
    for function in record["functions"]:
        index_to_scope[function["id"]] = len(scopes)
        body = function["body_span"]
        # `body_span.end` is one past the closing brace, so the last byte of the body is `end - 1`.
        # Asking for the line of `end` instead lands on the newline that terminates the brace's line,
        # and `+ 1` then reaches into the next declaration: `emitChild` ended up owning the first line
        # of `emitBody`, which contributed `emitBody`'s callees to `emitChild`'s purity. The line of
        # the last byte is the last line the body occupies.
        scopes.append((
            function["name"],
            line_of(function["span"]["start"]),
            line_of(body["end"] - 1) + 1,
        ))
    # The parent relation is the index's own: a method's parent is the `fn` that nests it, which is
    # what the purity fixpoint follows to decide whether a callee grows the AIR tables.
    parent = [-1] * len(scopes)
    for function in record["functions"]:
        own = index_to_scope[function["id"]]
        if function["parent"] is not None and function["parent"] in index_to_scope:
            parent[own] = index_to_scope[function["parent"]]

    # Loop facts from the index: the split a brace counter cannot make. `span` covers header,
    # body, and `else`; `body_span` is only the repeating body. The owner is the index's function
    # id, so a loop around a nested function declaration cannot extend a use inside that function.
    loop_spans = [
        LoopSpan(
            scope=index_to_scope.get(loop["function"]),
            first_line=line_of(loop["span"]["start"]),
            last_line=line_of(loop["span"]["end"] - 1),
            body_first_line=line_of(loop["body_span"]["start"]),
            body_last_line=line_of(loop["body_span"]["end"] - 1),
            kind=loop["kind"],
            header_start=loop["span"]["start"],
            body_start=loop["body_span"]["start"],
        )
        for loop in record["loops"]
    ]

    def scope_of(line1):
        idx = line1 - 1
        best = -1
        for k, (name, s, e) in enumerate(scopes):
            if s <= idx < e:
                if best == -1 or s > scopes[best][1]:
                    best = k
        return best

    by_name = {}
    for k, (name, s, e) in enumerate(scopes):
        by_name.setdefault(name, []).append(k)

    def own_lines(k):
        s, e = scopes[k][1], scopes[k][2]
        child_ranges = [(scopes[m][1], scopes[m][2]) for m in range(len(scopes)) if parent[m] == k]
        out = []
        for j in range(s, e):
            if any(a <= j < b for a, b in child_ranges):
                continue
            out.append(j)
        return out

    def iscode(line):
        return not re.match(r"^(\s*)(?:pub )?fn ", line) and not line.strip().startswith("//")

    def line_growth(line):
        classes = set()
        if INSTR_GROWTH.search(line):
            classes.add("i")
        if EXTRA_GROWTH.search(line):
            classes.add("e")
        return classes

    # Callees per line, from the index rather than a regex over text. The question the two callers ask
    # is "which scopes in this file does this call name", and only a bare call can answer yes: a member
    # call (`self.emitBody(`) names a method on some value, which `resolve` would otherwise bind to a
    # same-named function here and credit that function's growth to the wrong scope. The index does
    # not distinguish the two -- a call fact's `left` is only filled for a member *read*, not for a
    # call -- so the byte in front of the callee is what decides it, and the callee span is exact, so
    # that is one byte of context rather than a boundary rule spelled as a regex.
    callees_by_line = {}
    for fact in record["token_facts"]:
        if fact["kind"] != "call":
            continue
        callee = source.collapsed(fact["name"])
        if not callee:
            continue
        start = fact["name"]["start"]
        if start > 0 and source.slice({"start": start - 1, "end": start}) == ".":
            continue  # a member call never resolves to a same-named scope elsewhere
        line0 = line_of(fact["span"]["start"])
        callees_by_line.setdefault(line0, set()).add(callee)

    def line_callees(line0):
        return callees_by_line.get(line0, ())

    # Direct growth per scope.
    direct = {}
    for k, (name, s, e) in enumerate(scopes):
        classes = set()
        for j in own_lines(k):
            if not iscode(raw[j]):
                continue
            if name in ("zCondRewrite", "zSwitchRewrite"):
                continue
            classes |= line_growth(code[j])
        if classes:
            direct[k] = classes

    # Call graph + fixpoint over grown tables (bare calls only: method calls
    # never resolve to same-named scopes elsewhere).
    calls = {}
    for k, (name, s, e) in enumerate(scopes):
        seen = set()
        for j in own_lines(k):
            for callee in line_callees(j):
                if callee in by_name and callee not in KEYWORDS and callee != name:
                    seen.add(callee)
        calls[k] = seen

    def resolve(callee, from_k):
        cands = by_name[callee]
        if len(cands) == 1:
            return cands[0]
        for c in cands:  # prefer sibling scope (same parent)
            if parent[c] == parent[from_k]:
                return c
        return cands[0]

    grown = {k: set(v) for k, v in direct.items()}
    changed = True
    while changed:
        changed = False
        for k in range(len(scopes)):
            classes = set(grown.get(k, ()))
            for c in calls[k]:
                classes |= grown.get(resolve(c, k), set())
            if classes != grown.get(k, set()):
                grown[k] = classes
                changed = True
    impure = {k for k, classes in grown.items() if classes}

    failures = []

    def sname(k):
        return scopes[k][0] if k != -1 else "<top>"

    # Anchor existence: every rule is a textual pattern, so a rename that misses this file turns a
    # rule into a no-op without changing a single finding count -- which is how `bodyOf` retired two
    # rules unnoticed. These words are what the rules and the purity model are built on, so a zero
    # count means the scan no longer measures the lowering it claims to audit.
    text = "\n".join(raw)
    anchors = (
        ("borrowBody(", 1),
        ("BodyCursor", 1),
        ("Window(", 1),
        (".get()", 1),
        ("air_extra.items", 1),
        ("air_extra.items[", 1),
        ("airOf(", 1),
        (".valueIterator(", 1),
        (".items;", 1),
        ("addExtra(", 1),
        ("ensureUnusedCapacity", 1),
        ("fn restore", 1),
    )
    for anchor, least in anchors:
        found = text.count(anchor)
        if found < least:
            failures.append(
                f"ANCHOR CHECK! '{anchor}' appears {found} time(s): the audit keys on it, "
                f"so a rename left this scan measuring nothing"
            )
    if not impure:
        failures.append(
            "ANCHOR CHECK! no impure scope: the growth patterns matched nothing, so the purity "
            "model is dead"
        )
    if not record["loops"]:
        failures.append(
            "ANCHOR CHECK! the index published no loops: the map and slab rules read loop spans, "
            "so an empty array leaves them blind"
        )
    span_containers = containers_for_span_ownership(record)
    owned_fields_by_container: dict[int, set[str]] = {}
    owned_map_fields_by_container: dict[int, set[str]] = {}
    for container in span_containers:
        names = set()
        map_names = set()
        for field in fields_for_container(record, container):
            kind = classify_owned_field(field.get("type_text"))
            if kind == "list":
                names.add(field["name"])
            elif kind == "map_list":
                map_names.add(field["name"])
        if names:
            owned_fields_by_container[container["id"]] = names
        if map_names:
            owned_map_fields_by_container[container["id"]] = map_names
    # File-root self-referential types (`const Foo = @This();`) publish their fields as spans
    # without names/type_text; the exact field declaration span is still an AST fact. Scope these
    # fields to the file that declares them, because the merged pass record combines every file.
    owned_root_fields_by_file: dict[Path, set[str]] = {}
    owned_root_map_fields_by_file: dict[Path, set[str]] = {}
    for field in record.get("root_fields", ()):
        parts = root_field_parts(source.slice(field["span"]))
        if not parts:
            continue
        field_name, field_type = parts
        kind = classify_owned_field(field_type)
        origin_path = source_set.origin(field["span"]["start"])[0]
        if kind == "list":
            owned_root_fields_by_file.setdefault(origin_path, set()).add(field_name)
        elif kind == "map_list":
            owned_root_map_fields_by_file.setdefault(origin_path, set()).add(field_name)
    function_containers = [
        innermost_container(record, function["span"], span_containers) for function in record["functions"]
    ]
    returns_by_function = {}
    for statement in record["return_statements"]:
        if statement.get("function") is not None:
            returns_by_function.setdefault(statement["function"], []).append(statement)
    if not (
        owned_fields_by_container
        or owned_root_fields_by_file
        or owned_map_fields_by_container
        or owned_root_map_fields_by_file
    ) or not returns_by_function:
        failures.append(
            "ANCHOR CHECK! owned slice fields or return facts are missing: the slice_return rule "
            "derives its verdicts from both, so the index leaves it blind"
        )

    # bound_get: bound get() results (bare `= <handle>.get();` - binding a live slice).
    for i, line in enumerate(raw):
        if not iscode(line):
            continue
        if re.search(r"=\s*\w[\w.]*\.get\(\)\s*;", line):
            failures.append(f"bound_get CHECK! line@{i + 1}: bound get() result: {line.strip()[:90]}")

    # cursorless_loop: cursor-less `for (body)` iteration over an AIR-sourced body in an
    # impure scope. Owned re-binds (`main_body = norm_body.items`) are exempt.
    def nearest_bind(name, loop_line0, k):
        s = scopes[k][1]
        for j in range(loop_line0 - 1, s - 1, -1):
            if scope_of(j + 1) != k:
                continue
            line = code[j]
            if re.search(r"(?:const|var)\s+%s\b" % re.escape(name), line) or re.match(
                r"\s*%s\s*=" % re.escape(name), line
            ):
                return line
        return None

    def body_bind_is_air(name, loop_line0, k):
        line = nearest_bind(name, loop_line0, k)
        if line is None:
            return True  # unknown source: stay conservative
        eq = line.find("=")
        rhs = line[eq + 1:] if eq >= 0 else ""
        if AIR_SRC.search(rhs):
            return True
        if ".items" in rhs:
            return False
        return True

    forpat = re.compile(r"for \((\w+)(?:\[.+?\])?(?:, 0\.\.)?\) \|\w+")
    for i, line in enumerate(raw):
        if not iscode(line):
            continue
        m = forpat.search(line)
        if not m:
            continue
        name = m.group(1)
        if name not in BODY_NAMES:
            continue
        if ".items" in line or "orig_body.items" in line:
            continue
        k = scope_of(i + 1)
        if k in impure and body_bind_is_air(name, i, k):
            failures.append(
                f"cursorless_loop CHECK! line@{i + 1} {sname(k)}: cursor-less iteration over "
                f"'{name}' in impure scope (manual review)"
            )

    # use_after_growth: no use of a bound table slice or view after a growth that touches its own
    # table. Bind shapes: whole-table slices, sub-slices taken from them, Air views (airOf
    # snapshots BOTH arrays; every read of the name is a snapshot read), and switch views/case
    # iterators (their Air holds the extra snapshot).
    slicepat = re.compile(
        r"(?:const|var) (\w+)\s*(?::[^=]+)?=\s*"
        r"(?:self\.|walker\.sema\.|nested_walker\.sema\.|sema\.)"
        r"air_(instructions\.items\(\.(?:tag|data)\)|extra\.items)\s*;"
    )
    subslicepat = re.compile(
        r"(?:const|var) (\w+)\s*(?::[^=]+)?=\s*(?:@ptrCast\()?\s*"
        r"(?:self\.|walker\.sema\.|nested_walker\.sema\.|sema\.)"
        r"air_(instructions\.items\(\.(?:tag|data)\)|extra\.items)\s*\["
    )
    viewpat = re.compile(r"(?:const|var) (\w+)\s*=\s*(?:AirView\.)?airOf\([^()]*\)\s*;")
    viewslicepat = re.compile(
        r"(?:const|var) (\w+)\s*(?::[^=]+)?=\s*(\w+)\.(instructions|extra\.items)\s*\["
    )
    switchviewpat = re.compile(
        r"(?:const|var) (\w+)\s*=\s*[A-Za-z_][\w.]*\.unwrapSwitch\([^;]*\)\s*;"
    )
    caseiterpat = re.compile(r"(?:const|var) (\w+)\s*=\s*[^;]*\.iterateCases\(\)\s*;")
    usetmpl = r"(?<![\w.])(%s)(?![\w])"

    def bind_of(line):
        """Return (name, table classes) for one bind line, or None.

        The order matters only for readability: the patterns are disjoint (a whole-table bind ends
        at `;`, a sub-slice has `[`, and the view/switch shapes name their constructors).
        """
        match = slicepat.search(line)
        if match:
            return match.group(1), {"e" if match.group(2) == "extra.items" else "i"}
        match = subslicepat.search(line)
        if match:
            return match.group(1), {"e" if match.group(2) == "extra.items" else "i"}
        match = viewslicepat.search(line)
        if match:
            return match.group(1), {"e" if match.group(3) == "extra.items" else "i"}
        match = viewpat.search(line)
        if match:
            return match.group(1), {"i", "e"}
        match = switchviewpat.search(line)
        if match:
            return match.group(1), {"e"}
        match = caseiterpat.search(line)
        if match:
            return match.group(1), {"e"}
        return None

    binds = []
    for i, line in enumerate(raw):
        if not iscode(line):
            continue
        found = bind_of(line)
        if found:
            binds.append((i, found[0], usetmpl, found[1]))
    for i, name, tmpl, table_classes in binds:
        k = scope_of(i + 1)
        if k not in impure:
            continue
        s, e = scopes[k][1], scopes[k][2]
        own = set(own_lines(k))
        growth_lines = []
        for j in sorted(own):
            if j <= i or not iscode(raw[j]):
                continue
            classes = line_growth(code[j])
            for callee in line_callees(j):
                if callee in by_name and callee not in KEYWORDS:
                    classes |= grown.get(resolve(callee, k), set())
            if table_classes & classes:
                growth_lines.append(j + 1)
        # Nearest FOLLOWING bind of the same name (lexical shadowing): uses past
        # it belong to the new bind, not this one (every bind shape re-binds).
        next_bind = e
        for j in range(i + 1, e - 1):
            if j not in own or not iscode(raw[j]):
                continue
            mb = bind_of(raw[j])
            if mb and mb[0] == name:
                next_bind = j
                break
        bad = []
        for j in sorted(own):
            if j <= i or j >= next_bind or not iscode(raw[j]):
                continue
            if re.search(tmpl % re.escape(name), code[j]):
                if any(g < j + 1 for g in growth_lines if g > i + 1):
                    bad.append(j + 1)
        if bad:
            first_g = min(g for g in growth_lines if g > i + 1 and g < bad[0])
            failures.append(
                f"use_after_growth CHECK! line@{i + 1} {sname(k)}: '{name}' used at {bad[0]} "
                f"after growth at {first_g} (read live per use)"
            )

    # map_mutation: a hash-map iterator or `getPtr` result must not be used after the map it
    # walks is mutated. `put`/`getOrPut`/`remove` can rehash and move the metadata, which
    # invalidates both. The live window ends at the iterator's last use; a loop body repeats, so
    # any use inside a loop extends the window through that loop's body (the condition runs again
    # after the body, and a nested loop can be re-entered). The body end comes from the index, not
    # a brace count; an `else` block is outside `body_span` and runs after the last iteration, so
    # a mutation there is not a hazard.
    map_iterpat = re.compile(
        r"(?:const|var) (\w+)\s*=\s*([A-Za-z_][\w.]*)\.(?:iterator|valueIterator|keyIterator)\(\)\s*;"
    )
    map_ptrpat = re.compile(r"(?:const|var) (\w+)\s*=\s*([A-Za-z_][\w.]*)\.getPtr\([^;]*;")
    map_mutation = (
        r"\b%s\.(?:put|putNoClobber|getOrPut|getOrPutAdapted|remove|fetchRemove|swapRemove|"
        r"orderedRemove|clearRetainingCapacity|clearAndFree)\("
    )

    def loop_body_end_for(line0, scope):
        """Return the last line of the outermost same-scope loop body holding this line."""
        best = -1
        for loop in loop_spans:
            if loop.scope == scope and loop.first_line <= line0 <= loop.last_line:
                best = max(best, loop.body_last_line)
        return best

    map_binds = []
    for i, line in enumerate(raw):
        if not iscode(line):
            continue
        match = map_iterpat.search(line)
        if match:
            map_binds.append((i, match.group(1), match.group(2)))
            continue
        match = map_ptrpat.search(line)
        if match:
            map_binds.append((i, match.group(1), match.group(2)))
    for i, name, expr in map_binds:
        k = scope_of(i + 1)
        own = set(own_lines(k))
        last_use = None
        for j in sorted(own):
            if j <= i or not iscode(raw[j]):
                continue
            if not re.search(usetmpl % re.escape(name), code[j]):
                continue
            last_use = max(j, loop_body_end_for(j, k))
        if last_use is None:
            continue
        mutation = re.compile(map_mutation % re.escape(expr))
        bad = [j for j in sorted(own) if i < j < last_use and iscode(raw[j]) and mutation.search(code[j])]
        if bad:
            failures.append(
                f"map_mutation CHECK! line@{i + 1} {sname(k)}: '{name}' used at {last_use + 1} "
                f"after '{expr}' mutated at {bad[0] + 1} (a rehash moves the iterator)"
            )

    # slab_mutation: an owned ArrayListUnmanaged's `items` slice is invalidated by a growth of the
    # same list. AIR tables are `use_after_growth` above; this covers pass-owned buffers. Two
    # shapes: a named bind (`const items = list.items`) and a range input (`for (list.items)`).
    # The range's input is evaluated once and stays live through the body, so a growth there
    # invalidates the next iteration's view; the named bind's window ends at its last use.
    slabpat = re.compile(
        r"(?:const|var) (\w+)\s*(?::[^=]+)?=\s*([A-Za-z_][\w.]*)\.items\s*;"
    )
    slab_mutation = (
        r"\b%s\.(?:append|appendNTimes|appendSlice|addOne|addManyAsSlice|addManyAsArray|"
        r"ensureUnusedCapacity|ensureTotalCapacity|resize|shrinkRetainingCapacity|insert|"
        r"insertSlice|replaceRange|clearRetainingCapacity|clearAndFree|orderedRemove|swapRemove|"
        r"fetchRemove)\s*\("
    )
    slab_binds = []
    for i, line in enumerate(raw):
        if not iscode(line):
            continue
        match = slabpat.search(line)
        if not match:
            continue
        expr = match.group(2)
        if "air_" in expr or expr.endswith(".extra") or expr.endswith(".instructions"):
            continue
        slab_binds.append((i, match.group(1), expr))
    for i, name, expr in slab_binds:
        k = scope_of(i + 1)
        own = set(own_lines(k))
        mutation = re.compile(slab_mutation % re.escape(expr))
        next_bind = scopes[k][2]
        for j in sorted(own):
            if j <= i or not iscode(raw[j]):
                continue
            mb = slabpat.search(raw[j])
            if mb and mb.group(1) == name:
                next_bind = j
                break
        bad = [j for j in sorted(own) if i < j < next_bind and iscode(raw[j]) and mutation.search(code[j])]
        if bad:
            reuse = [j for j in sorted(own) if i < j < next_bind and iscode(raw[j]) and re.search(usetmpl % re.escape(name), code[j]) and j > bad[0]]
            if reuse:
                failures.append(
                    f"slab_mutation CHECK! line@{i + 1} {sname(k)}: '{name}' used at {reuse[0] + 1} "
                    f"after '{expr}' grew at {bad[0] + 1} (the slab moved)"
                )

    # The range form has no named bind to follow: the loop's own input is the slice. The header is
    # the exact byte range before `body_span`, so a one-line loop does not fold its body into the
    # header. `.items.len` is a fresh length read each iteration, not a bound slice, so it is not a
    # range input; a `for` over `.items` (optionally sub-sliced) is.
    slab_items = re.compile(
        r"\b([A-Za-z_][\w.]*)\.items(?!\s*\.)(?=[\s,)\]])"
        r"|\b([A-Za-z_][\w.]*)\.items\[[^\]]*\.\."
    )
    for loop in loop_spans:
        if loop.kind != "for" or loop.scope is None:
            continue
        header = strip_comments(source.slice({
            "start": loop.header_start,
            "end": loop.body_start,
        }))
        for match in slab_items.finditer(header):
            expr = match.group(1) or match.group(2)
            if "air_" in expr or expr.endswith(".extra") or expr.endswith(".instructions"):
                continue
            mutation = re.compile(slab_mutation % re.escape(expr))
            body_lines = [
                j for j in range(loop.body_first_line, loop.body_last_line + 1)
                if scope_of(j + 1) == loop.scope
            ]
            bad = [j for j in body_lines if iscode(raw[j]) and mutation.search(code[j])]
            if bad:
                failures.append(
                    f"slab_range_mutation CHECK! line@{loop.first_line + 1} "
                    f"{sname(loop.scope)}: 'for ({expr}.items)' input invalidated by "
                    f"'{expr}' growing at {bad[0] + 1} (the input slice is evaluated once)"
                )

    # slice_return: body borrows must not be handed back as slices.
    # wrapper_slice: neither hidden behind a wrapper type (alias or struct holding the slice),
    # which would slip past the spelled-out return type.
    def signature(k):
        s, e = scopes[k][1], scopes[k][2]
        out = []
        for j in range(s, min(e, s + 40)):
            out.append(code[j])
            if "{" in code[j] or ";" in code[j]:
                break
        text = "".join(out)
        return text[: text.index("{")] if "{" in text else text

    def collect_wrappers():
        # A wrapper must hold the slice in a FIELD (or be a plain alias): a struct whose only slice
        # spelling sits in a method signature is a handle, not a wrapper (`BodyRef.get` is exactly
        # that). Both shapes come from the index -- the container's field list, and the type of a
        # member declaration -- so a struct's body is never reconstructed by walking braces (the
        # pass writes `{d}` format strings inside method bodies, and one of those closes a brace the
        # counter was tracking).
        names = set()
        for container in record["containers"]:
            for field in fields_for_container(record, container):
                if field["type_text"] and BODY_SLICE_TXT.search(field["type_text"]):
                    names.add(container["name"])
                    break
        for member in record["members"]:
            if BODY_SLICE_TXT.fullmatch(source.slice(member["type_span"]).strip().rstrip(";")):
                names.add(member["name"])
        return names

    wrappers = collect_wrappers()

    def return_type(sig):
        """Text after the parameter list's closing paren.

        The slice hazard is the return type: a parameter that is itself a body slice is a borrow
        the caller still owns (and the caller is where the append happens). Scanning the whole
        signature instead made the check depend on how a parameter list was spelled.
        """
        start = sig.find("(")
        if start < 0:
            return sig[start:]
        depth = 0
        for i in range(start, len(sig)):
            if sig[i] == "(":
                depth += 1
            elif sig[i] == ")":
                depth -= 1
                if depth == 0:
                    return sig[i + 1 :]
        return sig[start:]

    functions_by_id = {function["id"]: function for function in record["functions"]}
    nested_control_spans_by_function: dict[int, list[dict[str, int]]] = {}
    for fact_kind in ("conditionals", "loops", "switches"):
        for fact in record.get(fact_kind, ()):
            fact_function = fact.get("function")
            if isinstance(fact_function, int):
                nested_control_spans_by_function.setdefault(fact_function, []).append(fact["span"])

    def span_contains(span, offset):
        return span["start"] <= offset < span["end"]

    def stripped_source_span(start, end):
        """Return comment-blanked source for a byte span, preserving its own character offsets."""
        return strip_comments(source.slice({"start": start, "end": end}))

    def is_owned_map_getter_binding(function_id, return_start, local_name, allowed_map_fields):
        """Prove the returned `local.items` is the top-level const bound from an owned map field.

        The binding has to be the nearest declaration of `local` before the return, in the same
        function and outside nested functions and control-flow branches, with no block closing,
        reassignment, or map-field mutation between it and the return. A same-named binding in a
        closed branch or an unrelated binding later in the function cannot prove the returned
        slice. Spans are byte offsets; the slice for a span is taken through `SourceText.slice`
        and any character offset inside it is converted back to bytes before comparing with spans.
        """
        function = functions_by_id.get(function_id)
        if function is None:
            return False
        body = function["body_span"]
        if not (body["start"] <= return_start <= body["end"]):
            return False
        region_source = source.slice({"start": body["start"], "end": return_start})
        region = strip_comments(region_source)
        declarations = list(re.finditer(
            r"\b(?:const|var)\s+%s\b" % re.escape(local_name),
            region,
        ))
        if not declarations:
            return False
        declaration = declarations[-1]
        decl_char = declaration.start()
        decl_start = body["start"] + len(region_source[:decl_char].encode("utf-8"))
        for other_id, other in functions_by_id.items():
            if other_id != function_id and span_contains(other["body_span"], decl_start):
                return False
        for span in nested_control_spans_by_function.get(function_id, ()):
            if span_contains(span, decl_start):
                return False
        prefix = stripped_source_span(decl_start, return_start)
        # The binding must be a top-level const; a closed block between it and the return means the
        # local went out of scope and the returned name belongs to another (or no) declaration.
        binding = re.match(
            r"const\s+%s\s*=\s*self\s*\.\s*([A-Za-z_]\w*)\s*\.\s*(?:get|getPtr)\s*\("
            % re.escape(local_name),
            prefix,
        )
        if binding is None:
            return False
        map_field = binding.group(1)
        if map_field not in allowed_map_fields:
            return False
        if "}" in prefix:
            return False
        rest = prefix[binding.end():]
        if re.search(r"(?<![.\w])%s\s*=(?!=)" % re.escape(local_name), rest):
            return False
        # A getter slice borrows the map entry (or the list behind it). Any non-read-only call on
        # the same map after the binding can rehash and move the entry, replace the list the slice
        # points into, or grow capacity (the ensure*Capacity and *AssumeCapacity families).
        for method in re.finditer(
            r"\bself\s*\.\s*%s\s*\.\s*([A-Za-z_]\w*)\s*\(" % re.escape(map_field),
            rest,
        ):
            if method.group(1) not in MAP_READ_ONLY_METHODS:
                return False
        if re.search(r"\bself\s*\.\s*%s\s*=(?!=)" % re.escape(map_field), rest):
            return False
        return True

    def is_owned_slice_return(statement, optional_return, allowed_fields, allowed_map_fields):
        expr_span = statement["expr_span"]
        if expr_span["start"] == expr_span["end"]:
            return False
        expr = re.sub(r"\s+", "", strip_comments(source.slice(expr_span)))
        if optional_return and expr == "null":
            return True
        match = OWNED_SLICE_GETTER_EXPR.fullmatch(expr)
        if match and match.group(1) in allowed_fields:
            return True
        local_match = OWNED_LOCAL_SLICE_GETTER_EXPR.fullmatch(expr)
        if not local_match:
            return False
        return is_owned_map_getter_binding(
            statement.get("function"),
            statement["span"]["start"],
            local_match.group(1),
            allowed_map_fields,
        )

    owned_slice_getters = 0
    for k, (name, s, e) in enumerate(scopes):
        if name in RET_SLICE_OK:
            continue
        sig = signature(k)
        ret = return_type(sig)
        body_text = "".join(code[s:e])
        if RET_SLICE.search(ret):
            optional_return = ret.strip().startswith("?")
            function = record["functions"][k]
            function_id = function["id"]
            owner_container = function_containers[k]
            if owner_container is not None:
                allowed_fields = owned_fields_by_container.get(owner_container["id"], ())
                allowed_map_fields = owned_map_fields_by_container.get(owner_container["id"], ())
            else:
                origin_path = source_set.origin(function["span"]["start"])[0]
                allowed_fields = owned_root_fields_by_file.get(origin_path, ())
                allowed_map_fields = owned_root_map_fields_by_file.get(origin_path, ())
            statements = returns_by_function.get(function_id, ())
            if not statements:
                continue
            bad = next(
                (statement for statement in statements if not is_owned_slice_return(
                    statement, optional_return, allowed_fields, allowed_map_fields
                )),
                None,
            )
            if bad is not None:
                line = source.line_of(bad["span"]["start"])
                failures.append(
                    f"slice_return CHECK! line@{line} {name}: returned slice is not a proven owned "
                    f"container getter (return a BodyRef handle)"
                )
                continue
            owned_slice_getters += 1
            continue
        if not BORROW_SRC.search(body_text):
            continue
        for wrapper in sorted(wrappers):
            if re.search(r"\b%s\b" % re.escape(wrapper), ret):
                failures.append(
                    f"wrapper_slice CHECK! line@{s + 1} {name}: body borrow returned inside "
                    f"'{wrapper}' (return a BodyRef handle)"
                )
                break
    if owned_slice_getters == 0:
        failures.append(
            "ANCHOR CHECK! no owned slice getter recognized: slice_return would pass every "
            "borrowed slice return without measuring the intended shape"
        )

    # Rollback uniqueness: only AirSnapshot.restore may shrink tables.
    for i, line in enumerate(raw):
        if not iscode(line):
            continue
        if "shrinkRetainingCapacity" in line and "fn restore" not in "".join(
            raw[max(0, i - 6):i]
        ):
            failures.append(f"ROLLBACK CHECK! line@{i + 1}: table shrink outside restore")

    for failure in failures:
        print(failure)
    print(f"audit done: {len(failures)} findings ({len(impure)} impure scopes)")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
