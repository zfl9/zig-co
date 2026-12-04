#!/bin/bash
# sweep-gate-teeth.sh -- show that the source-reading gates go red when their input is doctored.
#
# A gate nobody has watched fail is a gate only in name. Most gates in this directory are wired into
# `gates.sh` and are exercised on every run, but "the tree is green" never distinguishes a check
# that reads from one that returns success, and the self-audit recorded a batch whose red path had no
# evidence. This tool re-establishes that evidence on demand, for every gate whose input a caller can
# override: it doctors one input, requires a non-zero exit *and* the specific wording, and reverts.
# Gates that need a build, or read the real tree instead of a path they are handed, are outside its
# reach; the corpus-pin gates fail on their own when the counts the pins print read zero.
#
# It is an on-demand tool rather than a default gate: every case depends on an exact line of the
# source it guards, so a refactor that moves one leaves a case doctoring nothing, and only a run
# finds that out. Run it when changing a gate or its guard wording.
#
# Four routes, because the gates differ in what they let the caller override:
#   * a path argument (`check-borrow-lifetimes.py`, the two lockstep gates, `--file`/`--glossary`/`--root`);
#   * a scratch corpus root for the two doc gates;
#   * a log directory for the two diagnostics gates (needs a prior `./work/run-reject.sh`, else they skip);
#     the register-value-load, resume-value-load, call-result-load, param-load, value-container-load and
#     alloc-load gates read their own pins' run directories the same way (each needs a prior
#     `./work/gates.sh --only <gate>`, else that case skips);
#   * a fixture directory for the zon gate, which takes it as an argument so a doctored copy never
#     touches this tree's fixture (two of these cases run gates that compile).
#
# Requires `./zig` (the zon case compiles fixtures). Usage: ./work/tools/gates/sweep-gate-teeth.sh
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib/dir.sh
source "$SCRIPT_DIR/../lib/dir.sh"
TOOLS="$SCRIPT_DIR"
T="$(zig_co_scratch_dir sweep-gate-teeth)"
# The cases run gates that compile, and a gate inherits these; the sweep is also the one caller that
# exercises gates outside the runner, so it carries the same floor (docs/conventions.md section 1).
# It launches gates rather than being one of them -- and two of them reach the AST bridge, whose own
# compiler generation has its own cache group -- so it takes the whole tree the way the runner does.
# Without that, a standalone sweep is refused `source-ast` by its own lock and the two lockstep cases
# go red for a reason that has nothing to do with the source they doctor.
zig_co_trim_all || exit 2
zig_co_use_cache gates/runner/local
pass=0
fail=0
skip=0

prepare() { rm -rf "$T/$1"; mkdir -p "$T/$1"; }

# The source-reading gates now index the whole pass source set. A tooth copies the facade and its
# internal directory together, so a mutation lands in the same file the gate will actually index.
clone_lowering() {
    local name="$1"
    prepare "$name"
    cp "$PROJ_ROOT/src/z_lowering.zig" "$T/$name/z_lowering.zig"
    if [ -d "$PROJ_ROOT/src/z_lowering" ]; then
        cp -R "$PROJ_ROOT/src/z_lowering" "$T/$name/"
    fi
}

# expect_red <case> <regex> <command...>
expect_red() {
    local name="$1" want="$2"
    shift 2
    local log="$T/$name.out"
    "$@" >"$log" 2>&1
    local rc=$?
    if [ "$rc" -eq 0 ]; then
        echo "SWEEP FAIL $name: exited 0, expected red"
        fail=$((fail + 1))
        return
    fi
    if ! grep -qE "$want" "$log"; then
        echo "SWEEP FAIL $name: red but did not name '$want'"
        head -4 "$log" | sed 's/^/    /'
        fail=$((fail + 1))
        return
    fi
    echo "SWEEP PASS $name: rc=$rc named /$want/"
    pass=$((pass + 1))
}

# expect_green <case> <command...>: the doctored input must pass. A rule with a boundary (a loop
# `else` runs after the last iteration) needs the green side pinned, or the only evidence is that
# the red side fires and an over-approximation would pass every teeth case.
expect_green() {
    local name="$1"
    shift
    local log="$T/$name.out"
    "$@" >"$log" 2>&1
    local rc=$?
    if [ "$rc" -eq 0 ]; then
        echo "SWEEP PASS $name: exited 0 as the boundary requires"
        pass=$((pass + 1))
    else
        echo "SWEEP FAIL $name: exited $rc, expected green"
        head -4 "$log" | sed 's/^/    /'
        fail=$((fail + 1))
    fi
}

# 1. check-borrow-lifetimes: a bound .get() result.
clone_lowering borrow
printf '\nconst stolen_handle = body_handle.get();\n' >>"$T/borrow/z_lowering.zig"
expect_red borrow 'bound_get CHECK' python3 "$TOOLS/check-borrow-lifetimes.py" "$T/borrow/z_lowering.zig"

# 1a. check-borrow-lifetimes: a sub-slice of the extra table used after a growth. The gate used to
# see only binds of the whole table, so `const s = sema.air_extra.items[..]` was invisible.
clone_lowering borrow_slice
cat >>"$T/borrow_slice/z_lowering.zig" <<'EOF'

fn borrow_slice_probe(sema: *Sema) void {
    const slice = sema.air_extra.items[0..1];
    _ = sema.addExtra(Air.Block{ .body_len = 0 });
    _ = slice[0];
}
EOF
expect_red borrow_slice 'use_after_growth CHECK' python3 "$TOOLS/check-borrow-lifetimes.py" \
    "$T/borrow_slice/z_lowering.zig"

# 1b. check-borrow-lifetimes: a stored Air view read after a growth. `AirView.of` snapshots both
# arrays, so `.extraData` is a snapshot read, not a live one; only the `.typeOf`/`.instructions`
# shape used to count.
clone_lowering borrow_view
cat >>"$T/borrow_view/z_lowering.zig" <<'EOF'

fn borrow_view_probe(sema: *Sema) void {
    const view = AirView.of(sema);
    _ = sema.addExtra(Air.Block{ .body_len = 0 });
    _ = view.extraData(Air.Block, 0);
}
EOF
expect_red borrow_view 'use_after_growth CHECK' python3 "$TOOLS/check-borrow-lifetimes.py" \
    "$T/borrow_view/z_lowering.zig"

# 1c. check-air-view-liveness: a view captured and immediately appended through, inside a file
# that carries non-ASCII prose. The scan must slice the merged bytes (`SourceText.slice`) and map
# the read line back through the file origins; slicing decoded text with a byte offset starts a
# character late per non-ASCII character, so the first body line -- the append -- was missed, and
# the old message printed the merged line number as if it were a file line.
clone_lowering view_liveness
read -r view_capture_line view_read_line <<<"$(python3 - "$T/view_liveness/z_lowering/BodyPipeline.zig" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1])
t = p.read_text()
probe = '''
fn view_liveness_probe(sema: *Sema) void {
    const view = AirView.of(sema);
    _ = sema.addExtra(Air.Block{ .body_len = 0 });
    _ = view.instructions;
}
'''
t += probe
p.write_text(t)
lines = t.splitlines()
capture = next(
    i for i, line in enumerate(lines, 1)
    if line.strip() == 'const view = AirView.of(sema);'
    and 'view_liveness_probe' in '\n'.join(lines[max(0, i - 3):i])
)
print(capture, capture + 2)
PY
)"
expect_red view_liveness "BodyPipeline.zig:$view_capture_line: .*is read at line $view_read_line " \
    python3 "$TOOLS/check-air-view-liveness.py" "$T/view_liveness/z_lowering.zig"

# 1e. check-optional-unwraps: both spellings of "this cannot happen" in a Release-built compiler.
# They are one rule, so they are one gate and two red cases: a gate that catches `.?` and not
# `unreachable` would have let the ban's original failure mode back in.
clone_lowering unwrap
cat >>"$T/unwrap/z_lowering.zig" <<'EOF'

fn unwrap_probe(optional: ?u32) u32 {
    return optional.?;
}
EOF
expect_red unwrap 'optional_unwraps=1' python3 "$TOOLS/check-optional-unwraps.py" \
    --facade "$T/unwrap/z_lowering.zig"

clone_lowering unreachable_spelling
cat >>"$T/unreachable_spelling/z_lowering.zig" <<'EOF'

fn unreachable_probe() noreturn {
    unreachable;
}
EOF
expect_red unreachable_spelling 'unreachable=1' python3 "$TOOLS/check-optional-unwraps.py" \
    --facade "$T/unreachable_spelling/z_lowering.zig"

# The other half is the exemption: a `test` block is not a shipped path, and the unit tests unwrap
# values they just stored. A rule that flags them would be switched off by the next test edit.
clone_lowering unwrap_in_test
cat >>"$T/unwrap_in_test/z_lowering.zig" <<'EOF'

test "an unwrap inside a test declaration stays green" {
    const optional: ?u32 = 7;
    try std.testing.expectEqual(@as(u32, 7), optional.?);
}
EOF
expect_green unwrap_in_test python3 "$TOOLS/check-optional-unwraps.py" \
    --facade "$T/unwrap_in_test/z_lowering.zig"

# 1d. tidy --unused-decls: a file-scope declaration nothing in its own file names. Zig has no
# package privacy, so a private declaration is reachable only from its own file; the probe is one
# dead table and one dead namespace import beside a live helper and a live table. Both red cases run
# the same server, one per verdict, so a rule that finds one kind and not the other still fails.
prepare unused_decls
cat >"$T/unused_decls/probe.zig" <<'EOF'
const std = @import("std");
const unused_module = @import("std");
const used_table = 1;
const dead_table = 2;

fn used_helper() u32 {
    return used_table;
}

fn dead_helper() u32 {
    return dead_table;
}

test "the file uses one helper" {
    try std.testing.expectEqual(@as(u32, 1), used_helper());
    _ = std;
}
EOF
expect_red unused_decls 'unused import unused_module' \
    python3 "$TOOLS/../tidy-zig-layout.py" --unused-decls --root "$T/unused_decls/probe.zig"
expect_red unused_decls_table 'unused declaration dead_table' \
    python3 "$TOOLS/../tidy-zig-layout.py" --unused-decls --root "$T/unused_decls/probe.zig"

# The boundary: a dead helper's callee is a dead declaration, not a live one, and the same file's
# live helper must stay green. Reading a `test` block as prose would report `used_helper`; stopping
# at the first dead name instead of iterating would keep `dead_table` alive through `dead_helper`.
expect_red unused_decls_chain 'unused declaration dead_helper' \
    python3 "$TOOLS/../tidy-zig-layout.py" --unused-decls --root "$T/unused_decls/probe.zig"
cat >"$T/unused_decls/boundary.zig" <<'EOF'
const std = @import("std");
const live_table = 1;

fn test_only_helper() u32 {
    return live_table;
}

test "the only caller is the test" {
    try std.testing.expectEqual(@as(u32, 1), test_only_helper());
    _ = std;
}
EOF
expect_green unused_decls_boundary python3 "$TOOLS/../tidy-zig-layout.py" --unused-decls \
    --root "$T/unused_decls/boundary.zig"

# A prototype declares the file-scope name exactly as a body does, so it is judged like one:
# `extern fn called() void;` with a caller is live, and the same prototype with none is dead.
# `extern` grants no visibility of its own, so such a declaration is file-private just like
# `fn called() void {}`; reading a prototype as an unclassified node would let a dead one fall
# through both sides unchecked.
cat >"$T/unused_decls/prototype.zig" <<'EOF'
const std = @import("std");
extern fn called() void;
extern fn never_called() void;

export fn entry() void {
    called();
}

test "the entry point is reachable" {
    entry();
    _ = std;
}
EOF
expect_red unused_decls_prototype_dead 'unused declaration never_called' \
    python3 "$TOOLS/../tidy-zig-layout.py" --unused-decls --root "$T/unused_decls/prototype.zig"

# The boundary on the same rule: `pub` and `export` are both exempt, but for different reasons.
# `pub` is Zig's file-scope visibility, so the declaration can be named from another `.zig`; the
# consumer of an `export` is the linker, so "no name in this file spells it" is not evidence of
# being unused. `extern` grants no visibility at all and is therefore judged like any other name --
# `pub_extern` above is what keeps it alive here.
cat >"$T/unused_decls/visibility.zig" <<'EOF'
const std = @import("std");
pub extern fn pub_extern() void;
export fn exported() void;
export fn exported_but_never_called() void;

fn live() void {
    pub_extern();
    exported();
}

test "the entry point is reachable" {
    live();
    _ = std;
}
EOF
expect_green unused_decls_visibility python3 "$TOOLS/../tidy-zig-layout.py" --unused-decls \
    --root "$T/unused_decls/visibility.zig"

# 1d-bis. tidy --literal-check: a declaration that spells its type twice. The detector reads the
# declaration and the literal from the index, so the probe is written in the multi-line spelling a
# text match would either miss or over-reach on, and it sits beside the tree's own declarations
# rather than in a file of its own.
clone_lowering literal_types
python3 - "$T/literal_types/z_lowering/AirWriter.zig" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1])
text = p.read_text()
anchor = "const AirWriter = @This();\n"
assert text.count(anchor) == 1, "the self reference is gone"
probe = "\nconst lbl_probe: SlotLayout = SlotLayout{\n    .pc = 0,\n};\n"
p.write_text(text.replace(anchor, anchor + probe, 1))
PY
expect_red literal_types 'AirWriter.zig:[0-9]+: drop the redundant SlotLayout .* lbl_probe' \
    python3 "$TOOLS/../tidy-zig-layout.py" --literal-check --root "$T/literal_types/z_lowering"

# The boundary: an inferred array length cannot move into an annotation (the compiler rejects
# `var x: [_]u8 = .{ ... }`), so the detector must stay green on it. Without this side the rule
# could report every array literal in the tree and the red above would still pass.
clone_lowering literal_keep
python3 - "$T/literal_keep/z_lowering/AirWriter.zig" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1])
text = p.read_text()
anchor = "const AirWriter = @This();\n"
assert text.count(anchor) == 1, "the self reference is gone"
p.write_text(text.replace(anchor, anchor + "\nconst lbl_keep = [_]u32{ 1, 2 };\n", 1))
PY
expect_green literal_keep python3 "$TOOLS/../tidy-zig-layout.py" --literal-check \
    --root "$T/literal_keep/z_lowering"

# 1d-ter. tidy --check: the normalizer itself must fail a gate on drift, not only report it. The
# probe removes the blank line between an import alias and the first declaration; --check plans
# the same rewrite without writing and exits 1.
clone_lowering source_layout
python3 - "$T/source_layout/z_lowering/AirWriter.zig" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1])
text = p.read_text()
anchor = "const log = FailureChannel.log;\n"
assert text.count(anchor) == 1, "the alias anchor is gone"
p.write_text(text.replace(anchor, anchor + "const layout_probe = 1;\n", 1))
PY
expect_red source_layout 'AirWriter.zig: .*layout edit' python3 "$TOOLS/../tidy-zig-layout.py" \
    --check --root "$T/source_layout/z_lowering"

# The clean tree must stay green: a checker that always fails would pass the red above.
clone_lowering source_layout_clean
expect_green source_layout_clean python3 "$TOOLS/../tidy-zig-layout.py" --check \
    --root "$T/source_layout_clean/z_lowering"

# A leading `//!` header is module prose, not a declaration's attached doc. One blank line separates
# it from the import block, the same shape the langref example and upstream sources use.
prepare module_doc_header
cat >"$T/module_doc_header/probe.zig" <<'EOF'
//! Module doc.

const std = @import("std");
EOF
expect_green module_doc_header python3 "$TOOLS/../tidy-zig-layout.py" \
    --blank-lines --check -v --root "$T/module_doc_header/probe.zig"

# Missing that blank line is a layout edit, not a compiler error: the rule is style, and the gate
# has to say so before it rewrites anything.
prepare module_doc_header_missing
cat >"$T/module_doc_header_missing/probe.zig" <<'EOF'
//! Module doc.
const std = @import("std");
EOF
expect_red module_doc_header_missing 'one blank line after the module doc header' \
    python3 "$TOOLS/../tidy-zig-layout.py" --blank-lines --check -v \
    --root "$T/module_doc_header_missing/probe.zig"

# An ordinary comment between the module doc and the first declaration is not prose this tool may
# move or absorb: it belongs in the `//!` block. The rule fails loudly on both sides of the gap,
# including a `//` note the source index would otherwise attach to the first import.
prepare module_doc_header_ordinary_comment
cat >"$T/module_doc_header_ordinary_comment/probe.zig" <<'EOF'
//! Module doc.
// free note
const std = @import("std");
EOF
expect_red module_doc_header_ordinary_comment \
    'an ordinary comment between the doc and the first entity' \
    python3 "$TOOLS/../tidy-zig-layout.py" --blank-lines --check -v \
    --root "$T/module_doc_header_ordinary_comment/probe.zig"

# A `///` block directly above the first declaration documents that declaration; it is not prose in
# the module-doc gap. Upstream writes this shape in eleven compiler and standard-library files, so
# refusing it would fail every one of them by name.
prepare module_doc_header_declaration_doc
cat >"$T/module_doc_header_declaration_doc/probe.zig" <<'EOF'
//! Module doc.

/// The module's main type.
const T = struct {
    value: u8,
};
EOF
expect_green module_doc_header_declaration_doc python3 "$TOOLS/../tidy-zig-layout.py" \
    --blank-lines --check -v --root "$T/module_doc_header_declaration_doc/probe.zig"

# A file whose type is `@This()` puts its root fields before any declaration, so the entity after
# the module doc is a field and not a declaration. Measuring to the first declaration would span the
# whole field block and report its `///` prose as prose in the header gap.
prepare module_doc_header_root_field
cat >"$T/module_doc_header_root_field/probe.zig" <<'EOF'
//! Corresponds to something that Zig source code can `@import`.

/// The root directory of the module.
root: u8,
EOF
expect_green module_doc_header_root_field python3 "$TOOLS/../tidy-zig-layout.py" \
    --blank-lines --check -v --root "$T/module_doc_header_root_field/probe.zig"

# The import block is seeded by the index's `is_import` fact, not by a text scan for `@import(`. A
# function body or a `test` block that imports something is a local binding, and treating the
# declaration as an import would collapse its blank line into the block above.
prepare import_block_local_import
cat >"$T/import_block_local_import/probe.zig" <<'EOF'
const std = @import("std");

fn helper() void {
    const local = @import("local.zig");
    _ = local;
}
EOF
expect_green import_block_local_import python3 "$TOOLS/../tidy-zig-layout.py" \
    --blank-lines --check -v --root "$T/import_block_local_import/probe.zig"

prepare import_block_test_import
cat >"$T/import_block_test_import/probe.zig" <<'EOF'
//! Module doc.

pub const lowerFnBody = @import("Pass.zig").lowerFnBody;

test {
    _ = @import("Other.zig");
}
EOF
expect_green import_block_test_import python3 "$TOOLS/../tidy-zig-layout.py" \
    --blank-lines --check -v --root "$T/import_block_test_import/probe.zig"

# The import block is the `@import` seeds plus their alias closure: a direct alias (`alias = std`),
# a nested path (`std.debug.assert`), and a path rooted at an alias (`builtin.Type`) all stay dense.
# A one-dot-only regex would break the nested paths; a one-pass loop would miss `builtin.Type`.
prepare import_alias_derived
cat >"$T/import_alias_derived/probe.zig" <<'EOF'
const std = @import("std");
const alias = std;
const mem = std.mem;
const builtin = std.builtin;
const builtin_type = builtin.Type;
const debug = std.debug.assert;
const options = std.Build.InstallDirectoryOptions;
EOF
expect_green import_alias_derived python3 "$TOOLS/../tidy-zig-layout.py" \
    --blank-lines --check -v --root "$T/import_alias_derived/probe.zig"

# Zig lets a declaration be used before it is defined. The alias closure is a fixed point over the
# whole file, not a source-order scan, so names written above their `@import` seed still join the
# block; a one-pass scan would plan blank lines across this dense block.
prepare import_alias_forward_ref
cat >"$T/import_alias_forward_ref/probe.zig" <<'EOF'
const deep = builtin.Type;
const builtin = std.builtin;
const alias = std;
const std = @import("std");
EOF
expect_green import_alias_forward_ref python3 "$TOOLS/../tidy-zig-layout.py" \
    --blank-lines --check -v --root "$T/import_alias_forward_ref/probe.zig"

# A dotted path rooted outside the import block is a value, not an alias. This shape is a text
# probe, not a compiled program: a rule that matched every dotted RHS would keep `std` and `value`
# dense, while the root-tracked rule plans the blank line that ends the import block.
prepare import_alias_nonimport_root
cat >"$T/import_alias_nonimport_root/probe.zig" <<'EOF'
const std = @import("std");
const value = holder.field;
EOF
expect_red import_alias_nonimport_root 'one blank line between std and value' \
    python3 "$TOOLS/../tidy-zig-layout.py" --blank-lines --check -v \
    --root "$T/import_alias_nonimport_root/probe.zig"

# The block itself has no blank lines, like a container's fields. A blank between two import-block
# names is planned away; without this side a rule that merely preserved every gap would pass the
# green above.
prepare import_block_dense
cat >"$T/import_block_dense/probe.zig" <<'EOF'
const std = @import("std");

const mem = std.mem;
EOF
expect_red import_block_dense 'one blank line between std and mem' \
    python3 "$TOOLS/../tidy-zig-layout.py" --blank-lines --check -v \
    --root "$T/import_block_dense/probe.zig"

# The boundary needs a red side: an ordinary declaration after the alias block still owes one blank
# line, so a checker that stopped reading at the last alias would pass the green above for the
# wrong reason.
prepare import_alias_dotted_boundary
cat >"$T/import_alias_dotted_boundary/probe.zig" <<'EOF'
const std = @import("std");
const mem = std.mem;
const debug = std.debug.assert;
const options = std.Build.InstallDirectoryOptions;
const ordinary = 1;
EOF
expect_red import_alias_dotted_boundary 'one blank line between options and ordinary' \
    python3 "$TOOLS/../tidy-zig-layout.py" --blank-lines --check -v \
    --root "$T/import_alias_dotted_boundary/probe.zig"

# A file-scope declaration whose value is a field access off `@import` is still an import (the
# index's `is_import` covers it), so the block stays dense. A text seed anchored at the
# declaration would have to allow the field access; one anchored at the initializer does either way.
prepare import_dotted_value
cat >"$T/import_dotted_value/probe.zig" <<'EOF'
const std = @import("std");
const Foo = @import("foo.zig").Foo;
EOF
expect_green import_dotted_value python3 "$TOOLS/../tidy-zig-layout.py" \
    --blank-lines --check -v --root "$T/import_dotted_value/probe.zig"

# An `@import` inside a nested body binds no file-scope name: the container is an ordinary
# declaration, so it owes the blank line that ends the import block. A text search over the whole
# declaration span would call it an import and plan the opposite (the blank line removed).
prepare import_nested_body_import
cat >"$T/import_nested_body_import/probe.zig" <<'EOF'
const std = @import("std");
const Wrapper = struct {
    const inner = @import("std");
};
EOF
expect_red import_nested_body_import 'one blank line between std and Wrapper' \
    python3 "$TOOLS/../tidy-zig-layout.py" --blank-lines --check -v \
    --root "$T/import_nested_body_import/probe.zig"

# The same shape in a `test` body: the block is a declaration of the file, not an import, so the
# blank line above it stays. This is the shape the lowering pass facade carries.
prepare import_test_body_import
cat >"$T/import_test_body_import/probe.zig" <<'EOF'
const std = @import("std");
test {
    _ = @import("std");
}
EOF
expect_red import_test_body_import 'one blank line between std and <anonymous>' \
    python3 "$TOOLS/../tidy-zig-layout.py" --blank-lines --check -v \
    --root "$T/import_test_body_import/probe.zig"

# The gap between a local declaration and the literal a function returns is located from the
# indexed `return` statement that holds the children, not by reading the text above them. The probe
# keeps the header right above the declarations and puts fifty fields between it and the first named
# child, so an implementation that searched preceding lines with a fixed reach would never arrive and
# would report the defect as a clean file. Both sides are pinned: a reach that fails silently reads
# exactly like a passing check.
clone_lowering source_layout_tail
python3 - "$T/source_layout_tail/z_lowering/LayoutTooth.zig" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1])
fields = "".join(f"        field_{i}: u32 = {i},\n" for i in range(50))
p.write_text(
    "const StandIn = struct { marker: u8 = 0 };\n\n"
    "fn build(comptime T: type) type {\n"
    "    const read_only = T == void;\n"
    "    const SemaPtr = if (read_only) *const StandIn else *const StandIn;\n"
    "    return struct {\n"
    + fields
    + "        const Child = struct {\n"
    "            value: u8 = 0,\n"
    "        };\n"
    "    };\n"
    "}\n"
)
PY
expect_red source_layout_tail 'line [0-9]+: one blank line before the returned container' \
    python3 "$TOOLS/../tidy-zig-layout.py" --check -v --root "$T/source_layout_tail/z_lowering"

# The boundary: the same literal with its gap in place stays green, so the red above is the missing
# blank line and not the fifty fields the probe adds.
clone_lowering source_layout_tail_ok
python3 - "$T/source_layout_tail_ok/z_lowering/LayoutTooth.zig" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1])
fields = "".join(f"        field_{i}: u32 = {i},\n" for i in range(50))
p.write_text(
    "const StandIn = struct { marker: u8 = 0 };\n\n"
    "fn build(comptime T: type) type {\n"
    "    const read_only = T == void;\n"
    "    const SemaPtr = if (read_only) *const StandIn else *const StandIn;\n\n"
    "    return struct {\n"
    + fields
    + "        const Child = struct {\n"
    "            value: u8 = 0,\n"
    "        };\n"
    "    };\n"
    "}\n"
)
PY
expect_green source_layout_tail_ok python3 "$TOOLS/../tidy-zig-layout.py" --check -v \
    --root "$T/source_layout_tail_ok/z_lowering"

# tidy --blank-lines, the returned literal's introducing statement: a helper declared *inside*
# the factory holds containers and its own `return`, and both sit in the factory's body span. A rule
# that chose the nearest `return` by position would measure the helper's statement and write the
# blank line in the wrong place; one that required expression containment would find no match at all
# (the containers are declared *before* the returned literal) and skip the function silently. The
# probe pins both halves: the helper keeps its own gap, and the factory gets one before its return.
prepare source_layout_nested_return
mkdir -p "$T/source_layout_nested_return"
cat >"$T/source_layout_nested_return/probe.zig" <<'PROBE'
fn outer() type {
    const Inner = struct {
        fn build() type {
            const Deep = struct { x: u8 };
            return Deep;
        }
    };
    _ = Inner;
    const N = 4;
    return struct {
        slots: [N]u8,
    };
}
PROBE
expect_red source_layout_nested_return 'before the returned container in outer' \
    python3 "$TOOLS/../tidy-zig-layout.py" --check -v --root "$T/source_layout_nested_return/probe.zig"
expect_red source_layout_nested_return_helper 'before the returned container in build' \
    python3 "$TOOLS/../tidy-zig-layout.py" --check -v --root "$T/source_layout_nested_return/probe.zig"

# The boundary: applying the plan twice must reach a fixed point, or the gate would keep reporting
# a file it already rewrote.
cp "$T/source_layout_nested_return/probe.zig" "$T/source_layout_nested_return/fixed.zig"
python3 "$TOOLS/../tidy-zig-layout.py" --blank-lines --apply \
    --root "$T/source_layout_nested_return/fixed.zig" >/dev/null 2>&1
expect_green source_layout_nested_return_idempotent \
    python3 "$TOOLS/../tidy-zig-layout.py" --blank-lines --check -v \
    --root "$T/source_layout_nested_return/fixed.zig"

# 1e. test registration: a module missing from the facade test block. Its root type is never
# created, so its tests drop out of `test-unit`; the gate derives the file set from the directory,
# so a green here would mean the registration list is not being read.
clone_lowering test_registration
python3 - "$T/test_registration/z_lowering.zig" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); t = p.read_text()
old = '    _ = @import("z_lowering/AirWriter.zig");\n'
assert t.count(old) == 1
p.write_text(t.replace(old, "", 1))
PY
expect_red test_registration 'z_lowering/AirWriter.zig is not imported by the facade test block' \
    python3 "$TOOLS/check-test-registration.py" --facade "$T/test_registration/z_lowering.zig"

# 1b-bis. source-set-rebase: the merge hands a gate a span that was never shifted. The defect this
# gate exists for was exactly this shape -- a newer bridge fact kept its file-local offsets while
# every reader treated them as offsets into the concatenation -- so the tooth regresses the merge
# itself rather than doctoring a fixture: it puts the old key whitelist back and requires the gate
# to name the unshifted field.
prepare source_set_rebase
mkdir -p "$T/source_set_rebase/lib" "$T/source_set_rebase/gates"
cp "$TOOLS/../lib/lowering_sources.py" "$T/source_set_rebase/lib/"
cp "$TOOLS/check-source-set-rebase.py" "$T/source_set_rebase/gates/"
python3 - "$T/source_set_rebase/lib/lowering_sources.py" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); t = p.read_text()
old = """            items = [shift(item, start) for item in record[name]]
            rebase_identifiers(items, file_bases, name)
            if name == "containers":
                for item in items:
                    item["field_start"] += field_index"""
new = """            items = [{**item} for item in record[name]]
            rebase_identifiers(items, file_bases, name)
            for item in items:
                for key in ("span", "body_span", "return_type_span", "type_span", "condition_span", "else_span"):
                    if key in item:
                        item[key] = shift(item[key], start)
                if name == "switches":
                    item["cases"] = [shift(case, start) for case in item.get("cases", ())]
                if name == "containers":
                    item["field_start"] += field_index"""
assert t.count(old) == 1, "the whole-item rebase anchor moved"
p.write_text(t.replace(old, new, 1))
PY
expect_red source_set_rebase 'first_param_type_span is .*expected' \
    env PYTHONPATH="$T/source_set_rebase/lib:$TOOLS/../source-ast:$TOOLS/../lib" \
    python3 "$T/source_set_rebase/gates/check-source-set-rebase.py"

# 1c. check-borrow-lifetimes: a map iterator used after the map is mutated. The loop condition is
# the textual last use, but it runs again after the body, so a rehash in the body is the hazard.
clone_lowering borrow_map
cat >>"$T/borrow_map/z_lowering.zig" <<'EOF'

fn borrow_map_probe(map: *std.AutoHashMapUnmanaged(u32, u32)) void {
    var it = map.valueIterator();
    while (it.next()) |value| {
        map.put(0, 0) catch return;
        _ = value;
    }
}
EOF
expect_red borrow_map 'map_mutation CHECK' python3 "$TOOLS/check-borrow-lifetimes.py" \
    "$T/borrow_map/z_lowering.zig"

# 1d. check-borrow-lifetimes: a named slab slice used after the owning list grew.
clone_lowering borrow_slab
cat >>"$T/borrow_slab/z_lowering.zig" <<'EOF'

fn borrow_slab_probe(list: *std.ArrayListUnmanaged(u32)) void {
    const items = list.items;
    list.append(std.heap.page_allocator, 0) catch return;
    _ = items;
}
EOF
expect_red borrow_slab 'slab_mutation CHECK' python3 "$TOOLS/check-borrow-lifetimes.py" \
    "$T/borrow_slab/z_lowering.zig"

# 1e. check-borrow-lifetimes: a `for (list.items)` range input grown in its own body. The index's
# loop span is what makes the body boundary exact; the named-bind case above does not cover it.
clone_lowering borrow_slab_range
cat >>"$T/borrow_slab_range/z_lowering.zig" <<'EOF'

fn borrow_slab_range_probe(list: *std.ArrayListUnmanaged(u32)) void {
    for (list.items) |item| {
        list.append(std.heap.page_allocator, item) catch return;
    }
}
EOF
expect_red borrow_slab_range 'slab_range_mutation CHECK' python3 "$TOOLS/check-borrow-lifetimes.py" \
    "$T/borrow_slab_range/z_lowering.zig"

# 1f. check-borrow-lifetimes: the green boundary of the same rule. A mutation in the loop's `else`
# runs after the last condition failed, so the iterator is no longer live. Reading the whole node
# instead of `body_span` would flag this and make the gate over-approximate every `while ... else`.
clone_lowering borrow_map_else
cat >>"$T/borrow_map_else/z_lowering.zig" <<'EOF'

fn borrow_map_else_probe(map: *std.AutoHashMapUnmanaged(u32, u32)) void {
    var it = map.valueIterator();
    while (it.next()) |value| {
        _ = value;
    } else {
        map.put(0, 0) catch return;
    }
}
EOF
expect_green borrow_map_else python3 "$TOOLS/check-borrow-lifetimes.py" \
    "$T/borrow_map_else/z_lowering.zig"

# 1g. check-borrow-lifetimes: a growth hidden behind a `//` inside a string literal. The purity model
# decides whether a scope is audited at all, so a growth this scan cannot see turns a dangerous scope
# into a pure one -- the rules then skip it and the gate reports a clean sweep over code it never
# looked at. `escapesByTagAlone` is pure, so making it grow has to move the impure count by exactly one.
clone_lowering borrow_slash
python3 - "$T/borrow_slash/z_lowering/AllocStorage.zig" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); t = p.read_text()
anchor = 'fn escapesByTagAlone(tag: Air.Inst.Tag) bool {'
assert t.count(anchor) == 1, "the escapesByTagAlone anchor moved"
brace = t.index('{', t.index(')', t.index(anchor)))
growth = '\n    log.debug("a // b", .{}); try self.writer.append(.nop, .{});\n'
p.write_text(t[:brace + 1] + growth + t[brace + 1:])
PY
if out=$(python3 "$TOOLS/check-borrow-lifetimes.py" "$T/borrow_slash/z_lowering.zig" 2>&1); then
    base=$(python3 "$TOOLS/check-borrow-lifetimes.py" "$PROJ_ROOT/src/z_lowering.zig" 2>&1 |
        sed -n 's/.*(\([0-9]*\) impure scopes).*/\1/p')
    doctored=$(printf '%s\n' "$out" | sed -n 's/.*(\([0-9]*\) impure scopes).*/\1/p')
    if [ -n "$base" ] && [ "$doctored" = "$((base + 1))" ]; then
        echo "SWEEP PASS borrow_slash: the growth behind the string's // still marks the scope impure"
        pass=$((pass + 1))
    else
        echo "SWEEP FAIL borrow_slash: impure scopes $doctored, wanted $((base + 1)) -- the growth was read as a comment"
        fail=$((fail + 1))
    fi
else
    echo "SWEEP FAIL borrow_slash: the doctored copy was rejected outright"
    fail=$((fail + 1))
fi

# 2. air-data lockstep: one schema row names a member Air.zig does not document for the tag.
clone_lowering airdata
python3 - "$T/airdata/z_lowering/InstSchema.zig" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); t = p.read_text()
old = '.{ .tag = .alloc, .data_form = .ty },'
assert t.count(old) == 1
p.write_text(t.replace(old, '.{ .tag = .alloc, .data_form = .bin_op },', 1))
PY
expect_red airdata 'InstSchema says' python3 "$TOOLS/check-air-data-lockstep.py" \
    "$T/airdata/z_lowering.zig" "$PROJ_ROOT/src/Air.zig"

# 2a. air-data lockstep: the writer citation that is the only statement of a narrow window is gone.
clone_lowering airdata_cited
python3 - "$T/airdata_cited/z_lowering/InstSchema.zig" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); t = p.read_text()
old = '.{ .tag = .neg_optimized, .data_form = .un_op }, // writer: addUnOp shared with neg, Sema.zig'
assert t.count(old) == 1
p.write_text(t.replace(old, '.{ .tag = .neg_optimized, .data_form = .un_op },', 1))
PY
expect_red airdata_cited 'carries no writer citation' python3 "$TOOLS/check-air-data-lockstep.py" \
    "$T/airdata_cited/z_lowering.zig" "$PROJ_ROOT/src/Air.zig"

# 2b. air-data lockstep: a form arm reads a member other than the one the form names. The switch
# stays exhaustive, so only the walk-side comparison can see the wrong slot.
clone_lowering airdata_form
python3 - "$T/airdata_form/z_lowering/Operands.zig" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); t = p.read_text()
old = ".un_op => walker.visitMemberOperands(&data.un_op, ctx),"
assert t.count(old) == 1
new = ".un_op => walker.visitMemberOperands(&data.bin_op, ctx),"
p.write_text(t.replace(old, new, 1))
PY
expect_red airdata_form 'operand walk reads bin_op' python3 "$TOOLS/check-air-data-lockstep.py" \
    "$T/airdata_form/z_lowering.zig" "$PROJ_ROOT/src/Air.zig"

# 2c. air-data lockstep: a consumer decodes a record the schema models itself instead of asking the
# view, which is the pairing the row exists to make impossible (the member and the record come from
# one row, or they can disagree).
clone_lowering airdata_raw
python3 - "$T/airdata_raw/z_lowering/TaskDrive.zig" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); t = p.read_text()
old = "    const drive_inputs = InstView.payloadAs(sema, z_inst, .ty_pl_bin);"
assert t.count(old) == 1
new = "    const drive_inputs = AirView.headerOf(sema, Air.Bin, z_inst, InstView.dataAs(sema, z_inst, .ty_pl).payload).data;"
p.write_text(t.replace(old, new, 1))
PY
expect_red airdata_raw 'reads Bin with the raw helper' python3 "$TOOLS/check-air-data-lockstep.py" \
    "$T/airdata_raw/z_lowering.zig" "$PROJ_ROOT/src/Air.zig"

# air-data lockstep: a consumer decodes a record no payload form models. The schema gap is the
# finding, not a licence to read beside the table; the fix is to add the form, not this call.
clone_lowering airdata_unmodeled
python3 - "$T/airdata_unmodeled/z_lowering/TaskDrive.zig" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); t = p.read_text()
old = "    const drive_inputs = InstView.payloadAs(sema, z_inst, .ty_pl_bin);"
assert t.count(old) == 1
new = old + "\n    _ = AirView.headerOf(sema, Air.ShuffleOneMask, z_inst, 0);"
p.write_text(t.replace(old, new, 1))
PY
expect_red airdata_unmodeled 'no payload form models it' python3 "$TOOLS/check-air-data-lockstep.py" \
    "$T/airdata_unmodeled/z_lowering.zig" "$PROJ_ROOT/src/Air.zig"

# air-data lockstep: a literal `appendInst` names a tag and a Data member side by side. The pair is
# type-checked only as two fields, so a wrong member keeps compiling; the schema row is the ledger.
clone_lowering airdata_append_literal
python3 - "$T/airdata_append_literal/z_lowering/TaskDrive.zig" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); t = p.read_text()
old = """    const terminal_block_inst = try writer.appendInst(.{ .tag = .block, .data = .{ .ty_pl = .{"""
assert t.count(old) == 1
new = """    const terminal_block_inst = try writer.appendInst(.{ .tag = .block, .data = .{ .pl_op = .{"""
p.write_text(t.replace(old, new, 1))
PY
expect_red airdata_append_literal 'appends block with data pl_op, schema names ty_pl' python3 "$TOOLS/check-air-data-lockstep.py" \
    "$T/airdata_append_literal/z_lowering.zig" "$PROJ_ROOT/src/Air.zig"

# 2d. air-data lockstep: a consumer takes a slice of the shared extra table, which no window
# proved; the same words are reachable through the decoded handle.
clone_lowering airdata_extra
python3 - "$T/airdata_extra/z_lowering/TaskSpawn.zig" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); t = p.read_text()
old = "        try site.init_args.appendSlice(zcu.gpa, InstView.windowWords(Air.Inst.Ref, spawn.init_args));"
assert t.count(old) == 1
new = "        try site.init_args.appendSlice(zcu.gpa, @as([]const Air.Inst.Ref, @ptrCast(sema.air_extra.items[spawn.init_args.off..][0..init_args_len])));"
p.write_text(t.replace(old, new, 1))
PY
expect_red airdata_extra 'takes a slice of air_extra' python3 "$TOOLS/check-air-data-lockstep.py" \
    "$T/airdata_extra/z_lowering.zig" "$PROJ_ROOT/src/Air.zig"

# 2e. air-data lockstep: an alias of the shared extra table. The alias hides the offset from the
# index arm, so the check reads the take itself -- which is why an alias cannot launder a raw read.
clone_lowering airdata_extra_alias
python3 - "$T/airdata_extra_alias/z_lowering/TaskDrive.zig" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); t = p.read_text()
old = "    const drive_inputs = InstView.payloadAs(sema, z_inst, .ty_pl_bin);"
assert t.count(old) == 1
new = old + "\n    const leaked_words = sema.air_extra.items;\n    if (leaked_words.len != 0 and leaked_words[0] == 0) return error.OutOfMemory;"
p.write_text(t.replace(old, new, 1))
PY
expect_red airdata_extra_alias 'takes air_extra' python3 "$TOOLS/check-air-data-lockstep.py" \
    "$T/airdata_extra_alias/z_lowering.zig" "$PROJ_ROOT/src/Air.zig"

# 2f. air-data lockstep, green side: a direct `len` read cannot reach a word, so a function that
# only measures the table stays green. Without this boundary a take-shaped rule would flag every
# length read and the allowlist would grow to hide the real ones.
clone_lowering airdata_extra_length
python3 - "$T/airdata_extra_length/z_lowering/TaskDrive.zig" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); t = p.read_text()
old = "    const drive_inputs = InstView.payloadAs(sema, z_inst, .ty_pl_bin);"
assert t.count(old) == 1
new = old + "\n    if (sema.air_extra.items.len == 0) return error.OutOfMemory;"
p.write_text(t.replace(old, new, 1))
PY
expect_green airdata_extra_length python3 "$TOOLS/check-air-data-lockstep.py" \
    "$T/airdata_extra_length/z_lowering.zig" "$PROJ_ROOT/src/Air.zig"

# 2g. air-data lockstep: the function allowlist shrinks with the code. A function that stops taking
# the table leaves a line that reads as a live exception after the exception ended.
clone_lowering airdata_extra_stale
python3 - "$T/airdata_extra_stale/z_lowering/AirChecks.zig" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); t = p.read_text()
old = "    const extra_items = sema.air_extra.items;"
assert t.count(old) == 1
new = "    const extra_items: []const u32 = &.{};"
p.write_text(t.replace(old, new, 1))
PY
expect_red airdata_extra_stale 'no longer takes air_extra' python3 "$TOOLS/check-air-data-lockstep.py" \
    "$T/airdata_extra_stale/z_lowering.zig" "$PROJ_ROOT/src/Air.zig"

# 2h. air-data lockstep: an upper layer reads the switch case table through the raw unwrap. The
# typed payload proves the whole table first, so only the gate can see the second decode path.
clone_lowering airdata_switch
python3 - "$T/airdata_switch/z_lowering/Emitter.zig" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); t = p.read_text()
old = "    const switch_payload = InstView.payloadAs(self.sema, inst, .pl_op_switch);"
assert t.count(old) == 1
new = old + "\n    const raw_switch = AirView.of(self.sema).unwrapSwitch(inst);\n    _ = raw_switch;"
p.write_text(t.replace(old, new, 1))
PY
expect_red airdata_switch 'reads switch cases with unwrapSwitch' python3 "$TOOLS/check-air-data-lockstep.py" \
    "$T/airdata_switch/z_lowering.zig" "$PROJ_ROOT/src/Air.zig"

# 2i. air-data lockstep: an upper layer takes the instruction table's `Data` column instead of
# naming the schema form. The take type-checks (the union has the member), so only the gate can see
# that the member came from a tag arm rather than from the schema row.
clone_lowering airdata_data
python3 - "$T/airdata_data/z_lowering/PlanTables.zig" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); t = p.read_text()
old = "const container_ty = InstView.dataAs(sema, inst, .ty_pl).ty.toType().toIntern();"
assert t.count(old) == 1
new = "const container_ty = sema.air_instructions.items(.data)[@intFromEnum(inst)].ty_pl.ty.toType().toIntern();"
p.write_text(t.replace(old, new, 1))
PY
expect_red airdata_data "takes air_instructions' data column" python3 "$TOOLS/check-air-data-lockstep.py" \
    "$T/airdata_data/z_lowering.zig" "$PROJ_ROOT/src/Air.zig"

# 2j. air-data lockstep, green side: an owning layer may take the column more than once; the
# allowlist is the layer, not one blessed take.
clone_lowering airdata_data_raw
python3 - "$T/airdata_data_raw/z_lowering/InstView.zig" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); t = p.read_text()
old = "fn rawData(self: InstView) Air.Inst.Data {"
assert t.count(old) == 1
new = ("fn dataProbe(self: InstView) Air.Inst.Data {\n"
       "    return self.sema.air_instructions.items(.data)[@intFromEnum(self.inst)];\n}\n\n"
       "fn rawData(self: InstView) Air.Inst.Data {")
p.write_text(t.replace(old, new, 1))
PY
expect_green airdata_data_raw python3 "$TOOLS/check-air-data-lockstep.py" \
    "$T/airdata_data_raw/z_lowering.zig" "$PROJ_ROOT/src/Air.zig"

# 3. walk lockstep: a form whose member holds operands is skipped by the data half. The form switch
# stays exhaustive either way, so only the liveness comparison sees that the tags behind it stopped
# being walked.
clone_lowering walk
python3 - "$T/walk/z_lowering/Operands.zig" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); t = p.read_text()
old = "                .ty_op => walker.visitMemberOperands(&data.ty_op, ctx),\n"
assert t.count(old) == 1
new = "                .ty_op => .{ .ok = true, .found = false },\n"
p.write_text(t.replace(old, new, 1))
PY
expect_red walk 'skips form ty_op .*liveness reads operands' python3 "$TOOLS/check-walk-lockstep.py" \
    "$T/walk/z_lowering.zig" "$PROJ_ROOT/src/Air.zig" "$PROJ_ROOT/src/Air/Liveness.zig" \
    "$PROJ_ROOT/src/Sema.zig"

# 3a. walk lockstep: the vacant-slot acknowledgement outlives the writer that justified it. A writer
# that starts filling the operand slot turns the over-read into a real operand liveness does not
# know about, so the row's citation must not be enough: the gate reads Sema.
clone_lowering walk_vacant
python3 - "$PROJ_ROOT/src/Sema.zig" "$T/walk_vacant/Sema.zig" <<'PY'
import sys, pathlib
source = pathlib.Path(sys.argv[1]).read_text()
start = source.index("fn zirWasmMemorySize(")
end = source.index("fn zirWasmMemoryGroup", start) if "fn zirWasmMemoryGroup" in source[start:] else source.index("fn zirWasmMemoryGrow", start)
body = source[start:end]
old = ".operand = .none,"
assert body.count(old) == 1, body.count(old)
pathlib.Path(sys.argv[2]).write_text(source[:start] + body.replace(old, ".operand = .none_but_filled,", 1) + source[end:])
PY
expect_red walk_vacant 'zirWasmMemorySize no longer leaves the operand slot' python3 "$TOOLS/check-walk-lockstep.py" \
    "$T/walk_vacant/z_lowering.zig" "$PROJ_ROOT/src/Air.zig" "$PROJ_ROOT/src/Air/Liveness.zig" \
    "$T/walk_vacant/Sema.zig"

# A visitFixedRefs arm whose record name is wrong still has the right offsets when the two structs
# share a Ref prefix: VectorCmp and Bin both lead with {lhs, rhs}, so an arm that says `Air.Bin`
# walks the right words and proves only a two-word window of the three-word record. The gate
# derives the record's leading Ref prefix from the name the arm hands over, so it must also require
# the name the row pins -- otherwise this drift is green.
clone_lowering walk_record
python3 - "$T/walk_record/z_lowering/Operands.zig" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); t = p.read_text()
old = ".ty_pl_vector_cmp => return walker.visitFixedRefs(idx, walker.tyPl(idx).payload, Air.VectorCmp, ctx),"
assert t.count(old) == 1
new = ".ty_pl_vector_cmp => return walker.visitFixedRefs(idx, walker.tyPl(idx).payload, Air.Bin, ctx),"
p.write_text(t.replace(old, new, 1))
PY
expect_red walk_record 'ty_pl_vector_cmp: extra arm names Bin, VectorCmp requires VectorCmp' \
    python3 "$TOOLS/check-walk-lockstep.py" \
    "$T/walk_record/z_lowering.zig" "$PROJ_ROOT/src/Air.zig" "$PROJ_ROOT/src/Air/Liveness.zig" \
    "$PROJ_ROOT/src/Sema.zig"

# 4. body containers: a container dropped from the fallback refusal list.
clone_lowering body
python3 - "$T/body/z_lowering/TagSets.zig" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); t = p.read_text()
old = "    .loop_switch_br, .dbg_inline_block,\n};"
assert t.count(old) == 1
p.write_text(t.replace(old, "    .loop_switch_br,\n};", 1))
PY
expect_red body 'TagSets.body_container is missing' python3 "$TOOLS/check-body-container-lockstep.py" \
    --file "$T/body/z_lowering.zig"

# 4b. body containers: both InstLoc locators drop the cleanup-host arm. The compiler cannot catch
# this -- each walker is an if/else chain on Air.Inst.Tag, not an exhaustive switch -- so the gate
# has to name the missing z_call in the first walker and the stray replacement tag.
clone_lowering instloc
python3 - "$T/instloc/z_lowering/InstLoc.zig" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); t = p.read_text()
old = "        } else if (inst_tag == .z_call) {"
assert t.count(old) == 2
p.write_text(t.replace(old, "        } else if (inst_tag == .z_task) {"))
PY
expect_red instloc 'locateNextExpansionRec.*z_' python3 "$TOOLS/check-body-container-lockstep.py" \
    --file "$T/instloc/z_lowering.zig"

# 4c. body containers: the emission-order walk drops a container arm. The compiler cannot catch this
# one either -- the fallback refuses only tags TagSets still names, and `block` stays there -- so the
# gate has to name the missing descent.
clone_lowering order_recording
python3 - "$T/order_recording/z_lowering/EmissionOrder.zig" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); t = p.read_text()
old = """            .block => {
                try self.recordMember(body_id, inst, &previous);
                const child = self.body_tree.childBodyId(inst, .block_body, .none) orelse return .{
                    .body_id = body_id,
                    .inst = inst,
                    .reason = .child_body,
                };
                if (try self.recordBody(child)) |failure| return failure;
            },"""
assert t.count(old) == 1
new = """            .block => {
                try self.recordMember(body_id, inst, &previous);
                _ = self.body_tree.childBodyId(inst, .block_body, .none);
            },"""
p.write_text(t.replace(old, new, 1))
PY
expect_red order_recording 'recordBody does not descend into: block' python3 "$TOOLS/check-body-container-lockstep.py" \
    --file "$T/order_recording/z_lowering.zig"

# 5. tag placement: a tag declared non-register with no arm of its own.
clone_lowering tagplace
python3 - "$T/tagplace/z_lowering/TagSets.zig" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); t = p.read_text()
old = "const non_register = [_]Air.Inst.Tag{\n"
assert t.count(old) == 1
p.write_text(t.replace(old, old + "    .breakpoint,\n", 1))
PY
expect_red tagplace 'TagSets.non_register members with no arm' python3 "$TOOLS/check-tag-placement.py" \
    --file "$T/tagplace/z_lowering.zig"

# A mirror table that silently loses a member: the comptime pin still builds, because it only
# iterates the members the mirror names, while the arm the mirror guards stops auditing that tag.
# The gate is the only reader that compares the mirror with its set, so this removal is the shape
# only it can catch.
clone_lowering tagplace_mirror
python3 - "$T/tagplace_mirror/z_lowering/TagSets.zig" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); t = p.read_text()
old = "const no_op_debug_arm = [_]Air.Inst.Tag{ .dbg_var_val, .dbg_var_ptr, .dbg_arg_inline };"
assert t.count(old) == 1
new = "const no_op_debug_arm = [_]Air.Inst.Tag{ .dbg_var_val, .dbg_var_ptr };"
p.write_text(t.replace(old, new, 1))
PY
expect_red tagplace_mirror 'no_op_debug_arm and emits_nothing disagree: dbg_arg_inline' \
    python3 "$TOOLS/check-tag-placement.py" --file "$T/tagplace_mirror/z_lowering.zig"

# 6. ZIR data lockstep: a FieldEnum member removed.
prepare zir
cp "$PROJ_ROOT/lib/std/zig/Zir.zig" "$T/zir/Zir.zig"
python3 - "$T/zir/Zir.zig" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); t = p.read_text()
old = "            pl_node,\n"
assert t.count(old) == 1
p.write_text(t.replace(old, "", 1))
PY
expect_red zir 'not in lockstep' python3 "$TOOLS/check-zir-data-lockstep.py" "$T/zir/Zir.zig"

# 7. glossary anchors: one anchor renamed to a symbol that does not exist.
prepare gloss
cp "$PROJ_ROOT/docs/glossary.md" "$T/gloss/glossary.md"
python3 - "$T/gloss/glossary.md" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); t = p.read_text()
for candidate in ("TaskDrive.emitSequence", "SpillAnalysis.analyze", "lowerFnBody"):
    if "`%s`" % candidate in t:
        p.write_text(t.replace("`%s`" % candidate, "`%sGone`" % candidate, 1))
        print("renamed anchor:", candidate)
        break
else:
    raise SystemExit("no anchor to rename")
PY
expect_red gloss 'stale anchor' python3 "$TOOLS/check-glossary-anchors.py" --glossary "$T/gloss/glossary.md"

# 7b. glossary anchors, the arm that resolves a dotted path: an anchor naming a declaration that
# only a function-local of the same name still spells. The word-boundary fallback would accept it --
# the name survives in the source -- and that is exactly the false green the path arm exists to close:
# move a declaration and an unrelated local of the same name keeps the anchor alive.
prepare gloss_local
cat >"$T/gloss_local/scope.zig" <<'ZIG'
pub const SweepScope = struct {
    const kept: u8 = 0;

    fn read() u8 {
        const moved: u8 = 1;
        return moved;
    }
};
ZIG
printf '# sweep\n\n| a | `SweepScope.moved` |\n' >"$T/gloss_local/glossary.md"
expect_red gloss_local 'stale anchor: SweepScope.moved' python3 "$TOOLS/check-glossary-anchors.py" \
    --glossary "$T/gloss_local/glossary.md" --source "$T/gloss_local/scope.zig"

# 7c. source parsing: a tool that re-implements the Zig lexer. The gate scans the tool tree, so the
# case builds a scratch root with one tool that counts braces per line -- the exact shape the rule
# forbids, because it reads the `{` inside a format string as a body brace and the shifted window
# still looks like a function.
prepare srcparse
mkdir -p "$T/srcparse/work/tools/gates"
cat >"$T/srcparse/work/tools/gates/rogue.py" <<'PY'
def scope(lines):
    depth = 0
    for line in lines:
        depth += line.count("{") - line.count("}")
    return depth
PY
expect_red srcparse 're-implemented source parsing' python3 "$TOOLS/check-source-parsing.py" \
    --root "$T/srcparse"

# 8. IR verifier: the assertion flag switched off in a copy.
prepare irv
cp "$PROJ_ROOT/src/zig_llvm.cpp" "$T/irv/zig_llvm.cpp"
python3 - "$T/irv/zig_llvm.cpp" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); t = p.read_text()
old = "static const bool assertions_on = true;"
assert t.count(old) == 1
p.write_text(t.replace(old, "static const bool assertions_on = false;", 1))
PY
expect_red irv 'FAIL' python3 "$TOOLS/check-ir-verifier.py" --file "$T/irv/zig_llvm.cpp"

# 9. source doc refs: a source comment naming a doc file, in a scratch root.
prepare docref
mkdir -p "$T/docref/docs" "$T/docref/src" "$T/docref/lib/std"
: >"$T/docref/docs/design.md"
: >"$T/docref/lib/std/ztask.zig"
printf 'pub const lowerFnBody = 1;\n' >"$T/docref/src/z_lowering.zig"
printf '// see docs/design.md for the rule\npub const x = 1;\n' >"$T/docref/src/injected.zig"
expect_red docref 'doc reference in source' python3 "$TOOLS/check-source-doc-refs.py" --root "$T/docref"

# 10. spec refs: a spec number injected in a scratch corpus (the gate scans --root).
prepare specref
mkdir -p "$T/specref/tests"
printf '// spec 5.2\npub fn main() void {}\n' >"$T/specref/tests/zz-injected.zig"
expect_red specref 'new spec reference' python3 "$TOOLS/check-spec-refs.py" --root "$T/specref"

# 11. zon keywords: the negative fixture replaced by the positive one, in a copy of the fixture
# directory (the gate takes that directory as an argument, so this tree's copy is never edited).
prepare zon
cp "$SCRIPT_DIR/testdata/zon-"*.zon "$T/zon/"
cp "$T/zon/zon-ordinary.zon" "$T/zon/zon-z-call.zon"
expect_red zon 'FAIL' bash "$TOOLS/check-zon-z-keywords.sh" "$T/zon"

# 12-19. work tree hygiene: one injected violation per shape the contract names, in scratch work/
# trees rather than the real one. All three trees are covered because each rots in its own way and a
# check that only reads one of them would pass while the others grow.
#
# 12. a loose file at the top of the log tree, where only run directories belong.
prepare hyg
mkdir -p "$T/hyg/log" "$T/hyg/tmp" "$T/hyg/cache" "$T/hyg/log/run-tests-0101-000000"
echo "PASS x" >"$T/hyg/log/run-tests-0101-000000/matrix.log"
: >"$T/hyg/log/stray.txt"
expect_red hyg 'loose file' bash "$TOOLS/check-work-tree-hygiene.sh" "$T/hyg"

# 13. a well-formed run directory for a suite no entry point runs any more: what a rename leaves
# behind when the old directories are not removed.
prepare hyg-suite
mkdir -p "$T/hyg-suite/log/run-retired-0101-000000" "$T/hyg-suite/tmp" "$T/hyg-suite/cache"
echo "PASS x" >"$T/hyg-suite/log/run-retired-0101-000000/matrix.log"
expect_red hyg-suite 'no entry point runs a suite named' \
    bash "$TOOLS/check-work-tree-hygiene.sh" "$T/hyg-suite"

# 14. a file at the top of the temp tree, where no tool owns it and nothing would ever prune it.
prepare hyg-tmp
mkdir -p "$T/hyg-tmp/log" "$T/hyg-tmp/tmp" "$T/hyg-tmp/cache"
: >"$T/hyg-tmp/tmp/leftover.txt"
expect_red hyg-tmp 'work/tmp/leftover.txt: a loose file' \
    bash "$TOOLS/check-work-tree-hygiene.sh" "$T/hyg-tmp"

# 15. a directory at the top of the temp tree that no tool owns, named like a cache: the shape a
# hand-run compile leaves when it invents a path, and one nothing would ever prune. The name earns a
# signpost to the default pair instead of the generic rule.
prepare hyg-tmp-dir
mkdir -p "$T/hyg-tmp-dir/log" "$T/hyg-tmp-dir/tmp/cache" "$T/hyg-tmp-dir/cache"
expect_red hyg-tmp-dir 'work/tmp/cache: compiler caches live in work/cache' \
    bash "$TOOLS/check-work-tree-hygiene.sh" "$T/hyg-tmp-dir"

# 15b. a script that reaches for the default cache pair instead of naming its role. It compiles fine
# and the only symptom is two consumers sharing one directory, whose clear events then no longer
# apply -- a stale entry reads as a verdict.
prepare hyg-cache-role
mkdir -p "$T/hyg-cache-role/log" "$T/hyg-cache-role/tmp" "$T/hyg-cache-role/cache" "$T/hyg-cache-role/tools"
printf '#!/bin/bash\nzig_co_use_cache local\n' >"$T/hyg-cache-role/tools/rogue.sh"
expect_red hyg-cache-role 'a script must name its cache role' \
    bash "$TOOLS/check-work-tree-hygiene.sh" "$T/hyg-cache-role"

# 15c. a script whose mode says the opposite of its first line: runnable-looking but not runnable.
# Nothing reads the executable bit until someone types the path, and the tools that rewrite files are
# exactly the ones that drop it, so the check has to exist rather than be assumed.
prepare hyg-mode
mkdir -p "$T/hyg-mode/log" "$T/hyg-mode/tmp" "$T/hyg-mode/cache" "$T/hyg-mode/tools"
printf '#!/bin/bash\nzig_co_cache tests/local\n' >"$T/hyg-mode/tools/gate.sh"
chmod 644 "$T/hyg-mode/tools/gate.sh"
expect_red hyg-mode 'has a shebang but is not executable' \
    bash "$TOOLS/check-work-tree-hygiene.sh" "$T/hyg-mode"

# 16. the same shape in the log tree, where only run directories and their pointers belong.
prepare hyg-log-dir
mkdir -p "$T/hyg-log-dir/log/notes" "$T/hyg-log-dir/tmp" "$T/hyg-log-dir/cache"
expect_red hyg-log-dir 'work/log/notes: a directory that is not run-<suite>-<stamp>' \
    bash "$TOOLS/check-work-tree-hygiene.sh" "$T/hyg-log-dir"

# 17. a cache group past the budget its own trimmer reads. The budget is the table's knob, so the
# fixture stays two megabytes instead of naming a group with a small budget.
prepare hyg-cache
mkdir -p "$T/hyg-cache/log" "$T/hyg-cache/tmp" "$T/hyg-cache/cache/tests"
head -c 2097152 /dev/zero >"$T/hyg-cache/cache/tests/blob"
expect_red hyg-cache 'over its .* budget' env ZIG_CO_TESTS_CACHE_MB=1 \
    bash "$TOOLS/check-work-tree-hygiene.sh" "$T/hyg-cache"

# 18. a loose file at the top of the cache tree, where only the budget-table groups belong.
prepare hyg-cache-file
mkdir -p "$T/hyg-cache-file/log" "$T/hyg-cache-file/tmp" "$T/hyg-cache-file/cache"
: >"$T/hyg-cache-file/cache/stray.txt"
expect_red hyg-cache-file 'work/cache/stray.txt: a loose file at the top level' \
    bash "$TOOLS/check-work-tree-hygiene.sh" "$T/hyg-cache-file"

# 19. a directory under work/cache that the budget table does not name: a group nobody trims.
prepare hyg-cache-group
mkdir -p "$T/hyg-cache-group/log" "$T/hyg-cache-group/tmp" "$T/hyg-cache-group/cache/unknown"
expect_red hyg-cache-group 'work/cache/unknown: not a cache group' \
    bash "$TOOLS/check-work-tree-hygiene.sh" "$T/hyg-cache-group"

# 20. reject annotations: a real case log with its error line removed. The log has to belong to a
# case that still exists: a transcript from before a rename would trip the checker's NOFILE arm
# instead, passing the mutation for a reason the removed error line had nothing to do with.
prepare annot
log=""
for candidate in "$PROJ_ROOT"/work/log/run-reject/t_*.c.log; do
    [ -f "$candidate" ] || continue
    case_name="$(basename "$candidate" .c.log)"
    [ -f "$PROJ_ROOT/tests-reject/${case_name#t_}.zig" ] || continue
    log="$candidate"
    break
done
if [ -z "$log" ]; then
    echo "SWEEP SKIP annot: no work/log/run-reject log with a live case (run ./work/run-reject.sh first)"
    skip=$((skip + 1))
else
cp "$log" "$T/annot/$(basename "$log")"
python3 - "$T/annot/$(basename "$log")" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1])
lines = p.read_text(errors="replace").splitlines(True)
kept = [l for l in lines if "error:" not in l]
assert len(kept) != len(lines), "no error line in the chosen log"
p.write_text("".join(kept))
PY
expect_red annot 'FAIL' python3 "$TOOLS/check-reject-annotations.py" "$T/annot"
fi

# 21. duplicate diagnostics: a real case log with its error line printed twice. Same liveness rule
# as the annot mutation: the checker keys a log by its case file.
prepare dup
log=""
for candidate in "$PROJ_ROOT"/work/log/run-reject/t_*.c.log; do
    [ -f "$candidate" ] || continue
    case_name="$(basename "$candidate" .c.log)"
    [ -f "$PROJ_ROOT/tests-reject/${case_name#t_}.zig" ] || continue
    log="$candidate"
    break
done
if [ -z "$log" ]; then
    echo "SWEEP SKIP dup: no work/log/run-reject log with a live case (run ./work/run-reject.sh first)"
    skip=$((skip + 1))
else
cp "$log" "$T/dup/$(basename "$log")"
python3 - "$T/dup/$(basename "$log")" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1])
lines = p.read_text(errors="replace").splitlines(True)
first = next(l for l in lines if "error:" in l)
p.write_text("".join(lines + [first]))
PY
expect_red dup 'duplicate diagnostics check: FAIL' python3 "$TOOLS/check-duplicate-diagnostics.py" "$T/dup"
fi

# 21a. the annotation gate reads the second transcript too: removing an error from an
# iterator-reject log must fail even with the main transcript intact. The case file must still
# exist, or NOFILE would fire for the rename instead of for the missing diagnostic.
prepare annot_side
side_log=""
main_log_dir="$PROJ_ROOT/work/log/run-reject"
for candidate in "$PROJ_ROOT"/work/log/run-iterator-reject/t_*.c.log; do
    [ -f "$candidate" ] || continue
    case_name="$(basename "$candidate" .c.log)"
    [ -f "$PROJ_ROOT/tests-probe/iterator-reject/${case_name#t_}.zig" ] || continue
    side_log="$candidate"
    break
done
if [ ! -d "$main_log_dir" ] || [ -z "$side_log" ]; then
    echo "SWEEP SKIP annot_side: need both reject transcripts with a live iterator case"
    skip=$((skip + 1))
else
cp "$side_log" "$T/annot_side/$(basename "$side_log")"
python3 - "$T/annot_side/$(basename "$side_log")" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1])
lines = p.read_text(errors="replace").splitlines(True)
kept = [l for l in lines if "error:" not in l]
assert len(kept) != len(lines), "no error line in the chosen side log"
p.write_text("".join(kept))
PY
expect_red annot_side 'FAIL' python3 "$TOOLS/check-reject-annotations.py" "$main_log_dir" "$T/annot_side"
fi

# 21b. the duplicate gate reads the same second transcript: a repeated error there must fail.
prepare dup_side
side_log=""
for candidate in "$PROJ_ROOT"/work/log/run-iterator-reject/t_*.c.log; do
    [ -f "$candidate" ] || continue
    case_name="$(basename "$candidate" .c.log)"
    [ -f "$PROJ_ROOT/tests-probe/iterator-reject/${case_name#t_}.zig" ] || continue
    side_log="$candidate"
    break
done
if [ ! -d "$main_log_dir" ] || [ -z "$side_log" ]; then
    echo "SWEEP SKIP dup_side: need both reject transcripts with a live iterator case"
    skip=$((skip + 1))
else
cp "$side_log" "$T/dup_side/$(basename "$side_log")"
python3 - "$T/dup_side/$(basename "$side_log")" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1])
lines = p.read_text(errors="replace").splitlines(True)
first = next(l for l in lines if "error:" in l)
p.write_text("".join(lines + [first]))
PY
expect_red dup_side 'duplicate diagnostics check: FAIL' python3 "$TOOLS/check-duplicate-diagnostics.py" "$main_log_dir" "$T/dup_side"
fi

# 22. a run pointer that names another suite's newest run. The pointer is created next to the run it
# names, so this shape only appears when something retargets a shared name by hand or by a second
# writer -- and it reads as a green number for the wrong evidence.
prepare hyg-link
mkdir -p "$T/hyg-link/log/run-tests-0101-000000" "$T/hyg-link/tmp" "$T/hyg-link/cache"
echo "PASS x" >"$T/hyg-link/log/run-tests-0101-000000/matrix.log"
ln -sfn run-tests-0101-000000 "$T/hyg-link/log/run-reject"
expect_red hyg-link 'not a run of this suite' bash "$TOOLS/check-work-tree-hygiene.sh" "$T/hyg-link"

# 23. bytecode in the tool tree: what appears when an entry point runs Python without lib/dir.sh,
# whose export is the only thing that stops the interpreter caching next to the sources. The fixture
# is one library's cache, the shape a real leak takes.
prepare hyg-pyc
mkdir -p "$T/hyg-pyc/log" "$T/hyg-pyc/tmp" "$T/hyg-pyc/cache" "$T/hyg-pyc/tools/lib/__pycache__"
echo "x" >"$T/hyg-pyc/tools/lib/__pycache__/repo.cpython-312.pyc"
expect_red hyg-pyc 'bytecode in the source tree' bash "$TOOLS/check-work-tree-hygiene.sh" "$T/hyg-pyc"

# 24. failure origins: a failure helper with its origin record removed. The returned cause still
# names the family, but the debug transcript no longer has the stable key a reader follows, which is
# the drift this gate exists for.
clone_lowering failure_origins
python3 - "$T/failure_origins/z_lowering/FailureChannel.zig" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); t = p.read_text()
# The whole helper body, not just its log line: several helpers write `failure: {s}`, so an anchor
# without the return would stop matching as soon as one more helper is added.
old = 'log.debug("failure: {s}", .{origin});\n    return .{ .internal = .{ .decode = .{ .air = origin } } };\n'
assert t.count(old) == 1
p.write_text(t.replace(old, 'log.debug("walk-origin: {s}", .{origin});\n    return .{ .internal = .{ .decode = .{ .air = origin } } };\n', 1))
PY
expect_red failure_origins 'does not write a failure record' python3 "$TOOLS/check-failure-origins.py" --file "$T/failure_origins/z_lowering.zig"

# 25. log schema: an event the vocabulary does not know. The line still has `key=value` fields, so
# only the event allowlist separates it from a valid record; a reader following `grep '^event:'`
# would find nothing. The copy also proves the gate reads the file it is handed.
clone_lowering log_schema
python3 - "$T/log_schema/z_lowering/TaskDrive.zig" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); t = p.read_text()
old = 'log.debug("drive-expansion-failures: failed_expansions={d}", .{failed_expansions.count()});'
assert t.count(old) == 1
p.write_text(t.replace(old, 'log.debug("drive expansion failures: failed_expansions={d}", .{failed_expansions.count()});', 1))
PY
expect_red log_schema 'unknown log event' python3 "$TOOLS/check-log-schema.py" --file "$T/log_schema/z_lowering.zig"

# 25b. log schema helper format: a call-site key the helper's own body does not spell. The `fmt`
# argument lives at the call site, so a gate that only reads `log.debug` literals never sees it.
clone_lowering log_schema_fmt
python3 - "$T/log_schema_fmt/z_lowering/AirChecks.zig" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); t = p.read_text()
old = '"payload_offset={d} body_len={d} air_len={d}"'
assert t.count(old) == 1
p.write_text(t.replace(old, '"payload_offset={d} body_len_extra={d} air_len={d}"', 1))
PY
expect_red log_schema_fmt 'unknown helper field key' python3 "$TOOLS/check-log-schema.py" --file "$T/log_schema_fmt/z_lowering.zig"

# 25c. log schema doc table: an event row the reader-facing section no longer names. The section is
# the half of the contract a reader follows; an event only the code knows is a line nobody can find.
prepare log_schema_doc
cp "$PROJ_ROOT/docs/failure-handling.md" "$T/log_schema_doc/failure-handling.md"
python3 - "$T/log_schema_doc/failure-handling.md" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); t = p.read_text()
old = '`z-inst-counts: func='
assert t.count(old) == 1
p.write_text(t.replace(old, '`z-inst-countz: func=', 1))
PY
expect_red log_schema_doc 'in EVENTS but not documented' python3 "$TOOLS/check-log-schema.py" --doc "$T/log_schema_doc/failure-handling.md"

# 25d. log schema promotion vocabulary: a reason the file-owned enum does not know. A member the
# counts never print is a dead rule in the schema, so adding one to `AllocStorage.zig` must make the
# gate report the drift instead of trusting the closed vocabulary.
clone_lowering log_schema_promotion
python3 - "$T/log_schema_promotion/z_lowering/AllocStorage.zig" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); t = p.read_text()
start = t.index('const PromotionReason = enum {')
end = t.index('\n};', start)
old = '    crosses_suspend,\n'
assert t.count(old, start, end) == 1
at = t.rindex(old, start, end)
t = t[:at] + old + '    sweep_extra,\n' + t[at + len(old):]
p.write_text(t)
PY
expect_red log_schema_promotion 'promotion reason .sweep_extra. is declared' python3 "$TOOLS/check-log-schema.py" \
    --file "$T/log_schema_promotion/z_lowering.zig"

# 25e. log schema operand location: the scanner's location field must stay in the closed
# vocabulary. A renamed field still has `key=value` syntax, so only the allowlist catches it.
clone_lowering log_schema_operand_kind
python3 - "$T/log_schema_operand_kind/z_lowering/Operands.zig" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); t = p.read_text()
old = 'payload_kind={s} payload_offset={d}'
assert t.count(old) == 1
p.write_text(t.replace(old, 'payload_region={s} payload_offset={d}', 1))
PY
expect_red log_schema_operand_kind 'unknown field key' python3 "$TOOLS/check-log-schema.py" \
    --file "$T/log_schema_operand_kind/z_lowering.zig"

# 26. guard coverage pins: an allowlist entry whose pin names a case that is not there. The entry
# still silences its guard, so only the pin check separates a live justification from a memory of
# one; a reader who trusts the allowlist would read a coverage hole as covered.
prepare guard_pins
cp "$TOOLS/guard-coverage-allowlist.txt" "$T/guard_pins/allowlist.txt"
python3 - "$T/guard_pins/allowlist.txt" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1])
old = "pin: tests-reject/rej-spawn-not-zfn.zig"
assert old in p.read_text(), "the allowlist lost its zfn-callee pin"
p.write_text(p.read_text().replace(old, "pin: tests-reject/rej-spawn-absent.zig"))
PY
expect_red guard_pins 'allowlist pin: FAIL' python3 "$TOOLS/check-guard-coverage.py" --allowlist "$T/guard_pins/allowlist.txt"


# 26b. guard coverage inventory: a message joined from several literal tokens. The pass writes long
# refusals as `"head " ++ "tail"`, so the inventory must compare the text the compiler renders. If it
# kept only the first token, the message would arrive truncated -- and because the prefix rule lets a
# short annotation claim coverage, a truncated message can look covered while nothing pins the rest.
# Observed through `-v`, which prints the inventory: the whole rendered sentence has to be there, and
# a truncated head must not be.
concat_out="$T/guard_concat.out"
if python3 "$TOOLS/check-guard-coverage.py" -v >"$concat_out" 2>&1; then
    if grep -q 'the allocation size in a u32 (maximum {d})' "$concat_out"; then
        echo "SWEEP PASS guard_concat: the ++-joined spawn refusal is read as one message"
        pass=$((pass + 1))
    else
        echo "SWEEP FAIL guard_concat: the concatenated message is missing from the inventory"
        fail=$((fail + 1))
    fi
else
    echo "SWEEP FAIL guard_concat: the gate is red on the real tree"
    head -4 "$concat_out" | sed 's/^/    /'
    fail=$((fail + 1))
fi

# 26b2. guard coverage forwarder discovery: a wrapper that passes its own message parameter to a
# message helper, with no call site yet. The inventory follows the shape rather than a hand list, so
# the wrapper is found the moment it exists -- before it has any messages to lose. A hand list would
# only notice once someone wrote a guard through it, and then by the guard count dropping.
prepare guard_forwarder
cp "$PROJ_ROOT/lib/std/zig/AstGen.zig" "$T/guard_forwarder/AstGen.zig"
python3 - "$T/guard_forwarder/AstGen.zig" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1])
t = p.read_text()
anchor = 'fn noteZYield(astgen: *AstGen, node: Ast.Node.Index) InnerError!void {'
assert t.count(anchor) == 1, "the AstGen z-dialect block moved"
wrapper = (
    'fn sweepScopeOrFail(astgen: *AstGen, node: Ast.Node.Index, comptime msg: []const u8) InnerError!*ZFnScope {\n'
    '    const top = astgen.zFnScopeTop() orelse return astgen.failNode(node, msg, .{});\n'
    '    return top;\n'
    '}\n\n'
)
p.write_text(t.replace(anchor, wrapper + anchor, 1))
PY
if python3 - "$T/guard_forwarder/AstGen.zig" <<'PY'
import sys
# The derivation runs on this tree's sources, so observe it directly: the shape must be recognized.
sys.path.insert(0, "work/tools/gates")
import importlib.util
spec = importlib.util.spec_from_file_location("gc", "work/tools/gates/check-guard-coverage.py")
gc = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gc)
record = gc.load_files([sys.argv[1]])[sys.argv[1]]
source = gc.SourceText(sys.argv[1], record)
found = gc.forwarding_helpers(sys.argv[1], record, source)
sys.exit(0 if "sweepScopeOrFail" in found else 1)
PY
then
    echo "SWEEP PASS guard_forwarder: the unregistered wrapper is derived from its shape"
    pass=$((pass + 1))
else
    echo "SWEEP FAIL guard_forwarder: a message-forwarding wrapper went undiscovered"
    fail=$((fail + 1))
fi

# 26b3. guard coverage forwarder discovery, transitively: the outer wrapper hands its message to
# `failIfComptime`, which is itself a discovered wrapper. The outer wrapper is inserted before
# `failIfComptime`'s body, so a one-pass derivation reads its call before the middle hop is known
# and drops it; the iteration is what keeps the outer call sites in the inventory.
prepare guard_forwarder_chain
cp "$PROJ_ROOT/src/Sema.zig" "$T/guard_forwarder_chain/Sema.zig"
python3 - "$T/guard_forwarder_chain/Sema.zig" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1])
t = p.read_text()
anchor = 'pub fn errMsg('
assert t.count(anchor) == 1, "the Sema errMsg helper moved"
wrapper = (
    'fn sweepHopOne(sema: *Sema, block: *Block, src: LazySrcLoc, comptime msg: []const u8) CompileError!void {\n'
    '    return sema.failIfComptime(block, src, msg);\n'
    '}\n\n'
)
p.write_text(t.replace(anchor, wrapper + anchor, 1))
PY
if python3 - "$T/guard_forwarder_chain/Sema.zig" <<'PY'
import sys
# Both the middle hop and the wrapper above it must be discovered. `failIfComptime` is found from
# its own body, which sits after this wrapper in the file, so one pass stops at the middle hop.
sys.path.insert(0, "work/tools/gates")
import importlib.util
spec = importlib.util.spec_from_file_location("gc", "work/tools/gates/check-guard-coverage.py")
gc = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gc)
record = gc.load_files([sys.argv[1]])[sys.argv[1]]
source = gc.SourceText(sys.argv[1], record)
found = gc.forwarding_helpers(sys.argv[1], record, source)
sys.exit(0 if {"failIfComptime", "sweepHopOne"} <= found else 1)
PY
then
    echo "SWEEP PASS guard_forwarder_chain: a wrapper above a discovered hop is derived"
    pass=$((pass + 1))
else
    echo "SWEEP FAIL guard_forwarder_chain: a transitive message hop went undiscovered"
    fail=$((fail + 1))
fi

# 26b4. guard coverage inventory of `errMsg`: the builder a note-carrying guard uses before
# `failWithOwnedErrorMsg`. A literal there is a guard even though no `fail*` call names it, so an
# inventory that read only the `fail*` family would drop it.
prepare guard_errmsg
cp "$PROJ_ROOT/src/Sema.zig" "$T/guard_errmsg/Sema.zig"
python3 - "$T/guard_errmsg/Sema.zig" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1])
t = p.read_text()
anchor = 'pub fn errMsg('
assert t.count(anchor) == 1, "the Sema errMsg helper moved"
guard = (
    'fn sweepErrMsgGuard(sema: *Sema, src: LazySrcLoc) Allocator.Error!*Zcu.ErrorMsg {\n'
    '    return sema.errMsg(src, "zfn sweep guard", .{});\n'
    '}\n\n'
)
p.write_text(t.replace(anchor, guard + anchor, 1))
PY
if python3 - "$T/guard_errmsg/Sema.zig" <<'PY'
import sys
# The guard is built by `errMsg` and never passed to a `fail*` call in this copy: the inventory has
# to read the builder, not only the `fail*` family.
sys.path.insert(0, "work/tools/gates")
import importlib.util
spec = importlib.util.spec_from_file_location("gc", "work/tools/gates/check-guard-coverage.py")
gc = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gc)
record = gc.load_files([sys.argv[1]])[sys.argv[1]]
source = gc.SourceText(sys.argv[1], record)
inventory, _ = gc.guard_inventory({sys.argv[1]: record}, {sys.argv[1]: source})
sys.exit(0 if any(message == "zfn sweep guard" for _, message in inventory) else 1)
PY
then
    echo "SWEEP PASS guard_errmsg: a message built by errMsg enters the inventory"
    pass=$((pass + 1))
else
    echo "SWEEP FAIL guard_errmsg: an errMsg-built guard went undiscovered"
    fail=$((fail + 1))
fi

# 26c. guard coverage stale allowlist: an entry whose guard no source produces any more. Counting
# the file's entries would report it as a silenced gap the inventory never asked about, so the entry
# has to be reported by itself -- otherwise a decision record outlives the check it was written for.
prepare guard_stale
cp "$TOOLS/guard-coverage-allowlist.txt" "$T/guard_stale/allowlist.txt"
printf 'a guard message no source produces any more # stale on purpose\n' >>"$T/guard_stale/allowlist.txt"
expect_red guard_stale 'allowlist stale: FAIL' python3 "$TOOLS/check-guard-coverage.py" --allowlist "$T/guard_stale/allowlist.txt"

# 33. source-ast bridge version guard: a stock compiler. The bridge reads `keyword_zfn`, which a
# stock 0.15.2 tokenizer does not have, so it would fail to compile -- but that error names an enum
# field rather than the binary that was picked, and a reader who passed ZIG_CO_ZIG would not learn
# what to change. The guard has to refuse first, by name.
prepare source_ast_stock
cat > "$T/source_ast_stock/zig" <<'SH'
#!/bin/sh
echo "0.15.2"
SH
chmod +x "$T/source_ast_stock/zig"
expect_red source_ast_stock "requires this fork's compiler" \
    env ZIG_CO_ZIG="$T/source_ast_stock/zig" "$TOOLS/../source-ast/run.sh" version

# 33b. The guard must not reject the fork's own string, whose fingerprint changes every build.
prepare source_ast_fork
cat > "$T/source_ast_fork/zig" <<'SH'
#!/bin/sh
echo "0.15.2+ztask.deadbeef"
SH
chmod +x "$T/source_ast_fork/zig"
if env ZIG_CO_ZIG="$T/source_ast_fork/zig" "$TOOLS/../source-ast/run.sh" version >"$T/source_ast_fork.out" 2>&1; then
    echo "SWEEP PASS source_ast_fork: the fork's version string passes the guard"
    pass=$((pass + 1))
else
    echo "SWEEP FAIL source_ast_fork: the guard rejected the fork's own version string"
    head -4 "$T/source_ast_fork.out" | sed 's/^/    /'
    fail=$((fail + 1))
fi

# 34. suspension-graph arms: an edge arm the derived control-flow sets do not name. `.slice` is an
# ordinary value instruction upstream answers with `analyzeOperands`, so an arm for it means the
# graph decided a tag branches without saying which edge rule it follows. The sentence has to name
# the tag: the failure is one arm among sixteen, not "the table is wrong".
clone_lowering graph_arm_extra
python3 - "$T/graph_arm_extra/z_lowering/SuspensionGraph.zig" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); t = p.read_text()
old = "            .ret, .ret_safe, .ret_load, .trap, .unreach => {},"
assert t.count(old) == 1
p.write_text(t.replace(old, "            .ret, .ret_safe, .ret_load, .trap, .unreach, .slice => {},", 1))
PY
expect_red graph_arm_extra 'edge arms for tags no derived set classifies: slice' \
    python3 "$TOOLS/check-suspension-graph-arms.py" --file "$T/graph_arm_extra/z_lowering.zig"

# 34b. suspension-graph arms: a control-flow tag the graph does not answer. Dropping the terminator
# pair keeps the switch total -- `else` still falls through -- so nothing but the derived set can tell
# that a terminator now claims a successor.
clone_lowering graph_arm_missing
python3 - "$T/graph_arm_missing/z_lowering/SuspensionGraph.zig" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); t = p.read_text()
old = "            .ret, .ret_safe, .ret_load, .trap, .unreach => {},"
assert t.count(old) == 1
p.write_text(t.replace(old, "            .ret, .ret_safe, .ret_load => {},", 1))
PY
expect_red graph_arm_missing 'control-flow tags with no edge arm: trap, unreach' \
    python3 "$TOOLS/check-suspension-graph-arms.py" --file "$T/graph_arm_missing/z_lowering.zig"

# 34c. suspension-graph arms: a tag answered by two `analyzeInst` arms. Zig rejects overlapping
# switch labels, but the gate reads the parse tree, so the second label is visible before anything
# compiles: the tag would get two edge rules and one of them would be dropped in silence.
prepare graph_arm_dup
cp "$PROJ_ROOT/src/Air/Liveness.zig" "$T/graph_arm_dup/Liveness.zig"
python3 - "$T/graph_arm_dup/Liveness.zig" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); t = p.read_text()
old = "        .br => return analyzeInstBr(a, pass, data, inst),"
assert t.count(old) == 1
p.write_text(t.replace(old, "        .br, .breakpoint => return analyzeInstBr(a, pass, data, inst),", 1))
PY
expect_red graph_arm_dup 'answered twice: breakpoint' \
    python3 "$TOOLS/check-suspension-graph-arms.py" --liveness "$T/graph_arm_dup/Liveness.zig"

# 34d. suspension-graph arms: an `analyzeInst` helper the gate cannot classify. A new control-flow
# family reaches Liveness through a new helper; ignoring it would leave the family unclassified while
# the gate stayed green on the families it already knew.
prepare graph_arm_helper
cp "$PROJ_ROOT/src/Air/Liveness.zig" "$T/graph_arm_helper/Liveness.zig"
python3 - "$T/graph_arm_helper/Liveness.zig" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); t = p.read_text()
old = "            const extra = a.air.extraData(Air.Bin, pl_op.payload).data;\n            return analyzeOperands(a, pass, data, inst, .{ pl_op.operand, extra.lhs, extra.rhs });\n        },\n        .shuffle_one => {"
assert t.count(old) == 1
new = old.replace("analyzeOperands(a, pass, data, inst, .{ pl_op.operand, extra.lhs, extra.rhs })",
                  "analyzeInstFence(a, pass, data, inst)")
p.write_text(t.replace(old, new, 1))
PY
expect_red graph_arm_helper 'cannot classify: analyzeInstFence' \
    python3 "$TOOLS/check-suspension-graph-arms.py" --liveness "$T/graph_arm_helper/Liveness.zig"

# 34e. suspension-graph arms: `TagSets.body_container` drifting from upstream's container arms. The table
# is the emitter's own list; a container only it knows drops a body from the graph, and a container
# only Liveness knows is laid down as if it had no body.
clone_lowering graph_arm_table
python3 - "$T/graph_arm_table/z_lowering/TagSets.zig" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); t = p.read_text()
old = "    .loop_switch_br, .dbg_inline_block,"
assert t.count(old) == 1
p.write_text(t.replace(old, "    .loop_switch_br,", 1))
PY
expect_red graph_arm_table 'TagSets.body_container and upstream' \
    python3 "$TOOLS/check-suspension-graph-arms.py" --file "$T/graph_arm_table/z_lowering.zig"

# 35. role coverage: a classified tag removed from `useRole`. The walker still covers it, and the
# fallthrough answers `.escape` -- a silent promotion of every local whose address reaches the tag,
# which no case's verdict can see. The report has to name the tag and the allowlist it belongs in.
clone_lowering role_missing
python3 - "$T/role_missing/z_lowering/AllocStorage.zig" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); t = p.read_text()
old = "        .is_null_ptr, .is_non_null_ptr, .is_err_ptr, .is_non_err_ptr => .access,"
assert t.count(old) == 1
p.write_text(t.replace(old, "        .is_non_null_ptr, .is_err_ptr, .is_non_err_ptr => .access,", 1))
PY
expect_red role_missing 'no role and no allowlist line: is_null_ptr' \
    python3 "$TOOLS/check-role-coverage.py" --file "$T/role_missing/z_lowering.zig"

# 35b. role coverage: an allowlist line whose gap closed. The tag is classified again, so the line
# reads as a live decision that no longer decides anything -- the ratchet only shrinks.
prepare role_stale
cp "$TOOLS/role-coverage-allowlist.txt" "$T/role_stale/allowlist.txt"
printf 'is_null_ptr # value\n' >>"$T/role_stale/allowlist.txt"
expect_red role_stale 'allowlisted tags with no remaining gap: is_null_ptr' \
    python3 "$TOOLS/check-role-coverage.py" --allowlist "$T/role_stale/allowlist.txt"

# 35c. role coverage: a line with a reason outside the vocabulary. The vocabulary is what keeps an
# entry from becoming a shrug, so an unknown word is an error rather than an inert comment.
prepare role_reason
cp "$TOOLS/role-coverage-allowlist.txt" "$T/role_reason/allowlist.txt"
printf 'add # shrug\n' >>"$T/role_reason/allowlist.txt"
expect_red role_reason "not one of" \
    python3 "$TOOLS/check-role-coverage.py" --allowlist "$T/role_reason/allowlist.txt"

# Import boundaries: a fork-owned facade's internal file imported from outside. The boundary is
# derived from the baseline, so a new `foo.zig + foo/` pair is enough; the red must name the import.
prepare import_boundaries
mkdir -p "$T/import_boundaries/src/foo"
cat >"$T/import_boundaries/src/foo.zig" <<'EOF'
pub const internal = @import("foo/internal.zig");
EOF
cat >"$T/import_boundaries/src/foo/internal.zig" <<'EOF'
pub const value = 1;
EOF
cat >"$T/import_boundaries/src/external.zig" <<'EOF'
const internal = @import("foo/internal.zig");
EOF
expect_red import_boundaries 'external import of internal module' \
    python3 "$TOOLS/check-import-boundaries.py" --root "$T/import_boundaries" \
    --baseline "$PROJ_ROOT/.git-upstream"

# Import boundaries green side: the outside file imports the facade and the facade reaches its
# internal file. Without this, a gate that simply refuses every `@import` would pass the red case.
prepare import_boundaries_ok
mkdir -p "$T/import_boundaries_ok/src/foo"
cat >"$T/import_boundaries_ok/src/foo.zig" <<'EOF'
pub const internal = @import("foo/internal.zig");
EOF
cat >"$T/import_boundaries_ok/src/foo/internal.zig" <<'EOF'
pub const value = 1;
EOF
cat >"$T/import_boundaries_ok/src/external.zig" <<'EOF'
const facade = @import("foo.zig");
EOF
expect_green import_boundaries_ok python3 "$TOOLS/check-import-boundaries.py" \
    --root "$T/import_boundaries_ok" --baseline "$PROJ_ROOT/.git-upstream"

# Export surface: a `pub` function its own file never shares. The tree is synthetic -- one facade,
# one internal file, one importer -- so the red names the surplus, and the green side proves the
# gate is not just refusing every declaration (the facade selects `named`, so it stays public).
prepare pub_visibility
mkdir -p "$T/pub_visibility/src/foo"
cat >"$T/pub_visibility/src/foo.zig" <<'EOF'
pub const named = @import("foo/internal.zig").named;
EOF
cat >"$T/pub_visibility/src/foo/internal.zig" <<'EOF'
pub fn named() void {}
pub fn silent() void {}
EOF
expect_red pub_visibility 'is named by no other file' python3 "$TOOLS/check-pub-visibility.py" \
    --facade "$T/pub_visibility/src/foo.zig" --refs "$T/pub_visibility/src"

prepare pub_visibility_ok
mkdir -p "$T/pub_visibility_ok/src/foo"
cat >"$T/pub_visibility_ok/src/foo.zig" <<'EOF'
pub const named = @import("foo/internal.zig").named;
EOF
cat >"$T/pub_visibility_ok/src/foo/internal.zig" <<'EOF'
const internal = @This();

pub fn named(self: internal) void {}
EOF
cat >"$T/pub_visibility_ok/src/external.zig" <<'EOF'
const named = @import("foo.zig").named;
EOF
expect_green pub_visibility_ok python3 "$TOOLS/check-pub-visibility.py" \
    --facade "$T/pub_visibility_ok/src/foo.zig" --refs "$T/pub_visibility_ok/src"

# The file-root alias: the source index has no record for `@This()`, so the gate reads the shape as
# text. A published alias adds a second name for the type an importer already imports; the private
# form is the green side above.
prepare pub_visibility_alias
mkdir -p "$T/pub_visibility_alias/src/foo"
cat >"$T/pub_visibility_alias/src/foo.zig" <<'EOF'
pub const named = @import("foo/internal.zig").named;
EOF
cat >"$T/pub_visibility_alias/src/foo/internal.zig" <<'EOF'
pub const internal = @This();

pub fn named(self: internal) void {}
EOF
expect_red pub_visibility_alias 'file-root alias .internal. is pub' \
    python3 "$TOOLS/check-pub-visibility.py" --facade "$T/pub_visibility_alias/src/foo.zig" \
    --refs "$T/pub_visibility_alias/src"

# A file-root `pub const` is a declaration of the module too. The split moved data tables there
# (`TagSets`, `FrameLayout`), so the audit reads the root declaration span, not only the function
# and container facts; a table no other file names is the same surplus as an unused helper.
prepare pub_visibility_const
mkdir -p "$T/pub_visibility_const/src/foo"
cat >"$T/pub_visibility_const/src/foo.zig" <<'EOF'
pub const named = @import("foo/internal.zig").named;
EOF
cat >"$T/pub_visibility_const/src/foo/internal.zig" <<'EOF'
pub const surplus = 1;

pub fn named() void {}
EOF
expect_red pub_visibility_const 'pub const .surplus. is named by no other file' \
    python3 "$TOOLS/check-pub-visibility.py" --facade "$T/pub_visibility_const/src/foo.zig" \
    --refs "$T/pub_visibility_const/src"

# A qualified reference names the declaration its receiver points at, not every declaration with
# the same member name. `internal.Placement` is a use of internal.zig's Placement; the same-named
# `counts.Placement` has no caller and must be red even though the bare name appears in the tree.
# The probe sits in a return type so the receiver span carries the function header, the shape that
# made the old name-only audit keep both declarations alive.
prepare pub_visibility_receiver
mkdir -p "$T/pub_visibility_receiver/src/foo"
cat >"$T/pub_visibility_receiver/src/foo.zig" <<'EOF'
pub const internal = @import("foo/internal.zig");
pub const counts = @import("foo/counts.zig");
EOF
cat >"$T/pub_visibility_receiver/src/external.zig" <<'EOF'
const facade = @import("foo.zig");

const internal = facade.internal;
const counts = facade.counts;
EOF
cat >"$T/pub_visibility_receiver/src/foo/internal.zig" <<'EOF'
const internal = @This();

pub const Placement = enum { direct };
EOF
cat >"$T/pub_visibility_receiver/src/foo/counts.zig" <<'EOF'
pub const Placement = enum { direct };
EOF
cat >"$T/pub_visibility_receiver/src/foo/user.zig" <<'EOF'
const internal = @import("./internal.zig");

fn probe() internal.Placement {
    return .direct;
}
EOF
expect_red pub_visibility_receiver 'counts.zig:[0-9]+: pub container .Placement. is named by no other file' \
    python3 "$TOOLS/check-pub-visibility.py" --facade "$T/pub_visibility_receiver/src/foo.zig" \
    --refs "$T/pub_visibility_receiver/src"

# The green side: an importer that actually selects counts.Placement must keep it public. Without
# this, a resolver that treats every qualified member as "not this declaration" would pass the red
# case above while deleting live declarations.
prepare pub_visibility_receiver_ok
cp -R "$T/pub_visibility_receiver/." "$T/pub_visibility_receiver_ok/"
cat >"$T/pub_visibility_receiver_ok/src/foo/counts_user.zig" <<'EOF'
const counts = @import("./counts.zig");

fn probeCounts() counts.Placement {
    return .direct;
}

fn probeDirect() @import("./counts.zig").Placement {
    return .direct;
}
EOF
expect_green pub_visibility_receiver_ok python3 "$TOOLS/check-pub-visibility.py" \
    --facade "$T/pub_visibility_receiver_ok/src/foo.zig" --refs "$T/pub_visibility_receiver_ok/src"

# The same distinction for root functions: `internal.callResult()` keeps internal.zig's function,
# while surplus.zig's same-named function has no caller. The call fact's bare name must not keep it.
prepare pub_visibility_receiver_fn
mkdir -p "$T/pub_visibility_receiver_fn/src/foo"
cat >"$T/pub_visibility_receiver_fn/src/foo.zig" <<'EOF'
pub const internal = @import("foo/internal.zig");
pub const surplus = @import("foo/surplus.zig");
EOF
cat >"$T/pub_visibility_receiver_fn/src/external.zig" <<'EOF'
const facade = @import("foo.zig");

const internal = facade.internal;
const surplus = facade.surplus;
EOF
cat >"$T/pub_visibility_receiver_fn/src/foo/internal.zig" <<'EOF'
pub fn callResult() void {}
EOF
cat >"$T/pub_visibility_receiver_fn/src/foo/surplus.zig" <<'EOF'
pub fn callResult() void {}
EOF
cat >"$T/pub_visibility_receiver_fn/src/foo/user.zig" <<'EOF'
const internal = @import("./internal.zig");

fn probe() void {
    internal.callResult();
}
EOF
expect_red pub_visibility_receiver_fn 'surplus.zig:[0-9]+: pub fn .callResult. is named by no other file' \
    python3 "$TOOLS/check-pub-visibility.py" --facade "$T/pub_visibility_receiver_fn/src/foo.zig" \
    --refs "$T/pub_visibility_receiver_fn/src"

# A public container is both a container fact and a root `const` fact. They share one `pub` token,
# so the audit must produce one row and --apply must remove one token; the re-audit is the proof
# that the rewrite did not leave a duplicate candidate behind.
prepare pub_visibility_container
mkdir -p "$T/pub_visibility_container/src/foo"
cat >"$T/pub_visibility_container/src/foo.zig" <<'EOF'
pub const internal = @import("foo/internal.zig");
EOF
cat >"$T/pub_visibility_container/src/external.zig" <<'EOF'
const facade = @import("foo.zig");

const internal = facade.internal;
EOF
cat >"$T/pub_visibility_container/src/foo/internal.zig" <<'EOF'
pub const surplus = struct {
    value: u8,
};
EOF
expect_red pub_visibility_container 'pub container .surplus. is named by no other file' \
    python3 "$TOOLS/check-pub-visibility.py" --facade "$T/pub_visibility_container/src/foo.zig" \
    --refs "$T/pub_visibility_container/src"
expect_green pub_visibility_container_apply python3 "$TOOLS/../audit-pub-visibility.py" \
    --facade "$T/pub_visibility_container/src/foo.zig" --refs "$T/pub_visibility_container/src" \
    --apply
expect_green pub_visibility_container_clean python3 "$TOOLS/check-pub-visibility.py" \
    --facade "$T/pub_visibility_container/src/foo.zig" --refs "$T/pub_visibility_container/src"

# A nested declaration whose owner never leaves the file is surplus even when its bare name is
# common elsewhere. The green side exposes the same container through a root alias, so the bare
# name becomes evidence again.
prepare pub_visibility_nested
mkdir -p "$T/pub_visibility_nested/src/foo"
cat >"$T/pub_visibility_nested/src/foo.zig" <<'EOF'
pub const named = @import("foo/internal.zig").named;
EOF
cat >"$T/pub_visibility_nested/src/foo/internal.zig" <<'EOF'
const Hidden = struct {
    pub fn add() void {}
};

pub fn named() void {
    Hidden.add();
}
EOF
cat >"$T/pub_visibility_nested/src/external.zig" <<'EOF'
const Other = struct {
    pub fn add() void {}
};

fn probe() void {
    var other: Other = .{};
    other.add();
}
EOF
expect_red pub_visibility_nested 'internal.zig:[0-9]+: pub fn .add. is named by no other file' \
    python3 "$TOOLS/check-pub-visibility.py" --facade "$T/pub_visibility_nested/src/foo.zig" \
    --refs "$T/pub_visibility_nested/src"

prepare pub_visibility_nested_ok
cp -R "$T/pub_visibility_nested/." "$T/pub_visibility_nested_ok/"
cat >"$T/pub_visibility_nested_ok/src/foo/internal.zig" <<'EOF'
const Hidden = struct {
    pub fn add(self: *Hidden) void {
        _ = self;
    }
};

pub const Exposed = Hidden;

pub fn named() void {
    var hidden: Hidden = .{};
    hidden.add();
}
EOF
cat >"$T/pub_visibility_nested_ok/src/foo.zig" <<'EOF'
pub const named = @import("foo/internal.zig").named;
pub const Exposed = @import("foo/internal.zig").Exposed;
EOF
cat >"$T/pub_visibility_nested_ok/src/external.zig" <<'EOF'
const facade = @import("foo.zig");

fn probe() void {
    _ = facade.named;
    const exposed = facade.Exposed;
    exposed.add();
}
EOF
expect_green pub_visibility_nested_ok python3 "$TOOLS/check-pub-visibility.py" \
    --facade "$T/pub_visibility_nested_ok/src/foo.zig" --refs "$T/pub_visibility_nested_ok/src"

# A nested `const` is selected through its container, so a same-named constant in another file is
# not evidence. The green side exposes the container and selects the member through the facade.
prepare pub_visibility_nested_const
mkdir -p "$T/pub_visibility_nested_const/src/foo"
cat >"$T/pub_visibility_nested_const/src/foo.zig" <<'EOF'
pub const named = @import("foo/internal.zig").named;
EOF
cat >"$T/pub_visibility_nested_const/src/foo/internal.zig" <<'EOF'
const Hidden = struct {
    pub const entries = [_]u8{1};
};

pub fn named() void {}
EOF
cat >"$T/pub_visibility_nested_const/src/external.zig" <<'EOF'
const Other = struct {
    const entries = [_]u8{2};
};

fn probe() void {
    _ = Other.entries;
}
EOF
expect_red pub_visibility_nested_const 'internal.zig:[0-9]+: pub const .entries. is named by no other file' \
    python3 "$TOOLS/check-pub-visibility.py" --facade "$T/pub_visibility_nested_const/src/foo.zig" \
    --refs "$T/pub_visibility_nested_const/src"

prepare pub_visibility_nested_const_ok
cp -R "$T/pub_visibility_nested_const/." "$T/pub_visibility_nested_const_ok/"
cat >"$T/pub_visibility_nested_const_ok/src/foo/internal.zig" <<'EOF'
pub const Hidden = struct {
    pub const entries = [_]u8{1};
};

pub fn named() void {}
EOF
cat >"$T/pub_visibility_nested_const_ok/src/foo.zig" <<'EOF'
pub const named = @import("foo/internal.zig").named;
pub const Exposed = @import("foo/internal.zig").Hidden;
EOF
cat >"$T/pub_visibility_nested_const_ok/src/external.zig" <<'EOF'
const facade = @import("foo.zig");

fn probe() void {
    _ = facade.named;
    _ = facade.Exposed.entries;
}
EOF
expect_green pub_visibility_nested_const_ok python3 "$TOOLS/check-pub-visibility.py" \
    --facade "$T/pub_visibility_nested_const_ok/src/foo.zig" \
    --refs "$T/pub_visibility_nested_const_ok/src"

# A method's own header names its owner, but that cannot expose the container: no importer can call
# the method before it can name the container. The green side exports the container through the
# facade and calls the method on a local.
prepare pub_visibility_nested_method_exposure
mkdir -p "$T/pub_visibility_nested_method_exposure/src/foo"
cat >"$T/pub_visibility_nested_method_exposure/src/foo.zig" <<'EOF'
pub const named = @import("foo/internal.zig").named;
EOF
cat >"$T/pub_visibility_nested_method_exposure/src/foo/internal.zig" <<'EOF'
const Hidden = struct {
    pub fn add(self: *Hidden) void {
        _ = self;
    }
};

pub fn named() void {}
EOF
cat >"$T/pub_visibility_nested_method_exposure/src/external.zig" <<'EOF'
const Other = struct {
    pub fn add(self: @This()) void {
        _ = self;
    }
};

fn probe() void {
    var other: Other = .{};
    other.add();
}
EOF
expect_red pub_visibility_nested_method_exposure 'internal.zig:[0-9]+: pub fn .add. is named by no other file' \
    python3 "$TOOLS/check-pub-visibility.py" \
    --facade "$T/pub_visibility_nested_method_exposure/src/foo.zig" \
    --refs "$T/pub_visibility_nested_method_exposure/src"

prepare pub_visibility_nested_method_exposure_ok
cp -R "$T/pub_visibility_nested_method_exposure/." "$T/pub_visibility_nested_method_exposure_ok/"
cat >"$T/pub_visibility_nested_method_exposure_ok/src/foo/internal.zig" <<'EOF'
pub const Hidden = struct {
    pub fn add(self: *Hidden) void {
        _ = self;
    }
};

pub fn named() void {}
EOF
cat >"$T/pub_visibility_nested_method_exposure_ok/src/foo.zig" <<'EOF'
pub const named = @import("foo/internal.zig").named;
pub const Exposed = @import("foo/internal.zig").Hidden;
EOF
cat >"$T/pub_visibility_nested_method_exposure_ok/src/external.zig" <<'EOF'
const facade = @import("foo.zig");

fn probe() void {
    _ = facade.named;
    var exposed: facade.Exposed = .{};
    exposed.add();
}
EOF
expect_green pub_visibility_nested_method_exposure_ok python3 "$TOOLS/check-pub-visibility.py" \
    --facade "$T/pub_visibility_nested_method_exposure_ok/src/foo.zig" \
    --refs "$T/pub_visibility_nested_method_exposure_ok/src"

# A generic function returning a type builds an anonymous container the index cannot name. A root
# public alias to that type exposes the function's whole body, so its members keep their `pub`.
prepare pub_visibility_builder
mkdir -p "$T/pub_visibility_builder/src/foo"
cat >"$T/pub_visibility_builder/src/foo.zig" <<'EOF'
pub const named = @import("foo/internal.zig").named;
pub const Exposed = @import("foo/internal.zig").Exposed;
EOF
cat >"$T/pub_visibility_builder/src/foo/internal.zig" <<'EOF'
fn Builder(comptime T: type) type {
    return struct {
        pub fn visit(self: @This()) void {
            _ = self;
            _ = T;
        }
    };
}

pub const Exposed = Builder(void);

pub fn named() void {}
EOF
cat >"$T/pub_visibility_builder/src/external.zig" <<'EOF'
const facade = @import("foo.zig");

fn probe() void {
    _ = facade.named;
    var exposed: facade.Exposed = .{};
    exposed.visit();
}
EOF
expect_green pub_visibility_builder python3 "$TOOLS/check-pub-visibility.py" \
    --facade "$T/pub_visibility_builder/src/foo.zig" --refs "$T/pub_visibility_builder/src"

# A factory-returned container is the shape the anonymous fact exists for: the alias's initializer
# is a call, so no receiver chain reaches the container, and a nested member is named through the
# alias anyway. A static member here is what `--apply` would break, so the green side is the point.
prepare pub_visibility_factory_static
mkdir -p "$T/pub_visibility_factory_static/src/foo"
cat >"$T/pub_visibility_factory_static/src/foo.zig" <<'EOF'
pub const named = @import("foo/internal.zig").named;
pub const Exposed = @import("foo/internal.zig").Exposed;
EOF
cat >"$T/pub_visibility_factory_static/src/foo/internal.zig" <<'EOF'
fn Builder(comptime T: type) type {
    return struct {
        pub fn visit() void {
            _ = T;
        }
    };
}

pub const Exposed = Builder(void);

pub fn named() void {}
EOF
cat >"$T/pub_visibility_factory_static/src/external.zig" <<'EOF'
const facade = @import("foo.zig");

fn probe() void {
    _ = facade.named;
    facade.Exposed.visit();
}
EOF
expect_green pub_visibility_factory_static python3 "$TOOLS/check-pub-visibility.py" \
    --facade "$T/pub_visibility_factory_static/src/foo.zig" \
    --refs "$T/pub_visibility_factory_static/src"

# A function-local `const` bound to a facade alias is a third receiver no file-level fact types.
# Its member read is the only use of the nested member, so the unresolved fallback is what keeps
# the declaration public; the owner-exposure check below still bounds it.
prepare pub_visibility_local_alias
mkdir -p "$T/pub_visibility_local_alias/src/foo"
cat >"$T/pub_visibility_local_alias/src/foo.zig" <<'EOF'
pub const named = @import("foo/internal.zig").named;
pub const Exposed = @import("foo/internal.zig").Hidden;
EOF
cat >"$T/pub_visibility_local_alias/src/foo/internal.zig" <<'EOF'
pub const Hidden = struct {
    pub const entries = [_]u8{1};
};

pub fn named() void {}
EOF
cat >"$T/pub_visibility_local_alias/src/external.zig" <<'EOF'
const facade = @import("foo.zig");

fn probe() u8 {
    _ = facade.named;
    const Exposed = facade.Exposed;
    return Exposed.entries[0];
}
EOF
expect_green pub_visibility_local_alias python3 "$TOOLS/check-pub-visibility.py" \
    --facade "$T/pub_visibility_local_alias/src/foo.zig" \
    --refs "$T/pub_visibility_local_alias/src"

# A static function takes no instance of its declaring namespace, so `allocator.alloc(...)` in
# another file names the local receiver's method and must not keep an unrelated root `alloc` public.
prepare pub_visibility_static_fn
mkdir -p "$T/pub_visibility_static_fn/src/foo"
cat >"$T/pub_visibility_static_fn/src/foo.zig" <<'EOF'
pub const named = @import("foo/internal.zig").named;
EOF
cat >"$T/pub_visibility_static_fn/src/foo/internal.zig" <<'EOF'
pub fn alloc(value: u32) void {
    _ = value;
}

pub fn named() void {}
EOF
cat >"$T/pub_visibility_static_fn/src/external.zig" <<'EOF'
const facade = @import("foo.zig");
const Allocator = struct {
    fn alloc(self: @This(), value: u32) void {
        _ = self;
        _ = value;
    }
};

fn probe() void {
    _ = facade.named;
    var allocator: Allocator = .{};
    allocator.alloc(1);
}
EOF
expect_red pub_visibility_static_fn 'internal.zig:[0-9]+: pub fn .alloc. is named by no other file' \
    python3 "$TOOLS/check-pub-visibility.py" --facade "$T/pub_visibility_static_fn/src/foo.zig" \
    --refs "$T/pub_visibility_static_fn/src"

# A static function's name is also not evidence when the receiver is another file's *nested* static
# function. Zig refuses `instance.staticFn()`, so a call whose receiver resolves nowhere cannot name
# a static declaration -- being nested does not make the receiver any less resolvable.
prepare pub_visibility_nested_static_unrelated
mkdir -p "$T/pub_visibility_nested_static_unrelated/src/foo"
cat >"$T/pub_visibility_nested_static_unrelated/src/foo.zig" <<'EOF'
pub const Holder = @import("foo/internal.zig").Holder;
EOF
cat >"$T/pub_visibility_nested_static_unrelated/src/foo/internal.zig" <<'EOF'
pub const Holder = struct {
    pub fn add() void {}
};

pub fn named() void {}
EOF
cat >"$T/pub_visibility_nested_static_unrelated/src/external.zig" <<'EOF'
const facade = @import("foo.zig");

const Other = struct {
    value: u8 = 0,
    pub fn add(self: *const @This()) void {
        _ = self;
    }
};

fn probe() void {
    _ = facade.Holder;
    const other: Other = .{};
    other.add();
}
EOF
expect_red pub_visibility_nested_static_unrelated \
    'internal.zig:[0-9]+: pub fn .add. is named by no other file' \
    python3 "$TOOLS/check-pub-visibility.py" \
    --facade "$T/pub_visibility_nested_static_unrelated/src/foo.zig" \
    --refs "$T/pub_visibility_nested_static_unrelated/src"

# A member read off a local type alias is legal Zig (`const Alias = facade.Holder; Alias.entries`),
# and Zig refuses the same spelling on a value (`no field named 'entries' in struct`). So the local
# receiver of a *read* is a namespace and can name the declaration; dropping the `pub` would break
# the importer. The call shape above is the opposite case and stays red.
prepare pub_visibility_local_type_alias
mkdir -p "$T/pub_visibility_local_type_alias/src/foo"
cat >"$T/pub_visibility_local_type_alias/src/foo.zig" <<'EOF'
pub const named = @import("foo/internal.zig").named;
pub const Hidden = @import("foo/internal.zig").Hidden;
EOF
cat >"$T/pub_visibility_local_type_alias/src/foo/internal.zig" <<'EOF'
pub const Hidden = struct {
    pub const entries = [_]u8{1};
};

pub fn named() void {}
EOF
cat >"$T/pub_visibility_local_type_alias/src/external.zig" <<'EOF'
const facade = @import("foo.zig");

fn probe() u8 {
    _ = facade.named;
    const Alias = facade.Hidden;
    return Alias.entries[0];
}
EOF
expect_green pub_visibility_local_type_alias \
    python3 "$TOOLS/check-pub-visibility.py" --facade "$T/pub_visibility_local_type_alias/src/foo.zig" \
    --refs "$T/pub_visibility_local_type_alias/src"

# A namespace-level `const`/`var` (file root or container body) holds a value with static storage:
# `value.method(...)` selects the container's member. A resolvable declared type classifies strictly;
# a type the facts cannot resolve (a call initializer) keeps the member by name, because the value
# may be an instance of the audited container or a namespace alias.
prepare pub_visibility_namespace_value
mkdir -p "$T/pub_visibility_namespace_value/src/foo"
cat >"$T/pub_visibility_namespace_value/src/foo.zig" <<'EOF'
pub const Counter = @import("foo/internal.zig").Counter;
pub const Holder = @import("foo/internal.zig").Holder;
pub const global: Counter = .{};
pub const deferred: Counter = make();
pub const unknown = make();

fn make() Counter {
    return .{};
}
EOF
cat >"$T/pub_visibility_namespace_value/src/foo/internal.zig" <<'EOF'
pub const Counter = struct {
    value: u32 = 0,

    pub fn bump(self: *Counter) void {
        self.value += 1;
    }
};

pub const Holder = struct {
    pub const annotated: Counter = .{};
    pub const pointer: *Counter = undefined;
    pub const inferred = make();

    fn make() Counter {
        return .{};
    }
};
EOF
cat >"$T/pub_visibility_namespace_value/src/external.zig" <<'EOF'
const facade = @import("foo.zig");

fn probe() void {
    _ = facade.Counter;
    _ = facade.Holder;
    facade.global.bump();
    facade.deferred.bump();
    facade.unknown.bump();
    facade.Holder.annotated.bump();
    facade.Holder.pointer.bump();
    facade.Holder.inferred.bump();
}
EOF
expect_green pub_visibility_namespace_value \
    python3 "$TOOLS/check-pub-visibility.py" \
    --facade "$T/pub_visibility_namespace_value/src/foo.zig" \
    --refs "$T/pub_visibility_namespace_value/src"

# A resolvable declared type is strict: a value of another container with a same-named method is
# that container's use, not evidence for the audited method.
prepare pub_visibility_namespace_value_other
mkdir -p "$T/pub_visibility_namespace_value_other/src/foo"
cat >"$T/pub_visibility_namespace_value_other/src/foo.zig" <<'EOF'
pub const Counter = @import("foo/internal.zig").Counter;
EOF
cat >"$T/pub_visibility_namespace_value_other/src/foo/internal.zig" <<'EOF'
pub const Counter = struct {
    value: u32 = 0,

    pub fn bump(self: *Counter) void {
        self.value += 1;
    }
};
EOF
cat >"$T/pub_visibility_namespace_value_other/src/external.zig" <<'EOF'
const facade = @import("foo.zig");

const Other = struct {
    value: u8 = 0,

    pub fn bump(self: *@This()) void {
        _ = self;
    }
};

const other: Other = .{};

fn probe() void {
    _ = facade.Counter;
    other.bump();
}
EOF
expect_red pub_visibility_namespace_value_other \
    'internal.zig:[0-9]+: pub fn .bump. is named by no other file' \
    python3 "$TOOLS/check-pub-visibility.py" \
    --facade "$T/pub_visibility_namespace_value_other/src/foo.zig" \
    --refs "$T/pub_visibility_namespace_value_other/src"

# `--apply` must not remove the method a namespace-level value names.
prepare pub_visibility_namespace_value_apply
cp -R "$T/pub_visibility_namespace_value/." "$T/pub_visibility_namespace_value_apply/"
python3 "$TOOLS/../audit-pub-visibility.py" \
    --facade "$T/pub_visibility_namespace_value_apply/src/foo.zig" \
    --refs "$T/pub_visibility_namespace_value_apply/src" --apply >/dev/null
expect_green pub_visibility_namespace_value_apply \
    python3 "$TOOLS/check-pub-visibility.py" \
    --facade "$T/pub_visibility_namespace_value_apply/src/foo.zig" \
    --refs "$T/pub_visibility_namespace_value_apply/src"
expect_green pub_visibility_namespace_value_survivor \
    grep -q 'pub fn bump' "$T/pub_visibility_namespace_value_apply/src/foo/internal.zig"

# The declared type of a namespace-level value is spelled where the value is declared, so a facade
# re-export (`pub var value: Counter = .{}` in `foo.zig`) classifies against `Counter` even when the
# call is written in another file. Reading the type through the referencing file would find no type
# and fall back to the name-only answer, which cannot tell `Counter.bump` from another container's.
prepare pub_visibility_value_receiver_cross_file
mkdir -p "$T/pub_visibility_value_receiver_cross_file/src/foo"
cat >"$T/pub_visibility_value_receiver_cross_file/src/foo.zig" <<'EOF'
pub const Counter = @import("foo/internal.zig").Counter;
pub var value: Counter = .{};
EOF
cat >"$T/pub_visibility_value_receiver_cross_file/src/foo/internal.zig" <<'EOF'
pub const Counter = struct {
    value: u32 = 0,

    pub fn bump(self: *Counter) void {
        self.value += 1;
    }
};
EOF
cat >"$T/pub_visibility_value_receiver_cross_file/src/external.zig" <<'EOF'
const foo = @import("foo.zig");

fn probe() void {
    _ = foo.Counter;
    foo.value.bump();
}
EOF
expect_green pub_visibility_value_receiver_cross_file \
    python3 "$TOOLS/check-pub-visibility.py" \
    --facade "$T/pub_visibility_value_receiver_cross_file/src/foo.zig" \
    --refs "$T/pub_visibility_value_receiver_cross_file/src"

# The same receiver is strict: `value` holds a `Counter`, so `bump` is that container's member and
# the same-named `bump` of `Other` has no caller. A resolver that stopped at the imported file's
# root would resolve neither and keep both, which is the fallback this tooth exists to exclude.
prepare pub_visibility_value_receiver_other
mkdir -p "$T/pub_visibility_value_receiver_other/src/foo"
cat >"$T/pub_visibility_value_receiver_other/src/foo.zig" <<'EOF'
pub const Counter = @import("foo/internal.zig").Counter;
pub const Other = @import("foo/internal.zig").Other;
pub var value: Counter = .{};
EOF
cat >"$T/pub_visibility_value_receiver_other/src/foo/internal.zig" <<'EOF'
pub const Counter = struct {
    value: u32 = 0,

    pub fn bump(self: *Counter) void {
        self.value += 1;
    }
};

pub const Other = struct {
    value: u8 = 0,

    pub fn bump(self: *Other) void {
        self.value += 1;
    }
};
EOF
cat >"$T/pub_visibility_value_receiver_other/src/external.zig" <<'EOF'
const foo = @import("foo.zig");

fn probe() void {
    _ = foo.Counter;
    _ = foo.Other;
    foo.value.bump();
}
EOF
expect_red pub_visibility_value_receiver_other \
    'internal.zig:[0-9]+: pub fn .bump. is named by no other file' \
    python3 "$TOOLS/check-pub-visibility.py" \
    --facade "$T/pub_visibility_value_receiver_other/src/foo.zig" \
    --refs "$T/pub_visibility_value_receiver_other/src"

# The referencing file may declare a same-named value of its own. Its type must not be read as the
# type of the facade's value: `foo.value` is the facade's `Other`, so `Other.bump` is named by that
# call even though this file's `value` is a `Local`. Reading the type through the referencing file
# would classify against `Local` and report the `pub` the call needs, and `--apply` would remove it.
prepare pub_visibility_value_receiver_shadowed
mkdir -p "$T/pub_visibility_value_receiver_shadowed/src/foo"
cat >"$T/pub_visibility_value_receiver_shadowed/src/foo.zig" <<'EOF'
pub const Other = @import("foo/internal.zig").Other;
pub var value: Other = .{};
EOF
cat >"$T/pub_visibility_value_receiver_shadowed/src/foo/internal.zig" <<'EOF'
pub const Other = struct {
    value: u8 = 0,

    pub fn bump(self: *Other) void {
        self.value += 1;
    }
};
EOF
cat >"$T/pub_visibility_value_receiver_shadowed/src/external.zig" <<'EOF'
const foo = @import("foo.zig");

const Local = struct {
    fn bump(self: *Local) void {
        _ = self;
    }
};

const value: Local = .{};

fn probe() void {
    _ = foo.Other;
    foo.value.bump();
}
EOF
expect_green pub_visibility_value_receiver_shadowed \
    python3 "$TOOLS/check-pub-visibility.py" \
    --facade "$T/pub_visibility_value_receiver_shadowed/src/foo.zig" \
    --refs "$T/pub_visibility_value_receiver_shadowed/src"
prepare pub_visibility_value_receiver_shadowed_apply
cp -R "$T/pub_visibility_value_receiver_shadowed/." "$T/pub_visibility_value_receiver_shadowed_apply/"
python3 "$TOOLS/../audit-pub-visibility.py" \
    --facade "$T/pub_visibility_value_receiver_shadowed_apply/src/foo.zig" \
    --refs "$T/pub_visibility_value_receiver_shadowed_apply/src" --apply >/dev/null
expect_green pub_visibility_value_receiver_shadowed_apply \
    python3 "$TOOLS/check-pub-visibility.py" \
    --facade "$T/pub_visibility_value_receiver_shadowed_apply/src/foo.zig" \
    --refs "$T/pub_visibility_value_receiver_shadowed_apply/src"
expect_green pub_visibility_value_receiver_shadowed_survivor \
    grep -q 'pub fn bump' "$T/pub_visibility_value_receiver_shadowed_apply/src/foo/internal.zig"

# A root alias re-exports a container from an internal module. `Counter.make()` names that
# container's static function; stopping at the imported file's root would look for a file-root
# `make`, find none, and report the declaration the call actually names.
prepare pub_visibility_root_alias_selector
mkdir -p "$T/pub_visibility_root_alias_selector/src/foo"
cat >"$T/pub_visibility_root_alias_selector/src/foo.zig" <<'EOF'
pub const Counter = @import("foo/internal.zig").Counter;
EOF
cat >"$T/pub_visibility_root_alias_selector/src/foo/internal.zig" <<'EOF'
pub const Counter = struct {
    pub fn make() u32 {
        return 1;
    }
};
EOF
cat >"$T/pub_visibility_root_alias_selector/src/external.zig" <<'EOF'
const Counter = @import("foo/internal.zig").Counter;
const facade = @import("foo.zig");

fn probe() void {
    _ = facade.Counter;
    _ = Counter.make();
}
EOF
expect_green pub_visibility_root_alias_selector \
    python3 "$TOOLS/check-pub-visibility.py" \
    --facade "$T/pub_visibility_root_alias_selector/src/foo.zig" \
    --refs "$T/pub_visibility_root_alias_selector/src"

# A builder alias (`pub const Exposed = Builder(void)`) binds a name to the literal the builder
# returns. Its members are reachable as `Exposed.member`, so a sibling member the importer never
# names is a real surplus while the one it does name must stay public.
prepare pub_visibility_builder_sibling
mkdir -p "$T/pub_visibility_builder_sibling/src/foo"
cat >"$T/pub_visibility_builder_sibling/src/foo.zig" <<'EOF'
pub const Exposed = @import("foo/internal.zig").Exposed;
pub const named = @import("foo/internal.zig").named;
EOF
cat >"$T/pub_visibility_builder_sibling/src/foo/internal.zig" <<'EOF'
fn Builder(comptime T: type) type {
    return struct {
        pub fn visit() void {
            _ = T;
        }

        pub fn spare() void {
            _ = T;
        }
    };
}

pub const Exposed = Builder(void);

pub fn named() void {}
EOF
cat >"$T/pub_visibility_builder_sibling/src/external.zig" <<'EOF'
const facade = @import("foo.zig");

fn probe() void {
    _ = facade.named;
    facade.Exposed.visit();
}
EOF
expect_red pub_visibility_builder_sibling \
    'internal.zig:[0-9]+: pub fn .spare. is named by no other file' \
    python3 "$TOOLS/check-pub-visibility.py" \
    --facade "$T/pub_visibility_builder_sibling/src/foo.zig" \
    --refs "$T/pub_visibility_builder_sibling/src"

# Removing that surplus must not touch the member the importer names: the survivor is the proof
# that the builder alias resolved to the returned literal rather than to the builder function.
prepare pub_visibility_builder_sibling_apply
cp -R "$T/pub_visibility_builder_sibling/." "$T/pub_visibility_builder_sibling_apply/"
python3 "$TOOLS/../audit-pub-visibility.py" \
    --facade "$T/pub_visibility_builder_sibling_apply/src/foo.zig" \
    --refs "$T/pub_visibility_builder_sibling_apply/src" --apply >/dev/null
expect_green pub_visibility_builder_sibling_apply \
    python3 "$TOOLS/check-pub-visibility.py" \
    --facade "$T/pub_visibility_builder_sibling_apply/src/foo.zig" \
    --refs "$T/pub_visibility_builder_sibling_apply/src"
expect_green pub_visibility_builder_sibling_survivor \
    grep -q 'pub fn visit' "$T/pub_visibility_builder_sibling_apply/src/foo/internal.zig"

# A method's first parameter is its namespace's receiver. Its call can be written on a local whose
# type the index does not infer, so the same unresolved receiver has to keep it public.
prepare pub_visibility_method_fn
mkdir -p "$T/pub_visibility_method_fn/src/foo"
cat >"$T/pub_visibility_method_fn/src/foo.zig" <<'EOF'
pub const named = @import("foo/internal.zig").named;
EOF
cat >"$T/pub_visibility_method_fn/src/foo/internal.zig" <<'EOF'
const Module = @This();

pub fn method(self: *Module, value: u32) void {
    _ = self;
    _ = value;
}

pub fn named() void {}
EOF
cat >"$T/pub_visibility_method_fn/src/external.zig" <<'EOF'
const facade = @import("foo.zig");
const Local = struct {
    fn method(self: @This(), value: u32) void {
        _ = self;
        _ = value;
    }
};

fn probe() void {
    _ = facade.named;
    var local: Local = .{};
    local.method(1);
}
EOF
expect_green pub_visibility_method_fn python3 "$TOOLS/check-pub-visibility.py" \
    --facade "$T/pub_visibility_method_fn/src/foo.zig" --refs "$T/pub_visibility_method_fn/src"

# `anytype` is the one static shape method call syntax can still reach: `module.generic(1)` rewrites to
# `generic(module, 1)` without a type mismatch, so it keeps the method-side fallback.
prepare pub_visibility_anytype_fn
mkdir -p "$T/pub_visibility_anytype_fn/src/foo"
cp "$T/pub_visibility_method_fn/src/foo.zig" "$T/pub_visibility_anytype_fn/src/foo.zig"
cat >"$T/pub_visibility_anytype_fn/src/foo/internal.zig" <<'EOF'
const Module = @This();

pub fn generic(value: anytype) void {
    _ = value;
}

pub fn named() void {}
EOF
cat >"$T/pub_visibility_anytype_fn/src/external.zig" <<'EOF'
const facade = @import("foo.zig");
const Local = struct {
    fn generic(self: @This(), value: u32) void {
        _ = self;
        _ = value;
    }
};

fn probe() void {
    _ = facade.named;
    var local: Local = .{};
    local.generic(1);
}
EOF
expect_green pub_visibility_anytype_fn python3 "$TOOLS/check-pub-visibility.py" \
    --facade "$T/pub_visibility_anytype_fn/src/foo.zig" --refs "$T/pub_visibility_anytype_fn/src"

# `export` publishes a C ABI symbol on its own, so the `pub` of a `pub export fn` that no other file
# names is a surplus: removing it costs no ABI. This gate asks whether the `pub` is earned, so it
# must report the pair while leaving the bare `export` beside it alone -- the two keywords answer
# different questions, and `--unused-decls` keeps its own exemption for `export` because there the
# question is whether the declaration is used at all.
prepare pub_visibility_pub_export
mkdir -p "$T/pub_visibility_pub_export/src/foo"
cat >"$T/pub_visibility_pub_export/src/foo.zig" <<'EOF'
pub const named = @import("foo/internal.zig").named;
EOF
cat >"$T/pub_visibility_pub_export/src/foo/internal.zig" <<'EOF'
pub export fn surplus_pub() void {}
export fn abi_only() void {}

pub fn named() void {}
EOF
cat >"$T/pub_visibility_pub_export/src/external.zig" <<'EOF'
const facade = @import("foo.zig");

fn probe() void {
    facade.named();
}
EOF
expect_red pub_visibility_pub_export 'internal.zig:[0-9]+: pub fn .surplus_pub. is named by no other file' \
    python3 "$TOOLS/check-pub-visibility.py" --facade "$T/pub_visibility_pub_export/src/foo.zig" \
    --refs "$T/pub_visibility_pub_export/src"

# The same file must not report the bare `export fn` beside it: an ABI symbol is not a `pub`, and
# `--apply` here would delete the declaration instead of a keyword. Only one row may be red.
if grep -qE 'internal.zig:[0-9]+: pub fn .abi_only.' \
    "$T/pub_visibility_pub_export.out" 2>/dev/null; then
    echo "SWEEP FAIL pub_visibility_pub_export_abi: reported a bare export as a surplus pub"
    fail=$((fail + 1))
else
    echo "SWEEP PASS pub_visibility_pub_export_abi: bare export left alone"
    pass=$((pass + 1))
fi

# A private generic factory's product escapes through a public function's builtin-derived return
# type: `payloadAs` returns `@FieldType(Payload, form)`, `Payload`'s field names the private alias
# `RefWindow`, and that alias binds the factory. The consumer never names the type, it holds the
# value and calls the method, so the owner-exposure closure must follow alias -> factory or the
# method reads as unreachable.
prepare pub_visibility_builder_field_escape
mkdir -p "$T/pub_visibility_builder_field_escape/src/foo"
cat >"$T/pub_visibility_builder_field_escape/src/foo.zig" <<'ZIG'
pub const payloadAs = @import("foo/internal.zig").payloadAs;
ZIG
cat >"$T/pub_visibility_builder_field_escape/src/foo/internal.zig" <<'ZIG'
fn Window(comptime T: type) type {
    return struct {
        words: []const T,

        pub fn get(self: @This()) []const T {
            return self.words;
        }
    };
}

const RefWindow = Window(u32);

const Payload = union(enum) {
    window: RefWindow,
};

pub fn payloadAs(comptime form: u8) @FieldType(Payload, form) {
    _ = form;
    return undefined;
}
ZIG
cat >"$T/pub_visibility_builder_field_escape/src/external.zig" <<'ZIG'
const facade = @import("foo.zig");

fn probe() void {
    const payload = facade.payloadAs(0);
    _ = payload.window.get();
}
ZIG
expect_green pub_visibility_builder_field_escape python3 "$TOOLS/check-pub-visibility.py" \
    --facade "$T/pub_visibility_builder_field_escape/src/foo.zig" \
    --refs "$T/pub_visibility_builder_field_escape/src"

# The same factory with no escape: the alias is private and never named by a field, signature or
# root declaration, and the cross-file `get()` call belongs to another struct whose local type
# resolves. Exposure is not evidence, so the method inside the factory is a surplus `pub`.
prepare pub_visibility_builder_field_hidden
mkdir -p "$T/pub_visibility_builder_field_hidden/src/foo"
cat >"$T/pub_visibility_builder_field_hidden/src/foo.zig" <<'ZIG'
pub const named = @import("foo/internal.zig").named;
ZIG
cat >"$T/pub_visibility_builder_field_hidden/src/foo/internal.zig" <<'ZIG'
fn Window(comptime T: type) type {
    return struct {
        words: []const T,

        pub fn get(self: @This()) []const T {
            return self.words;
        }
    };
}

const Unused = Window(u32);

pub fn named() void {
    _ = Unused;
}
ZIG
cat >"$T/pub_visibility_builder_field_hidden/src/external.zig" <<'ZIG'
const facade = @import("foo.zig");

const Other = struct {
    words: []const u32,

    pub fn get(self: @This()) []const u32 {
        return self.words;
    }
};

fn probe() void {
    _ = facade.named;
    var other: Other = .{ .words = &.{} };
    _ = other.get();
}
ZIG
expect_red pub_visibility_builder_field_hidden \
    'internal.zig:[0-9]+: pub fn .get. is named by no other file' \
    python3 "$TOOLS/check-pub-visibility.py" \
    --facade "$T/pub_visibility_builder_field_hidden/src/foo.zig" \
    --refs "$T/pub_visibility_builder_field_hidden/src"

# Register-value load placement: the count line is the gate's only statement of how many loads one
# definition costs, and it is printed only when at least one load was laid, so a line that
# disappears must read as a failure rather than as zero. The run directory is the gate's own, so
# these cases need a prior `--only register-value-load` run and skip without one -- the pins themselves
# compile, which is more than this sweep does elsewhere.
prepare register_value_load
register_run=""
for candidate in "$PROJ_ROOT"/work/log/gate-register-value-load/run-tests-*; do
    [ -d "$candidate" ] || continue
    register_run="$candidate"
done
if [ -z "$register_run" ]; then
    echo "SWEEP SKIP register_value_load: no work/log/gate-register-value-load run (run ./work/gates.sh --only register-value-load first)"
    skip=$((skip + 1))
else
    cp -R "$register_run/." "$T/register_value_load/"
    register_log="$(grep -ls 'register-value-load:' "$T"/register_value_load/t_*.c.log | head -1)"
    python3 - "$register_log" <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1])
lines = [line for line in p.read_text(errors="replace").splitlines(True) if "register-value-load:" not in line]
p.write_text("".join(lines))
PY
    expect_red register_value_load 'stopped taking a slot' \
        python3 "$TOOLS/check-register-value-load.py" "$T/register_value_load"
fi

# Register-value load placement: a body that lays more loads than its count line claims. The slot is found the
# way the gate finds it -- one frame field written once and read -- and a second copy of that load is
# inserted, which is the shape a grouping change leaves behind when one member gets its own load
# instead of the group's.
prepare register_value_load_ir
register_run=""
for candidate in "$PROJ_ROOT"/work/log/gate-register-value-load/run-tests-*; do
    [ -d "$candidate" ] || continue
    register_run="$candidate"
done
if [ -z "$register_run" ]; then
    echo "SWEEP SKIP register_value_load_ir: no work/log/gate-register-value-load run (run ./work/gates.sh --only register-value-load first)"
    skip=$((skip + 1))
else
    cp -R "$register_run/." "$T/register_value_load_ir/"
    python3 - "$T/register_value_load_ir" "$TOOLS/check-register-value-load.py" <<'PY'
import importlib.util, pathlib, re, sys
# Loading the gate as a module would otherwise leave `__pycache__` beside it: the gate sets the flag
# in its own body, which is too late for its own compilation.
sys.dont_write_bytecode = True
root = pathlib.Path(sys.argv[1])
spec = importlib.util.spec_from_file_location("register_gate", sys.argv[2])
gate = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gate)
worker = re.compile(r"^define [^\n]*@zfn-register-value-load-body-first\.worker\([^\n]*\{$")
for ir_path in sorted(root.glob("t_*.pre.ll")):
    lines = ir_path.read_text(errors="replace").splitlines(True)
    start = next((index for index, line in enumerate(lines) if worker.match(line)), None)
    if start is None:
        continue
    # The slot is read through the gate's own derivation, so the doctored field is the field the gate
    # counts. A hand-written copy of that rule picked the program counter first, which the gate drops
    # by identity, and the mutation then read as green.
    body = gate.function_body("".join(lines), "zfn-register-value-load-body-first.worker")
    access = gate.field_access(body)
    candidates = [field for field, (stores, loads) in access.items() if len(stores) == 1 and len(loads) == 1]
    if not candidates:
        sys.exit("the fixture case no longer has a one-store, one-load slot")
    _, line_index = access[candidates[0]][1][0]
    # `function_body` starts right after the define line's `{`, so its first `splitlines` entry is the
    # empty remainder of that line and body line `i` is file line `start + i`.
    target = start + line_index
    lines.insert(target + 1, lines[target])
    ir_path.write_text("".join(lines))
    break
else:
    sys.exit("missing the body-first pin's module: the gate ran no pins")
PY
    expect_red register_value_load_ir 'the count line and the body disagree' \
        python3 "$TOOLS/check-register-value-load.py" "$T/register_value_load_ir"
fi

# The cleanup-entry pin: a spilled value read in both arms of an `if` inside a cancel cleanup serves
# both from one load at the cleanup's entry. Moving that load into the arm that reads it keeps the
# count intact -- so the count checks stay green -- and has to fail the position check, which is what
# separates the entry anchor from the per-reader fallback.
prepare register_value_load_cleanup
register_run=""
for candidate in "$PROJ_ROOT"/work/log/gate-register-value-load/run-tests-*; do
    [ -d "$candidate" ] || continue
    register_run="$candidate"
done
if [ -z "$register_run" ]; then
    echo "SWEEP SKIP register_value_load_cleanup: no work/log/gate-register-value-load run (run ./work/gates.sh --only register-value-load first)"
    skip=$((skip + 1))
else
    cp -R "$register_run/." "$T/register_value_load_cleanup/"
    python3 - "$T/register_value_load_cleanup" "$TOOLS/check-register-value-load.py" <<'PY_MUT'
import importlib.util, pathlib, re, sys
# Loading the gate as a module would otherwise leave `__pycache__` beside it: the gate sets the flag
# in its own body, which is too late for its own compilation.
sys.dont_write_bytecode = True
root = pathlib.Path(sys.argv[1])
spec = importlib.util.spec_from_file_location("register_gate", sys.argv[2])
gate = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gate)
case = "cancel-cleanup-spill-arm-reads"
ir_path = root / f"t_{case}.pre.ll"
ir = ir_path.read_text(errors="replace")
worker = re.compile(r"^define [^\n]*@" + re.escape(case) + r"\.worker\([^\n]*\{$")
start = next((index for index, line in enumerate(ir.splitlines(True)) if worker.match(line)), None)
if start is None:
    sys.exit("missing the cleanup pin's define line")
body = gate.function_body(ir, f"{case}.worker")
lines = body.splitlines()
inside = set()
for target in gate.cancel_guard_targets(body):
    inside |= gate.reachable_blocks(lines, target)
if not inside:
    sys.exit("the cleanup pin has no cancel guard target")
access = gate.field_access(body)
candidates = {field: entry for field, entry in access.items() if len(entry[0]) == 1}
if len(candidates) != 1:
    sys.exit(f"the cleanup pin has {len(candidates)} spill slot(s), expected one")
field, (_, loads) = next(iter(candidates.items()))
found = [(result, index) for result, index in loads if gate.block_of_line(lines, index) in inside]
if len(found) != 1:
    sys.exit(f"field {field} carries {len(found)} load(s) in the cleanup, the fixture changed")
result, index = found[0]
pattern = re.compile(r"(?<![-A-Za-z$._0-9])" + re.escape(result) + r"(?![-A-Za-z$._0-9])")
consumers = [at for at, line in enumerate(lines) if pattern.search(line) and at != index]
if not consumers:
    sys.exit(f"{result} is read by nothing, the fixture changed")
file_lines = ir.splitlines(True)
load_text = file_lines[start + index]
del file_lines[start + index]
# Into the block that reads it, just before that instruction: the reader's own position is exactly
# the fallback the pin refuses.
file_lines.insert(start + consumers[0] - 1, load_text)
ir_path.write_text("".join(file_lines))
PY_MUT
    expect_red register_value_load_cleanup 'not at the cleanup entry' \
        python3 "$TOOLS/check-register-value-load.py" "$T/register_value_load_cleanup"
fi

# Register-value load at a conditional branch: the kind token is what tells the branch anchor apart
# from a body anchor, and the pin requires exactly that token. Naming the body answer instead is the
# transcript a regression to per-reader loads leaves behind on that line.
prepare register_value_load_branch
if [ -z "$register_run" ]; then
    echo "SWEEP SKIP register_value_load_branch: no work/log/gate-register-value-load run (run ./work/gates.sh --only register-value-load first)"
    skip=$((skip + 1))
else
    cp -R "$register_run/." "$T/register_value_load_branch/"
    python3 - "$T/register_value_load_branch" <<'PY'
import pathlib, sys
root = pathlib.Path(sys.argv[1])
log = root / "t_zfn-register-value-load-branch-merge.c.log"
text = log.read_text(errors="replace")
if "anchor_kind=branch" not in text:
    sys.exit("the branch pin no longer reports a branch anchor")
log.write_text(text.replace("anchor_kind=branch", "anchor_kind=body_first"))
PY
    expect_red register_value_load_branch 'anchor_kind=body_first, expected one of' \
        python3 "$TOOLS/check-register-value-load.py" "$T/register_value_load_branch"
fi

# Resume-value load placement (direct gear): the count line is the only statement of how many payload loads one direct
# resume value costs, and a value with no line reads as zero, so a deleted line has to fail rather
# than pass as "nothing to check". The run directory is the gate's own (a prior
# `--only resume-value-load` run), like the register-value cases above.
prepare resume_value_load
resume_run=""
for candidate in "$PROJ_ROOT"/work/log/gate-resume-value-load/run-tests-*; do
    [ -d "$candidate" ] || continue
    resume_run="$candidate"
done
if [ -z "$resume_run" ]; then
    echo "SWEEP SKIP resume_value_load: no work/log/gate-resume-value-load run (run ./work/gates.sh --only resume-value-load first)"
    skip=$((skip + 1))
else
    cp -R "$resume_run/." "$T/resume_value_load/"
    resume_log="$(grep -ls 'resume-value-load:' "$T"/resume_value_load/t_*.c.log | head -1)"
    python3 - "$resume_log" <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1])
lines = [line for line in p.read_text(errors="replace").splitlines(True) if "resume-value-load:" not in line]
p.write_text("".join(lines))
PY
    expect_red resume_value_load 'stopped being counted' \
        python3 "$TOOLS/check-resume-value-load.py" "$T/resume_value_load"
fi

# Resume-value load placement (direct gear): a body that spends more payload loads than its count line claims. The
# pointer is found the way the gate finds it -- a GEP into the task's `.resuming` union -- and a
# second copy of the load through it is inserted, which is the shape a grouping regression leaves
# behind when the segment entry falls back to one load per reader.
prepare resume_value_load_ir
resume_run=""
for candidate in "$PROJ_ROOT"/work/log/gate-resume-value-load/run-tests-*; do
    [ -d "$candidate" ] || continue
    resume_run="$candidate"
done
if [ -z "$resume_run" ]; then
    echo "SWEEP SKIP resume_value_load_ir: no work/log/gate-resume-value-load run (run ./work/gates.sh --only resume-value-load first)"
    skip=$((skip + 1))
else
    cp -R "$resume_run/." "$T/resume_value_load_ir/"
    python3 - "$T/resume_value_load_ir" "$TOOLS/check-resume-value-load.py" <<'PY'
import importlib.util, pathlib, re, sys
# Loading the gate as a module would otherwise leave `__pycache__` beside it: the gate sets the flag
# in its own body, which is too late for its own compilation.
sys.dont_write_bytecode = True
root = pathlib.Path(sys.argv[1])
spec = importlib.util.spec_from_file_location("resume_gate", sys.argv[2])
gate = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gate)
for ir_path in sorted(root.glob("t_*.pre.ll")):
    lines = ir_path.read_text(errors="replace").splitlines(True)
    body = gate.function_body("".join(lines), "zfn-resume-value-load-direct-same-segment.worker")
    if body is None:
        continue
    pointers = gate.payload_pointers(body)
    if len(pointers) != 1:
        sys.exit("the fixture case no longer has one payload pointer")
    worker = re.compile(r"^define [^\n]*@zfn-resume-value-load-direct-same-segment\.worker\([^\n]*\{$")
    start = next((index for index, line in enumerate(lines) if worker.match(line)), None)
    if start is None:
        sys.exit("missing the same-segment pin's define line")
    # `function_body` starts right after the define line's `{`, so its first `splitlines` entry is the
    # empty remainder of that line and body line `i` is file line `start + i`.
    for index, line in enumerate(body.splitlines(True)):
        fact = gate.LOAD.match(line)
        if fact is None or fact.group(3) not in pointers:
            continue
        lines.insert(start + index + 1, line)
        ir_path.write_text("".join(lines))
        break
    else:
        sys.exit("the fixture case no longer loads the payload")
    break
else:
    sys.exit("missing the same-segment pin's module: the gate ran no pins")
PY
    expect_red resume_value_load_ir 'the count line and the body disagree' \
        python3 "$TOOLS/check-resume-value-load.py" "$T/resume_value_load_ir"
fi

# Resume-value load placement, frame gear: the count line is the only statement of how many slot
# loads one framed resume value costs, and a value with no line reads as zero, so a deleted line has
# to fail rather than pass as "nothing to check". The framed half reports through the same event and
# the same run directory as the direct gear, so the tooth deletes a line from a frame case.
prepare resume_value_load_frame
resume_run=""
for candidate in "$PROJ_ROOT"/work/log/gate-resume-value-load/run-tests-*; do
    [ -d "$candidate" ] || continue
    resume_run="$candidate"
done
if [ -z "$resume_run" ]; then
    echo "SWEEP SKIP resume_value_load_frame: no work/log/gate-resume-value-load run (run ./work/gates.sh --only resume-value-load first)"
    skip=$((skip + 1))
else
    cp -R "$resume_run/." "$T/resume_value_load_frame/"
    frame_log="$T/resume_value_load_frame/t_zfn-resume-value-load-frame-body-first.c.log"
    python3 - "$frame_log" <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1])
lines = [line for line in p.read_text(errors="replace").splitlines(True) if "resume-value-load:" not in line]
p.write_text("".join(lines))
PY
    expect_red resume_value_load_frame 'stopped taking a slot' \
        python3 "$TOOLS/check-resume-value-load.py" "$T/resume_value_load_frame"
fi

# Resume-value load placement, frame gear: a body that lays more slot loads than its count line
# claims. The slot is found the way the gate finds it -- one frame field written once and read -- and
# a second copy of that load is inserted, which is the shape a grouping change leaves behind when one
# member gets its own load instead of the group's.
prepare resume_value_load_frame_ir
resume_run=""
for candidate in "$PROJ_ROOT"/work/log/gate-resume-value-load/run-tests-*; do
    [ -d "$candidate" ] || continue
    resume_run="$candidate"
done
if [ -z "$resume_run" ]; then
    echo "SWEEP SKIP resume_value_load_frame_ir: no work/log/gate-resume-value-load run (run ./work/gates.sh --only resume-value-load first)"
    skip=$((skip + 1))
else
    cp -R "$resume_run/." "$T/resume_value_load_frame_ir/"
    python3 - "$T/resume_value_load_frame_ir" "$TOOLS/check-resume-value-load.py" <<'PY'
import importlib.util, pathlib, re, sys
sys.dont_write_bytecode = True
root = pathlib.Path(sys.argv[1])
spec = importlib.util.spec_from_file_location("resume_frame_gate", sys.argv[2])
gate = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gate)
worker = re.compile(r"^define [^\n]*@zfn-resume-value-load-frame-body-first\.worker\([^\n]*\{$")
for ir_path in sorted(root.glob("t_*.pre.ll")):
    lines = ir_path.read_text(errors="replace").splitlines(True)
    start = next((index for index, line in enumerate(lines) if worker.match(line)), None)
    if start is None:
        continue
    body = gate.function_body("".join(lines), "zfn-resume-value-load-frame-body-first.worker")
    access = gate.field_access(body)
    candidates = [field for field, (stores, loads) in access.items() if len(stores) == 1 and len(loads) == 1]
    if not candidates:
        sys.exit("the frame fixture no longer has a one-store, one-load slot")
    _, line_index = access[candidates[0]][1][0]
    target = start + line_index
    lines.insert(target + 1, lines[target])
    ir_path.write_text("".join(lines))
    break
else:
    sys.exit("missing the frame body-first pin's module: the gate ran no pins")
PY
    expect_red resume_value_load_frame_ir 'the count line and the body disagree' \
        python3 "$TOOLS/check-resume-value-load.py" "$T/resume_value_load_frame_ir"
fi

# Resume-value load at the delivery point: a resume value read in a `switch` case and behind the
# switch shares one payload load at the yield's resume point, the only anchor both groups reach.
# Naming a body or preheader answer instead is the per-group shape the delivery rule exists to
# replace, and the pin requires the delivery token.
prepare resume_value_load_delivery
resume_run=""
for candidate in "$PROJ_ROOT"/work/log/gate-resume-value-load/run-tests-*; do
    [ -d "$candidate" ] || continue
    resume_run="$candidate"
done
if [ -z "$resume_run" ]; then
    echo "SWEEP SKIP resume_value_load_delivery: no work/log/gate-resume-value-load run (run ./work/gates.sh --only resume-value-load first)"
    skip=$((skip + 1))
else
    cp -R "$resume_run/." "$T/resume_value_load_delivery/"
    python3 - "$T/resume_value_load_delivery" <<'PY'
import pathlib, sys
root = pathlib.Path(sys.argv[1])
log = root / "t_zfn-resume-value-load-direct-switch.c.log"
text = log.read_text(errors="replace")
if "anchor_kind=delivery" not in text:
    sys.exit("the resume switch pin no longer reports a delivery anchor")
log.write_text(text.replace("anchor_kind=delivery", "anchor_kind=cycle_container"))
PY
    expect_red resume_value_load_delivery 'anchor_kind=cycle_container, expected one of' \
        python3 "$TOOLS/check-resume-value-load.py" "$T/resume_value_load_delivery"
fi

# Call-result load: the count line is the only statement of how many loads one call result's readers
# cost, and a value with no line reads as zero, so a deleted line has to fail rather than pass as
# "nothing to check". The run directory is the gate's own (a prior
# `./work/gates.sh --only call-result-load` run), like the two cases above.
prepare call_result_load
call_result_run=""
for candidate in "$PROJ_ROOT"/work/log/gate-call-result-load/run-tests-*; do
    [ -d "$candidate" ] || continue
    call_result_run="$candidate"
done
if [ -z "$call_result_run" ]; then
    echo "SWEEP SKIP call_result_load: no work/log/gate-call-result-load run (run ./work/gates.sh --only call-result-load first)"
    skip=$((skip + 1))
else
    cp -R "$call_result_run/." "$T/call_result_load/"
    call_result_log="$(grep -ls 'call-result-load:' "$T"/call_result_load/t_*.c.log | head -1)"
    python3 - "$call_result_log" <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1])
lines = [line for line in p.read_text(errors="replace").splitlines(True) if "call-result-load:" not in line]
p.write_text("".join(lines))
PY
    expect_red call_result_load 'stopped being counted' \
        python3 "$TOOLS/check-call-result-load.py" "$T/call_result_load"
fi

# Call-result load: a caller that spends more loads through the result pointer than its count line
# claims. The pointer is found the way the gate finds it -- the child call's loaded pointer argument
# -- and a second copy of the load through it is inserted, which is the shape a grouping regression
# leaves behind when the segment entry falls back to one load per reader.
prepare call_result_load_ir
call_result_run=""
for candidate in "$PROJ_ROOT"/work/log/gate-call-result-load/run-tests-*; do
    [ -d "$candidate" ] || continue
    call_result_run="$candidate"
done
if [ -z "$call_result_run" ]; then
    echo "SWEEP SKIP call_result_load_ir: no work/log/gate-call-result-load run (run ./work/gates.sh --only call-result-load first)"
    skip=$((skip + 1))
else
    cp -R "$call_result_run/." "$T/call_result_load_ir/"
    python3 - "$T/call_result_load_ir" "$TOOLS/check-call-result-load.py" <<'PY'
import importlib.util, pathlib, re, sys
# Loading the gate as a module would otherwise leave `__pycache__` beside it: the gate sets the flag
# in its own body, which is too late for its own compilation.
sys.dont_write_bytecode = True
root = pathlib.Path(sys.argv[1])
spec = importlib.util.spec_from_file_location("call_result_gate", sys.argv[2])
gate = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gate)
case = "zfn-call-result-load-same-segment"
for ir_path in sorted(root.glob("t_*.pre.ll")):
    lines = ir_path.read_text(errors="replace").splitlines(True)
    body = gate.function_body("".join(lines), f"{case}.worker")
    if body is None:
        continue
    storage = gate.result_storage(body, case)
    keys = gate.storage_keys(body)
    worker = re.compile(r"^define [^\n]*@" + re.escape(case) + r"\.worker\([^\n]*\{$")
    start = next((index for index, line in enumerate(lines) if worker.match(line)), None)
    if start is None:
        sys.exit("missing the same-segment pin's define line")
    # `function_body` starts right after the define line's `{`, so its first `splitlines` entry is the
    # empty remainder of that line and body line `i` is file line `start + i`.
    for index, line in enumerate(body.splitlines(True)):
        fact = gate.LOAD.match(line)
        if fact is None or keys.get(fact.group(3), fact.group(3)) != storage:
            continue
        lines.insert(start + index + 1, line)
        ir_path.write_text("".join(lines))
        break
    else:
        sys.exit("the fixture case no longer loads the call result")
    break
else:
    sys.exit("missing the same-segment pin's module: the gate ran no pins")
PY
    expect_red call_result_load_ir 'the count line and the body disagree' \
        python3 "$TOOLS/check-call-result-load.py" "$T/call_result_load_ir"
fi

# The cleanup-entry pin: a call result read inside a loop the cleanup runs serves that loop from one
# load at the cleanup's entry. Moving the load into the loop body keeps the count intact -- the gate's
# count checks stay green -- and has to fail the position check, which is the per-iteration reload the
# entry anchor exists to remove.
prepare call_result_load_cleanup
call_result_run=""
for candidate in "$PROJ_ROOT"/work/log/gate-call-result-load/run-tests-*; do
    [ -d "$candidate" ] || continue
    call_result_run="$candidate"
done
if [ -z "$call_result_run" ]; then
    echo "SWEEP SKIP call_result_load_cleanup: no work/log/gate-call-result-load run (run ./work/gates.sh --only call-result-load first)"
    skip=$((skip + 1))
else
    cp -R "$call_result_run/." "$T/call_result_load_cleanup/"
    python3 - "$T/call_result_load_cleanup" "$TOOLS/check-call-result-load.py" <<'PY_MUT'
import importlib.util, pathlib, re, sys
# Loading the gate as a module would otherwise leave `__pycache__` beside it: the gate sets the flag
# in its own body, which is too late for its own compilation.
sys.dont_write_bytecode = True
root = pathlib.Path(sys.argv[1])
spec = importlib.util.spec_from_file_location("call_result_gate", sys.argv[2])
gate = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gate)
case = "cancel-cleanup-call-result-inner-loop"
ir_path = root / f"t_{case}.pre.ll"
ir = ir_path.read_text(errors="replace")
worker = re.compile(r"^define [^\n]*@" + re.escape(case) + r"\.worker\([^\n]*\{$")
start = next((index for index, line in enumerate(ir.splitlines(True)) if worker.match(line)), None)
if start is None:
    sys.exit("missing the cleanup pin's define line")
body = gate.function_body(ir, f"{case}.worker")
lines = body.splitlines()
inside = set()
for target in gate.cancel_guard_targets(body):
    inside |= gate.reachable_blocks(lines, target)
if not inside:
    sys.exit("the cleanup pin has no cancel guard target")
storage = gate.result_storage(body, case)
keys = gate.storage_keys(body)
found = [
    (fact.group(1), index)
    for index, line in enumerate(lines)
    if (fact := gate.LOAD.match(line)) is not None
    and keys.get(fact.group(3), fact.group(3)) == storage
    and gate.block_of_line(lines, index) in inside
]
if len(found) != 1:
    sys.exit(f"the cleanup carries {len(found)} result load(s), the fixture changed")
result, index = found[0]
pattern = re.compile(r"(?<![-A-Za-z$._0-9])" + re.escape(result) + r"(?![-A-Za-z$._0-9])")
consumers = [at for at, line in enumerate(lines) if pattern.search(line) and at != index]
if not consumers:
    sys.exit(f"{result} is read by nothing, the fixture changed")
file_lines = ir.splitlines(True)
load_text = file_lines[start + index]
del file_lines[start + index]
# Into the loop body that reads it, just before that instruction: the per-iteration reload the pin
# refuses.
file_lines.insert(start + consumers[0] - 1, load_text)
ir_path.write_text("".join(file_lines))
PY_MUT
    expect_red call_result_load_cleanup 'not at the cleanup entry' \
        python3 "$TOOLS/check-call-result-load.py" "$T/call_result_load_cleanup"
fi

# Call-result load at the delivery point: the readers of the labeled-block pin cannot share a
# preheader or a branch (the block's `break` bypasses the block reader), so the token has to name the
# delivery's resume. A container token on that line is the preheader answer the pin exists to
# distinguish from, and the gate has to refuse it.
prepare call_result_load_delivery
if [ -z "$call_result_run" ]; then
    echo "SWEEP SKIP call_result_load_delivery: no work/log/gate-call-result-load run (run ./work/gates.sh --only call-result-load first)"
    skip=$((skip + 1))
else
    cp -R "$call_result_run/." "$T/call_result_load_delivery/"
    python3 - "$T/call_result_load_delivery" <<'PY'
import pathlib, sys
root = pathlib.Path(sys.argv[1])
log = root / "t_zfn-call-result-load-labeled-block-break.c.log"
text = log.read_text(errors="replace")
if "anchor_kind=delivery" not in text:
    sys.exit("the labeled-block pin no longer reports a delivery anchor")
log.write_text(text.replace("anchor_kind=delivery", "anchor_kind=cycle_container"))
PY
    expect_red call_result_load_delivery 'anchor_kind=cycle_container, expected delivery' \
        python3 "$TOOLS/check-call-result-load.py" "$T/call_result_load_delivery"
fi

# Call-result load in front of a conditional branch: the two-loop skippable pin's first loop stands
# behind a braced `if` arm, so the branch above it is the only anchor the two loop preheaders share.
# Naming the preheader answer instead is the shape a walk that stops at the arm's block body leaves on
# that line, and the gate has to refuse it.
prepare call_result_load_branch
if [ -z "$call_result_run" ]; then
    echo "SWEEP SKIP call_result_load_branch: no work/log/gate-call-result-load run (run ./work/gates.sh --only call-result-load first)"
    skip=$((skip + 1))
else
    cp -R "$call_result_run/." "$T/call_result_load_branch/"
    python3 - "$T/call_result_load_branch" <<'PY'
import pathlib, sys
root = pathlib.Path(sys.argv[1])
log = root / "t_zfn-call-result-load-two-loops-skippable.c.log"
text = log.read_text(errors="replace")
if "anchor_kind=branch" not in text:
    sys.exit("the skippable-loops pin no longer reports a branch anchor")
log.write_text(text.replace("anchor_kind=branch", "anchor_kind=cycle_container"))
PY
    expect_red call_result_load_branch 'anchor_kind=cycle_container, expected branch' \
        python3 "$TOOLS/check-call-result-load.py" "$T/call_result_load_branch"
fi

# Parameter-load placement: the transcript and the IR are two halves of one decision, so each pin is
# doctored on the half it reads. This gate also compares two sources' anchors, which means a doctored
# log can make the halves disagree without touching an instruction.
prepare param_load_pair
param_run=""
for candidate in "$PROJ_ROOT"/work/log/gate-param-load/run-tests-*; do
    [ -d "$candidate" ] || continue
    param_run="$candidate"
done
if [ -z "$param_run" ]; then
    echo "SWEEP SKIP param_load_pair: no work/log/gate-param-load run (run ./work/gates.sh --only param-load first)"
    skip=$((skip + 1))
else
    cp -R "$param_run/." "$T/param_load_pair/"
    # Re-point the parameter's preheader decision at a container no call result anchors on: the two
    # halves then name different loops, which is the shape this pin exists to catch.
    python3 - "$T/param_load_pair" <<'PY'
import pathlib, re, sys
root = pathlib.Path(sys.argv[1])
log = root / "t_zfn-param-loop-after-zcall.c.log"
text = log.read_text(errors="replace")
containers = {int(m.group(1)) for m in re.finditer(r"param-load: .*? anchor=(\d+) anchor_kind=cycle_container", text)}
if not containers:
    sys.exit("the pair pin no longer logs a cycle container")
moved = max(containers) + 100
log.write_text(re.sub(r"(param-load: .*? anchor=)\d+( anchor_kind=cycle_container)", lambda m: f"{m.group(1)}{moved}{m.group(2)}", text))
PY
    expect_red param_load_pair 'preheader names container 1[0-9]{2} while the call result reads back from' \
        python3 "$TOOLS/check-param-load.py" "$T/param_load_pair"
fi

# The same gate, on the head-preheader side: the head's admissible decision has to name its reason,
# and a doctored reason must turn the pin red. A reader that keeps the entry load for a different
# reason than the pinned one is the same defect on the refusal side.
prepare param_load_reason
if [ -z "$param_run" ]; then
    echo "SWEEP SKIP param_load_reason: no work/log/gate-param-load run (run ./work/gates.sh --only param-load first)"
    skip=$((skip + 1))
else
    cp -R "$param_run/." "$T/param_load_reason/"
    python3 - "$T/param_load_reason" <<'PY'
import pathlib, sys
root = pathlib.Path(sys.argv[1])
log = root / "t_zfn-param-loop-switch-zcall.c.log"
text = log.read_text(errors="replace")
if "reason=admissible" not in text:
    sys.exit("the loop-switch pin no longer reports an admissible head preheader")
log.write_text(text.replace("reason=admissible", "reason=root-not-before"))
PY
    expect_red param_load_reason 'reason=root-not-before, expected admissible' \
        python3 "$TOOLS/check-param-load.py" "$T/param_load_reason"
fi

# The two-loop pin is the only one whose load count depends on the post-preheader merge: putting the
# second load back into the event has to fail the pin, or the gate would pass on the very shape the
# merge exists to remove.
prepare param_load_two_loops
if [ -z "$param_run" ]; then
    echo "SWEEP SKIP param_load_two_loops: no work/log/gate-param-load run (run ./work/gates.sh --only param-load first)"
    skip=$((skip + 1))
else
    cp -R "$param_run/." "$T/param_load_two_loops/"
    python3 - "$T/param_load_two_loops" <<'PY'
import pathlib, sys
root = pathlib.Path(sys.argv[1])
log = root / "t_zfn-param-two-loops.c.log"
text = log.read_text(errors="replace")
if "readers=2 loads=1" not in text:
    sys.exit("the two-loop pin no longer reports one load serving two readers")
log.write_text(text.replace("readers=2 loads=1", "readers=2 loads=2", 1))
PY
    expect_red param_load_two_loops 'loads=2, expected 1' \
        python3 "$TOOLS/check-param-load.py" "$T/param_load_two_loops"
fi

# The branch pin is the same question for a parameter: one load in front of the `if` serves the arm
# reader and the join reader, so putting a second load back into the event has to fail.
prepare param_load_branch
if [ -z "$param_run" ]; then
    echo "SWEEP SKIP param_load_branch: no work/log/gate-param-load run (run ./work/gates.sh --only param-load first)"
    skip=$((skip + 1))
else
    cp -R "$param_run/." "$T/param_load_branch/"
    python3 - "$T/param_load_branch" <<'PY'
import pathlib, sys
root = pathlib.Path(sys.argv[1])
log = root / "t_zfn-param-branch-merge.c.log"
text = log.read_text(errors="replace")
if "anchor_kind=branch readers=2 loads=1" not in text:
    sys.exit("the parameter branch pin no longer reports one shared load")
log.write_text(text.replace("anchor_kind=branch readers=2 loads=1", "anchor_kind=branch readers=2 loads=2"))
PY
    expect_red param_load_branch 'loads=2, expected 1' \
        python3 "$TOOLS/check-param-load.py" "$T/param_load_branch"
fi

# The owner-chain climb is what makes the branch reachable from an anchor under the arm's `block` and
# `loop` bodies. The two-loop skippable pin is that shape: naming the preheader answer instead of the
# branch is the line a walk that stops at the first non-arm body leaves behind.
prepare param_load_two_loops_branch
if [ -z "$param_run" ]; then
    echo "SWEEP SKIP param_load_two_loops_branch: no work/log/gate-param-load run (run ./work/gates.sh --only param-load first)"
    skip=$((skip + 1))
else
    cp -R "$param_run/." "$T/param_load_two_loops_branch/"
    python3 - "$T/param_load_two_loops_branch" <<'PY'
import pathlib, sys
root = pathlib.Path(sys.argv[1])
log = root / "t_zfn-param-two-loops-skippable.c.log"
text = log.read_text(errors="replace")
if "anchor_kind=branch" not in text:
    sys.exit("the skippable-loops parameter pin no longer reports a branch anchor")
log.write_text(text.replace("anchor_kind=branch", "anchor_kind=cycle_container"))
PY
    expect_red param_load_two_loops_branch 'anchor_kind=cycle_container, expected branch' \
        python3 "$TOOLS/check-param-load.py" "$T/param_load_two_loops_branch"
fi

# Value-container load placement: the gate's whole subject is the number of loads through the
# container's alloca, so a second load is the regression it must catch. The run directory is the
# gate's own (a prior `./work/gates.sh --only value-container-load` run).
prepare value_container_load_ir
value_container_run=""
for candidate in "$PROJ_ROOT"/work/log/gate-value-container-load/run-tests-*; do
    [ -d "$candidate" ] || continue
    value_container_run="$candidate"
done
if [ -z "$value_container_run" ]; then
    echo "SWEEP SKIP value_container_load_ir: no work/log/gate-value-container-load run (run ./work/gates.sh --only value-container-load first)"
    skip=$((skip + 1))
else
    cp -R "$value_container_run/." "$T/value_container_load_ir/"
    python3 - "$T/value_container_load_ir" <<'PY'
import pathlib, re, sys
root = pathlib.Path(sys.argv[1])
ir_path = root / "t_zfn-value-container-two-reads.pre.ll"
lines = ir_path.read_text(errors="replace").splitlines(True)
worker = re.compile(r"^define [^\n]*@zfn-value-container-two-reads\.worker\([^\n]*\{$")
start = next((index for index, line in enumerate(lines) if worker.match(line)), None)
if start is None:
    sys.exit("missing the value-container pin's worker define line")
body_start = start + 1
end = next((index for index in range(body_start, len(lines)) if lines[index] == "}\n"), None)
if end is None:
    sys.exit("the value-container pin's worker body never closes")
allocas = {
    match.group(1)
    for line in lines[body_start:end]
    if (match := re.match(r"^\s*(%[-A-Za-z$._0-9]+)\s*=\s*alloca\b", line)) is not None
}
if not allocas:
    sys.exit("the pin's worker declares no alloca")
for index in range(body_start, end):
    load = re.match(r"^\s*(%[-A-Za-z$._0-9]+)\s*=\s*load\b[^\n]*,\s*ptr\s+(%[-A-Za-z$._0-9]+)", lines[index])
    if load is None or load.group(2) not in allocas:
        continue
    duplicate = lines[index].replace(load.group(1), "%999", 1)
    lines.insert(index + 1, duplicate)
    ir_path.write_text("".join(lines))
    break
else:
    sys.exit("the value-container pin no longer loads through the container alloca")
PY
    expect_red value_container_load_ir 'carries 2 loads' \
        python3 "$TOOLS/check-value-container-load.py" "$T/value_container_load_ir"
fi

# Value-container load placement, frame gear: the framed pin's slot is a frame field whose pointer
# is rebuilt per use, so the duplicate is a second load through a `getelementptr` of the container
# field. Same run directory, same regression, and the gate must name the frame field it counted.
prepare value_container_load_ir_frame
if [ -z "$value_container_run" ]; then
    echo "SWEEP SKIP value_container_load_ir_frame: no work/log/gate-value-container-load run (run ./work/gates.sh --only value-container-load first)"
    skip=$((skip + 1))
else
    cp -R "$value_container_run/." "$T/value_container_load_ir_frame/"
    python3 - "$T/value_container_load_ir_frame" "$PROJ_ROOT/work/tools/lib" <<'PY'
import pathlib, sys
sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[2])
import ir_facts
root = pathlib.Path(sys.argv[1])
case = "zfn-value-container-frame-two-reads"
ir_path = root / f"t_{case}.pre.ll"
text = ir_path.read_text(errors="replace")
body = ir_facts.function_body(text, f"{case}.worker")
if body is None:
    sys.exit("missing the frame pin's worker body")
fields = ir_facts.field_access(body)
container = [field for field, (stores, _) in fields.items() if len(stores) >= 2]
if len(container) != 1:
    sys.exit(f"expected one multi-delivery frame field, found {sorted(container)}")
field = container[0]
slot_pointers = {
    result for result, index in ir_facts.frame_fields(body)[1].items() if index == field
}
lines = text.splitlines(True)
body_line = text[: text.index(body)].count("\n")
for index in range(body_line, len(lines)):
    load = ir_facts.LOAD.match(lines[index])
    if load is None or load.group(2) not in slot_pointers:
        continue
    lines.insert(index + 1, lines[index].replace(load.group(1), "%999", 1))
    ir_path.write_text("".join(lines))
    break
else:
    sys.exit("the frame pin no longer loads through the container field")
PY
    expect_red value_container_load_ir_frame 'frame field [0-9]+ carries 2 loads' \
        python3 "$TOOLS/check-value-container-load.py" "$T/value_container_load_ir_frame"
fi

# Value-container cleanup entry: the gate's cleanup branch requires exactly one container load in
# the cancel guard's target subtree and that it stands at the target block. Duplicate the entry load
# inside that subtree; the gate must report the second load rather than accept the shape.
prepare value_container_load_cleanup
if [ -z "$value_container_run" ]; then
    echo "SWEEP SKIP value_container_load_cleanup: no work/log/gate-value-container-load run (run ./work/gates.sh --only value-container-load first)"
    skip=$((skip + 1))
else
    cp -R "$value_container_run/." "$T/value_container_load_cleanup/"
    python3 - "$T/value_container_load_cleanup" "$PROJ_ROOT/work/tools/lib" <<'PY'
import pathlib, sys
sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[2])
import ir_facts
root = pathlib.Path(sys.argv[1])
case = "cancel-cleanup-value-container-two-reads"
ir_path = root / f"t_{case}.pre.ll"
text = ir_path.read_text(errors="replace")
body = ir_facts.function_body(text, f"{case}.worker")
if body is None:
    sys.exit("missing the cleanup pin's worker body")
targets = ir_facts.cancel_guard_targets(body)
if not targets:
    sys.exit("the cleanup pin has no cancel guard target")
fields = ir_facts.field_access(body)
containers = [field for field, (stores, _) in fields.items() if len(stores) >= 2]
if len(containers) != 1:
    sys.exit(f"expected one multi-delivery frame field, found {sorted(containers)}")
field = containers[0]
slot_pointers = {result for result, index in ir_facts.frame_fields(body)[1].items() if index == field}
lines = text.splitlines(True)
body_line = text[: text.index(body)].count("\n")
labels = {f"{target}:" for target in targets}
for index in range(body_line, len(lines)):
    if lines[index].strip() not in labels:
        continue
    for cursor in range(index + 1, len(lines)):
        if lines[cursor].strip().endswith(":"):
            break
        load = ir_facts.LOAD.match(lines[cursor])
        if load is None or load.group(2) not in slot_pointers:
            continue
        lines.insert(cursor + 1, lines[cursor])
        ir_path.write_text("".join(lines))
        break
    else:
        continue
    break
else:
    sys.exit("the cleanup target block no longer holds the container load")
PY
    expect_red value_container_load_cleanup 'the cleanup subtree carries 2 container loads' \
        python3 "$TOOLS/check-value-container-load.py" "$T/value_container_load_cleanup"
fi

# Value-container cleanup refusal: a container defined inside the cleanup must not get an entry
# load. Move one of its arm loads to the cancel guard's target block; the gate must report the load
# at the entry rather than accept it.
prepare value_container_load_cleanup_refused
if [ -z "$value_container_run" ]; then
    echo "SWEEP SKIP value_container_load_cleanup_refused: no work/log/gate-value-container-load run (run ./work/gates.sh --only value-container-load first)"
    skip=$((skip + 1))
else
    cp -R "$value_container_run/." "$T/value_container_load_cleanup_refused/"
    python3 - "$T/value_container_load_cleanup_refused" "$PROJ_ROOT/work/tools/lib" <<'PY'
import pathlib, re, sys
sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[2])
import ir_facts
root = pathlib.Path(sys.argv[1])
case = "cancel-cleanup-value-container-inner-delivery"
ir_path = root / f"t_{case}.pre.ll"
text = ir_path.read_text(errors="replace")
body = ir_facts.function_body(text, f"{case}.worker")
if body is None:
    sys.exit("missing the inner-delivery pin's worker body")
targets = ir_facts.cancel_guard_targets(body)
if not targets:
    sys.exit("the inner-delivery pin has no cancel guard target")
allocas = set(re.findall(r"^\s*(%[-A-Za-z$._0-9]+)\s*=\s*alloca\b", body, re.MULTILINE))
lines = text.splitlines(True)
body_line = text[: text.index(body)].count("\n")
labels = {f"{target}:" for target in targets}
for index in range(body_line, len(lines)):
    load = ir_facts.LOAD.match(lines[index])
    if load is None or load.group(2) not in allocas:
        continue
    moved = lines.pop(index)
    target_line = next((at for at in range(body_line, len(lines)) if lines[at].strip() in labels), None)
    if target_line is None:
        sys.exit("the cancel target block disappeared while moving the arm load")
    lines.insert(target_line + 1, moved)
    ir_path.write_text("".join(lines))
    break
else:
    sys.exit("the inner-delivery pin no longer loads through an alloca")
PY
    expect_red value_container_load_cleanup_refused 'stands at the cleanup entry' \
        python3 "$TOOLS/check-value-container-load.py" "$T/value_container_load_cleanup_refused"
fi

# Alloc load forwarding: the gate's subject is the number of loads through the one-store local, so a
# second load is the regression it must catch. The run directory is the gate's own (a prior
# `./work/gates.sh --only alloc-load` run).
prepare alloc_load_ir
alloc_run=""
for candidate in "$PROJ_ROOT"/work/log/gate-alloc-load/run-tests-*; do
    [ -d "$candidate" ] || continue
    alloc_run="$candidate"
done
if [ -z "$alloc_run" ]; then
    echo "SWEEP SKIP alloc_load_ir: no work/log/gate-alloc-load run (run ./work/gates.sh --only alloc-load first)"
    skip=$((skip + 1))
else
    cp -R "$alloc_run/." "$T/alloc_load_ir/"
    python3 - "$T/alloc_load_ir" <<'PY'
import pathlib, re, sys
root = pathlib.Path(sys.argv[1])
ir_path = root / "t_alloc-two-reads-same-segment.pre.ll"
lines = ir_path.read_text(errors="replace").splitlines(True)
worker = re.compile(r"^define [^\n]*@alloc-two-reads-same-segment\.worker\([^\n]*\{$")
start = next((index for index, line in enumerate(lines) if worker.match(line)), None)
if start is None:
    sys.exit("missing the alloc pin's worker define line")
body_start = start + 1
end = next((index for index in range(body_start, len(lines)) if lines[index] == "}\n"), None)
if end is None:
    sys.exit("the alloc pin's worker body never closes")
allocas = {
    match.group(1)
    for line in lines[body_start:end]
    if (match := re.match(r"^\s*(%[-A-Za-z$._0-9]+)\s*=\s*alloca\b", line)) is not None
}
if not allocas:
    sys.exit("the pin's worker declares no alloca")
for index in range(body_start, end):
    load = re.match(r"^\s*(%[-A-Za-z$._0-9]+)\s*=\s*load\b[^\n]*,\s*ptr\s+(%[-A-Za-z$._0-9]+)", lines[index])
    if load is None or load.group(2) not in allocas:
        continue
    duplicate = lines[index].replace(load.group(1), "%999", 1)
    lines.insert(index + 1, duplicate)
    ir_path.write_text("".join(lines))
    break
else:
    sys.exit("the alloc pin no longer loads through the local alloca")
PY
    expect_red alloc_load_ir 'carries 2 loads' \
        python3 "$TOOLS/check-alloc-load.py" "$T/alloc_load_ir"
fi

echo "sweep: pass=$pass fail=$fail skip=$skip"
# The doctored copies are session scratch, not an archive. A green sweep keeps only the verdicts and
# the failing output it printed; the pin-run copies are whole gate run directories (hundreds of
# megabytes each), and leaving them pushed `work/tmp` over its contract budget, which the `work-tree`
# gate then reported red on the next pool run. A red sweep keeps every copy, so the failure can be
# inspected without re-running the case.
if [ "$fail" -eq 0 ]; then
    for entry in "$T"/*; do
        [ -d "$entry" ] || continue
        rm -rf "$entry"
    done
fi
exit $((fail > 0))
