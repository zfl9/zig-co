"""Gate tests for gates that take a path into the lowered pass or a scratch corpus."""

from __future__ import annotations

from fixtures import Fixtures
from runner import ExpectGreen, ExpectRed, case


def _files(ctx: Fixtures, files: dict[str, str]) -> None:
    for relative, text in files.items():
        ctx.write(relative, text)


def _lowered_append(ctx: Fixtures, text: str) -> object:
    root = ctx.clone_pass()
    ctx.append(root / "z_lowering.zig", text)
    return root


def _lowered_replace(ctx: Fixtures, relative: str, old: str, new: str) -> object:
    root = ctx.clone_pass()
    ctx.replace_once(root / relative, old, new)
    return root


def _copied_replace(ctx: Fixtures, relative: str, old: str, new: str) -> object:
    path = ctx.copy_repo(relative)
    ctx.replace_once(path, old, new)
    return path


# 1. borrow-lifetimes and optional-unwrap cases.

@case
def borrow(ctx: Fixtures):
    root = _lowered_append(ctx, "\nconst stolen_handle = body_handle.get();\n")
    return ExpectRed("bound_get CHECK", ctx.gate("check-borrow-lifetimes.py", root / "z_lowering.zig"))


@case
def borrow_slice(ctx: Fixtures):
    root = _lowered_append(ctx, """
fn borrow_slice_probe(sema: *Sema) void {
    const slice = sema.air_extra.items[0..1];
    _ = sema.addExtra(Air.Block{ .body_len = 0 });
    _ = slice[0];
}
""")
    return ExpectRed("use_after_growth CHECK",
                     ctx.gate("check-borrow-lifetimes.py", root / "z_lowering.zig"))


@case
def slice_return_direct(ctx: Fixtures):
    root = _lowered_append(ctx, """
fn slice_return_direct_probe(sema: *Sema) []const Air.Inst.Index {
    return sema.air_extra.items[0..0];
}
""")
    return ExpectRed("slice_return CHECK!",
                     ctx.gate("check-borrow-lifetimes.py", root / "z_lowering.zig"))


@case
def slice_return_indirect(ctx: Fixtures):
    root = _lowered_append(ctx, """
fn slice_return_indirect_probe() []const Air.Inst.Index {
    return some_helper();
}
""")
    return ExpectRed("slice_return CHECK!",
                     ctx.gate("check-borrow-lifetimes.py", root / "z_lowering.zig"))


@case
def slice_return_owned(ctx: Fixtures):
    root = _lowered_append(ctx, """
const SliceReturnOwnedProbe = struct {
    items: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
    fn all(self: *const @This()) []const Air.Inst.Index {
        return self.items.items;
    }
};
""")
    return ExpectGreen(ctx.gate("check-borrow-lifetimes.py", root / "z_lowering.zig"))


@case
def slice_return_owned_map(ctx: Fixtures):
    root = _lowered_append(ctx, """
const SliceReturnOwnedMapProbe = struct {
    map: std.AutoHashMapUnmanaged(Air.Inst.Index, std.ArrayListUnmanaged(Air.Inst.Index)) = .empty,
    fn view(self: *const @This(), key: Air.Inst.Index) ?[]const Air.Inst.Index {
        const readers = self.map.get(key) orelse return null;
        return readers.items;
    }
};
""")
    return ExpectGreen(ctx.gate("check-borrow-lifetimes.py", root / "z_lowering.zig"))


@case
def slice_return_owned_map_utf8(ctx: Fixtures):
    text = (
        "\n// caf" + chr(0xE9) + " non-ASCII comment: spans after it are still byte offsets.\n"
        "const SliceReturnOwnedMapUtf8Probe = struct {\n"
        "    map: std.AutoHashMapUnmanaged(Air.Inst.Index, std.ArrayListUnmanaged(Air.Inst.Index)) = .empty,\n"
        "    fn view(self: *const @This(), key: Air.Inst.Index) ?[]const Air.Inst.Index {\n"
        "        const readers = self.map.get(key) orelse return null;\n"
        "        return readers.items;\n"
        "    }\n"
        "};\n"
    )
    root = _lowered_append(ctx, text)
    return ExpectGreen(ctx.gate("check-borrow-lifetimes.py", root / "z_lowering.zig"))


@case
def slice_return_map_shadow(ctx: Fixtures):
    root = _lowered_append(ctx, """
const SliceReturnMapShadowProbe = struct {
    map: std.AutoHashMapUnmanaged(Air.Inst.Index, std.ArrayListUnmanaged(Air.Inst.Index)) = .empty,
    other_items: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
    fn view(self: *const @This(), key: Air.Inst.Index, flag: bool) ?[]const Air.Inst.Index {
        if (flag) {
            const readers = self.map.get(key) orelse return null;
            _ = readers.items.len;
        }
        const readers = self.other_items;
        return readers.items;
    }
};
""")
    return ExpectRed("slice_return CHECK!",
                     ctx.gate("check-borrow-lifetimes.py", root / "z_lowering.zig"))


@case
def slice_return_map_var(ctx: Fixtures):
    root = _lowered_append(ctx, """
const SliceReturnMapVarProbe = struct {
    map: std.AutoHashMapUnmanaged(Air.Inst.Index, std.ArrayListUnmanaged(Air.Inst.Index)) = .empty,
    fn view(self: *const @This(), key: Air.Inst.Index) ?[]const Air.Inst.Index {
        var readers = self.map.get(key) orelse return null;
        return readers.items;
    }
};
""")
    return ExpectRed("slice_return CHECK!",
                     ctx.gate("check-borrow-lifetimes.py", root / "z_lowering.zig"))


@case
def slice_return_map_mutated(ctx: Fixtures):
    root = _lowered_append(ctx, """
const SliceReturnMapMutatedProbe = struct {
    map: std.AutoHashMapUnmanaged(Air.Inst.Index, std.ArrayListUnmanaged(Air.Inst.Index)) = .empty,
    fn view(self: *@This(), key: Air.Inst.Index) ?[]const Air.Inst.Index {
        const readers = self.map.getPtr(key) orelse return null;
        self.map.put(key, .empty) catch {};
        return readers.items;
    }
};
""")
    return ExpectRed("slice_return CHECK!",
                     ctx.gate("check-borrow-lifetimes.py", root / "z_lowering.zig"))


@case
def slice_return_map_ensure_capacity(ctx: Fixtures):
    root = _lowered_append(ctx, """
const SliceReturnMapEnsureCapacityProbe = struct {
    map: std.AutoHashMapUnmanaged(Air.Inst.Index, std.ArrayListUnmanaged(Air.Inst.Index)) = .empty,
    fn view(self: *@This(), key: Air.Inst.Index) ?[]const Air.Inst.Index {
        const readers = self.map.getPtr(key) orelse return null;
        self.map.ensureUnusedCapacity(std.heap.page_allocator, 1) catch {};
        return readers.items;
    }
};
""")
    return ExpectRed("slice_return CHECK!",
                     ctx.gate("check-borrow-lifetimes.py", root / "z_lowering.zig"))


@case
def slice_return_map_put_assume_capacity(ctx: Fixtures):
    root = _lowered_append(ctx, """
const SliceReturnMapPutAssumeCapacityProbe = struct {
    map: std.AutoHashMapUnmanaged(Air.Inst.Index, std.ArrayListUnmanaged(Air.Inst.Index)) = .empty,
    fn view(self: *@This(), key: Air.Inst.Index) ?[]const Air.Inst.Index {
        const readers = self.map.getPtr(key) orelse return null;
        self.map.putAssumeCapacity(key, .empty);
        return readers.items;
    }
};
""")
    return ExpectRed("slice_return CHECK!",
                     ctx.gate("check-borrow-lifetimes.py", root / "z_lowering.zig"))


@case
def slice_return_foreign_map(ctx: Fixtures):
    root = _lowered_append(ctx, """
const SliceReturnForeignMapOwned = struct {
    map: std.AutoHashMapUnmanaged(Air.Inst.Index, std.ArrayListUnmanaged(Air.Inst.Index)) = .empty,
};
const SliceReturnForeignMapProbe = struct {
    other: SliceReturnForeignMapOwned,
    fn view(self: *const @This(), key: Air.Inst.Index) ?[]const Air.Inst.Index {
        const readers = self.other.map.get(key) orelse return null;
        return readers.items;
    }
};
""")
    return ExpectRed("slice_return CHECK!",
                     ctx.gate("check-borrow-lifetimes.py", root / "z_lowering.zig"))


@case
def slice_return_foreign_field(ctx: Fixtures):
    root = _lowered_append(ctx, """
const SliceReturnForeignOwned = struct {
    items: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
};
const SliceReturnForeignBorrowedItems = struct {
    items: []const Air.Inst.Index,
};
const SliceReturnForeignBorrowed = struct {
    items: SliceReturnForeignBorrowedItems,
    fn view(self: *const @This()) []const Air.Inst.Index {
        return self.items.items;
    }
};
""")
    return ExpectRed("slice_return CHECK!",
                     ctx.gate("check-borrow-lifetimes.py", root / "z_lowering.zig"))


@case
def slice_return_anonymous_foreign_field(ctx: Fixtures):
    root = _lowered_append(ctx, """
items: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
fn anonymous_slice_return_probe() type {
    return struct {
        items: []const Air.Inst.Index,
        fn view(self: *const @This()) []const Air.Inst.Index {
            return self.items.items;
        }
    };
}
""")
    return ExpectRed("slice_return CHECK!",
                     ctx.gate("check-borrow-lifetimes.py", root / "z_lowering.zig"))


@case
def slice_return_anonymous_owned(ctx: Fixtures):
    root = _lowered_append(ctx, """
fn anonymous_slice_return_owned_probe() type {
    return struct {
        items: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
        fn view(self: *const @This()) []const Air.Inst.Index {
            return self.items.items;
        }
    };
}
""")
    return ExpectGreen(ctx.gate("check-borrow-lifetimes.py", root / "z_lowering.zig"))


@case
def borrow_view(ctx: Fixtures):
    root = _lowered_append(ctx, """
fn borrow_view_probe(sema: *Sema) void {
    const view = airOf(sema);
    _ = sema.addExtra(Air.Block{ .body_len = 0 });
    _ = view.extraData(Air.Block, 0);
}
""")
    return ExpectRed("use_after_growth CHECK",
                     ctx.gate("check-borrow-lifetimes.py", root / "z_lowering.zig"))


@case
def borrow_map(ctx: Fixtures):
    root = _lowered_append(ctx, """
fn borrow_map_probe(map: *std.AutoHashMapUnmanaged(u32, u32)) void {
    var it = map.valueIterator();
    while (it.next()) |value| {
        map.put(0, 0) catch return;
        _ = value;
    }
}
""")
    return ExpectRed("map_mutation CHECK",
                     ctx.gate("check-borrow-lifetimes.py", root / "z_lowering.zig"))


@case
def borrow_slab(ctx: Fixtures):
    root = _lowered_append(ctx, """
fn borrow_slab_probe(list: *std.ArrayListUnmanaged(u32)) void {
    const items = list.items;
    list.append(std.heap.page_allocator, 0) catch return;
    _ = items;
}
""")
    return ExpectRed("slab_mutation CHECK",
                     ctx.gate("check-borrow-lifetimes.py", root / "z_lowering.zig"))


@case
def borrow_slab_range(ctx: Fixtures):
    root = _lowered_append(ctx, """
fn borrow_slab_range_probe(list: *std.ArrayListUnmanaged(u32)) void {
    for (list.items) |item| {
        list.append(std.heap.page_allocator, item) catch return;
    }
}
""")
    return ExpectRed("slab_range_mutation CHECK",
                     ctx.gate("check-borrow-lifetimes.py", root / "z_lowering.zig"))


@case
def borrow_map_else(ctx: Fixtures):
    root = _lowered_append(ctx, """
fn borrow_map_else_probe(map: *std.AutoHashMapUnmanaged(u32, u32)) void {
    var it = map.valueIterator();
    while (it.next()) |value| {
        _ = value;
    } else {
        map.put(0, 0) catch return;
    }
}
""")
    return ExpectGreen(ctx.gate("check-borrow-lifetimes.py", root / "z_lowering.zig"))


@case
def unwrap(ctx: Fixtures):
    root = _lowered_append(ctx, """
fn unwrap_probe(optional: ?u32) u32 {
    return optional.?;
}
""")
    return ExpectRed("optional_unwraps=1",
                     ctx.gate("check-optional-unwraps.py", "--facade", root / "z_lowering.zig"))


@case
def unreachable_spelling(ctx: Fixtures):
    root = _lowered_append(ctx, """
fn unreachable_probe() noreturn {
    unreachable;
}
""")
    return ExpectRed("unreachable=1",
                     ctx.gate("check-optional-unwraps.py", "--facade", root / "z_lowering.zig"))


@case
def eager_abi_query(ctx: Fixtures):
    root = _lowered_append(ctx, """
fn eager_abi_probe(ty: Type, zcu: *const Zcu) void {
    _ = ty.abiAlignment(zcu);
}
""")
    return ExpectRed("eager_abi=1",
                     ctx.gate("check-optional-unwraps.py", "--facade", root / "z_lowering.zig"))


@case
def sema_abi_query(ctx: Fixtures):
    root = _lowered_append(ctx, """
fn sema_abi_probe(ty: Type, pt: Zcu.PerThread) Zcu.SemaError!void {
    _ = try ty.abiAlignmentSema(pt);
}
""")
    return ExpectGreen(ctx.gate("check-optional-unwraps.py", "--facade", root / "z_lowering.zig"))


@case
def eager_runtime_bits_query(ctx: Fixtures):
    root = _lowered_append(ctx, """
fn eager_runtime_bits_probe(ty: Type, zcu: *const Zcu) bool {
    return ty.hasRuntimeBits(zcu);
}
""")
    return ExpectRed("eager_runtime_bits=1",
                     ctx.gate("check-optional-unwraps.py", "--facade", root / "z_lowering.zig"))


@case
def sema_runtime_bits_query(ctx: Fixtures):
    root = _lowered_append(ctx, """
fn sema_runtime_bits_probe(ty: Type, pt: Zcu.PerThread) Zcu.SemaError!bool {
    return ty.hasRuntimeBitsSema(pt);
}
""")
    return ExpectGreen(ctx.gate("check-optional-unwraps.py", "--facade", root / "z_lowering.zig"))


@case
def unwrap_in_test(ctx: Fixtures):
    root = _lowered_append(ctx, """
test "an unwrap inside a test declaration stays green" {
    const optional: ?u32 = 7;
    try std.testing.expectEqual(@as(u32, 7), optional.?);
}
""")
    return ExpectGreen(ctx.gate("check-optional-unwraps.py", "--facade", root / "z_lowering.zig"))


# 1d. tidy --unused-decls and --literal-check cases.

UNUSED_DECLS = """const std = @import("std");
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
"""

UNUSED_BOUNDARY = """const std = @import("std");
const live_table = 1;

fn test_only_helper() u32 {
    return live_table;
}

test "the only caller is the test" {
    try std.testing.expectEqual(@as(u32, 1), test_only_helper());
    _ = std;
}
"""

UNUSED_PROTOTYPE = """const std = @import("std");
extern fn called() void;
extern fn never_called() void;

export fn entry() void {
    called();
}

test "the entry point is reachable" {
    entry();
    _ = std;
}
"""

UNUSED_VISIBILITY = """const std = @import("std");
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
"""


def _tidy(ctx: Fixtures, mode: str, path: object, *extra: str):
    return ctx.gate("zig-tidy.py", mode, "--root", path, *extra)


@case
def unused_decls(ctx: Fixtures):
    path = ctx.write("probe.zig", UNUSED_DECLS)
    return ExpectRed("unused import unused_module", _tidy(ctx, "--unused-decls", path))


@case
def unused_decls_table(ctx: Fixtures):
    path = ctx.write("probe.zig", UNUSED_DECLS)
    return ExpectRed("unused declaration dead_table", _tidy(ctx, "--unused-decls", path))


@case
def unused_decls_chain(ctx: Fixtures):
    path = ctx.write("probe.zig", UNUSED_DECLS)
    return ExpectRed("unused declaration dead_helper", _tidy(ctx, "--unused-decls", path))


@case
def unused_decls_boundary(ctx: Fixtures):
    path = ctx.write("probe.zig", UNUSED_BOUNDARY)
    return ExpectGreen(_tidy(ctx, "--unused-decls", path))


@case
def unused_decls_prototype_dead(ctx: Fixtures):
    path = ctx.write("probe.zig", UNUSED_PROTOTYPE)
    return ExpectRed("unused declaration never_called", _tidy(ctx, "--unused-decls", path))


@case
def unused_decls_visibility(ctx: Fixtures):
    path = ctx.write("probe.zig", UNUSED_VISIBILITY)
    return ExpectGreen(_tidy(ctx, "--unused-decls", path))


@case
def literal_types(ctx: Fixtures):
    root = _lowered_replace(ctx, "z_lowering/AirWriter.zig",
                            "const AirWriter = @This();\n",
                            "const AirWriter = @This();\n\nconst lbl_probe: Storage = Storage{\n    .pc = 0,\n};\n")
    return ExpectRed("AirWriter.zig:[0-9]+: drop the redundant Storage .* lbl_probe",
                     _tidy(ctx, "--literal-check", root / "z_lowering"))


@case
def literal_keep(ctx: Fixtures):
    root = _lowered_replace(ctx, "z_lowering/AirWriter.zig",
                            "const AirWriter = @This();\n",
                            "const AirWriter = @This();\n\nconst lbl_keep = [_]u32{ 1, 2 };\n")
    return ExpectGreen(_tidy(ctx, "--literal-check", root / "z_lowering"))


@case
def source_layout(ctx: Fixtures):
    root = _lowered_replace(ctx, "z_lowering/AirWriter.zig",
                            "const alwaysAssert = FailureChannel.alwaysAssert;\n",
                            "const alwaysAssert = FailureChannel.alwaysAssert;\nconst layout_probe = 1;\n")
    return ExpectRed(r"layout_probe appears before the AirWriter @This\(\) alias", _tidy(ctx, "--check", root / "z_lowering"))


@case
def source_layout_clean(ctx: Fixtures):
    root = ctx.clone_pass()
    return ExpectGreen(_tidy(ctx, "--check", root / "z_lowering"))


@case
def source_layout_self_ref_gap(ctx: Fixtures):
    path = ctx.write(
        "probe.zig",
        "const T = @This();\n\nconst Between = u32;\n\nfield: u32 = 0,\n",
    )
    return ExpectRed(
        r"probe.zig:3: declaration Between sits between the @This\(\) alias of T and its field "
        r"block; move it after the fields",
        _tidy(ctx, "--check", path),
    )


@case
def source_layout_import_order(ctx: Fixtures):
    path = ctx.write(
        "probe.zig",
        "const T = @This();\n\nfield: u32 = 0,\n\nconst Late = @import(\"std\");\n",
    )
    return ExpectRed(
        r"probe.zig:5: import or alias Late appears after T",
        _tidy(ctx, "--check", path),
    )


@case
def source_layout_before_self_ref(ctx: Fixtures):
    path = ctx.write(
        "probe.zig",
        "const Before = u32;\n\nconst T = @This();\n\nfield: u32 = 0,\n",
    )
    return ExpectRed(
        r"probe.zig:1: declaration Before appears before the T @This\(\) alias",
        _tidy(ctx, "--check", path),
    )


@case
def source_layout_container_function_gap(ctx: Fixtures):
    path = ctx.write(
        "probe.zig",
        "const T = struct {\n"
        "    const T = @This();\n"
        "\n"
        "    fn method() void {}\n"
        "\n"
        "    field: u32 = 0,\n"
        "};\n",
    )
    return ExpectRed(
        r"probe.zig:4: declaration method sits between the @This\(\) alias of T and its field "
        r"block; move it after the fields",
        _tidy(ctx, "--check", path),
    )


@case
def source_layout_container_nested_gap(ctx: Fixtures):
    path = ctx.write(
        "probe.zig",
        "const Outer = struct {\n"
        "    const Outer = @This();\n"
        "\n"
        "    const Inner = struct { value: u8 = 0 };\n"
        "\n"
        "    field: u32 = 0,\n"
        "};\n",
    )
    return ExpectRed(
        r"probe.zig:4: declaration Inner sits between the @This\(\) alias of Outer and its field "
        r"block; move it after the fields",
        _tidy(ctx, "--check", path),
    )


MODULE_DOCS = {
    "module_doc_header": "//! Module doc.\n\nconst std = @import(\"std\");\n",
    "module_doc_header_missing": "//! Module doc.\nconst std = @import(\"std\");\n",
    "module_doc_header_ordinary_comment":
        "//! Module doc.\n// free note\nconst std = @import(\"std\");\n",
    "module_doc_header_declaration_doc":
        "//! Module doc.\n\n/// The module's main type.\nconst T = struct {\n    value: u8,\n};\n",
    "module_doc_header_root_field":
        "//! Corresponds to something that Zig source code can `@import`.\n\n"
        "/// The root directory of the module.\nroot: u8,\n",
}

MODULE_DOC_EXPECT = {
    "module_doc_header": None,
    "module_doc_header_missing": "one blank line after the module doc header",
    "module_doc_header_ordinary_comment":
        "an ordinary comment between the doc and the first entity",
    "module_doc_header_declaration_doc": None,
    "module_doc_header_root_field": None,
}

for _name, _text in MODULE_DOCS.items():
    _pattern = MODULE_DOC_EXPECT[_name]
    def _module_doc(ctx: Fixtures, text: str = _text, pattern: str | None = _pattern):
        path = ctx.write("probe.zig", text)
        command = _tidy(ctx, "--blank-lines", path, "--check", "-v")
        return ExpectGreen(command) if pattern is None else ExpectRed(pattern, command)
    case(name=_name)(_module_doc)


IMPORT_PROBES = {
    "import_block_local_import": (
        "const std = @import(\"std\");\n\nfn helper() void {\n"
        "    const local = @import(\"local.zig\");\n    _ = local;\n}\n", None),
    "import_block_test_import": (
        "//! Module doc.\n\npub const lowerFnBody = @import(\"Pass.zig\").lowerFnBody;\n\n"
        "test {\n    _ = @import(\"Other.zig\");\n}\n", None),
    "import_alias_derived": (
        "const std = @import(\"std\");\nconst alias = std;\nconst mem = std.mem;\n"
        "const builtin = std.builtin;\nconst builtin_type = builtin.Type;\n"
        "const debug = std.debug.assert;\nconst options = std.Build.InstallDirectoryOptions;\n", None),
    "import_alias_forward_ref": (
        "const deep = builtin.Type;\nconst builtin = std.builtin;\nconst alias = std;\n"
        "const std = @import(\"std\");\n", None),
    "import_alias_nonimport_root": (
        "const std = @import(\"std\");\nconst value = holder.field;\n",
        "one blank line between std and value"),
    "import_block_dense": (
        "const std = @import(\"std\");\n\nconst mem = std.mem;\n",
        "one blank line between std and mem"),
    "import_alias_dotted_boundary": (
        "const std = @import(\"std\");\nconst mem = std.mem;\nconst builtin = std.builtin;\n"
        "const builtin_type = builtin.Type;\nconst debug = std.debug.assert;\n"
        "const options = std.Build.InstallDirectoryOptions;\nconst ordinary = 1;\n",
        "one blank line between options and ordinary"),
    "import_dotted_value": (
        "const std = @import(\"std\");\nconst Foo = @import(\"foo.zig\").Foo;\n", None),
    "import_nested_body_import": (
        "const std = @import(\"std\");\nconst Wrapper = struct {\n"
        "    const inner = @import(\"std\");\n};\n",
        "one blank line between std and Wrapper"),
    "import_test_body_import": (
        "const std = @import(\"std\");\ntest {\n    _ = @import(\"std\");\n}\n",
        "one blank line between std and <anonymous>"),
}

for _name, (_text, _pattern) in IMPORT_PROBES.items():
    def _import_probe(ctx: Fixtures, text: str = _text, pattern: str | None = _pattern):
        path = ctx.write("probe.zig", text)
        command = _tidy(ctx, "--blank-lines", path, "--check", "-v")
        return ExpectGreen(command) if pattern is None else ExpectRed(pattern, command)
    case(name=_name)(_import_probe)


@case
def test_registration(ctx: Fixtures):
    root = _lowered_replace(ctx, "z_lowering.zig",
                            '    _ = @import("z_lowering/AirWriter.zig");\n', "")
    return ExpectRed("z_lowering/AirWriter.zig is not imported by the facade test block",
                     ctx.gate("check-test-registration.py", "--facade", root / "z_lowering.zig"))


# 2. air-data lockstep cases.

AIR_DATA_REPLACES = {
    "airdata": ("z_lowering/InstSchema.zig",
                ".{ .tag = .alloc, .data_form = .ty },", ".{ .tag = .alloc, .data_form = .bin_op },",
                "InstSchema says"),
    "airdata_cited": ("z_lowering/InstSchema.zig",
                      ".{ .tag = .neg_optimized, .data_form = .un_op }, // writer: addUnOp shared with neg, Sema.zig",
                      ".{ .tag = .neg_optimized, .data_form = .un_op },", "carries no writer citation"),
    "airdata_form": ("z_lowering/Operands.zig",
                     ".un_op => walker.visitMemberOperands(&data.un_op, mode, ctx),",
                     ".un_op => walker.visitMemberOperands(&data.bin_op, mode, ctx),",
                     "operand walk reads bin_op"),
    "airdata_raw": ("z_lowering/TaskDrive.zig",
                    "    const drive_input = InstView.payloadAs(sema, z_inst, .ty_pl_bin);",
                    "    const drive_input = AirView.headerOf(sema, Air.Bin, z_inst, InstView.dataAs(sema, z_inst, .ty_pl).payload).data;",
                    "reads Bin with the raw helper"),
    "airdata_unmodeled": ("z_lowering/TaskDrive.zig",
                          "    const drive_input = InstView.payloadAs(sema, z_inst, .ty_pl_bin);",
                          "    const drive_input = InstView.payloadAs(sema, z_inst, .ty_pl_bin);\n"
                          "    _ = AirView.headerOf(sema, Air.ShuffleOneMask, z_inst, 0);",
                          "no payload form models it"),
    "airdata_append_literal": ("z_lowering/TaskDrive.zig",
                               "    const terminal_block_inst = try writer.appendInst(.{ .tag = .block, .data = .{ .ty_pl = .{",
                               "    const terminal_block_inst = try writer.appendInst(.{ .tag = .block, .data = .{ .pl_op = .{",
                               "appends block with data pl_op, schema names ty_pl"),
    "airdata_extra": ("z_lowering/TaskSpawn.zig",
                      "        try site.init_args.appendSlice(zcu.gpa, spawn.init_args.get());",
                      "        try site.init_args.appendSlice(zcu.gpa, @as([]const Air.Inst.Ref, @ptrCast(sema.air_extra.items[spawn.init_args.off..][0..init_args_len])));",
                      "takes a slice of air_extra"),
    "airdata_extra_alias": ("z_lowering/TaskDrive.zig",
                            "    const drive_input = InstView.payloadAs(sema, z_inst, .ty_pl_bin);",
                            "    const drive_input = InstView.payloadAs(sema, z_inst, .ty_pl_bin);\n"
                            "    const leaked_words = sema.air_extra.items;\n"
                            "    if (leaked_words.len != 0 and leaked_words[0] == 0) return error.OutOfMemory;",
                            "takes air_extra"),
    "airdata_extra_length": ("z_lowering/TaskDrive.zig",
                             "    const drive_input = InstView.payloadAs(sema, z_inst, .ty_pl_bin);",
                             "    const drive_input = InstView.payloadAs(sema, z_inst, .ty_pl_bin);\n"
                             "    if (sema.air_extra.items.len == 0) return error.OutOfMemory;",
                             None),
    "airdata_extra_stale": ("z_lowering/AirChecks.zig",
                            "    const extra_items = sema.air_extra.items;",
                            "    const extra_items: []const u32 = &.{};", "no longer takes air_extra"),
    "airdata_switch": ("z_lowering/Emitter.zig",
                       "    const switch_payload = InstView.payloadAs(self.sema, inst, .pl_op_switch);",
                       "    const switch_payload = InstView.payloadAs(self.sema, inst, .pl_op_switch);\n"
                       "    const raw_switch = AirView.airOf(self.sema).unwrapSwitch(inst);\n    _ = raw_switch;",
                       "reads switch cases with unwrapSwitch"),
    "airdata_data": ("z_lowering/CallSites.zig",
                     "                const operand = InstView.dataAs(sema, user, .un_op);",
                     "                const operand = sema.air_instructions.items(.data)[@intFromEnum(user)].un_op;",
                     "takes air_instructions' data column"),
    "airdata_writer": ("z_lowering/BodyPrologue.zig",
                       "    InstWriter.setTag(self.sema, inst, .dbg_var_ptr);",
                       "    AirWriter.setTag(self.sema, inst, .dbg_var_ptr);",
                       "setTag\\(\\) is a writer primitive"),
    "airdata_dependency": ("z_lowering/AirView.zig",
                           'const FailureChannel = @import("./FailureChannel.zig");',
                           'const InstView = @import("./InstView.zig");\n'
                           'const FailureChannel = @import("./FailureChannel.zig");',
                           "AirView.zig imports InstView.zig"),
    "airdata_extra_write_stale": ("z_lowering/TaskSpawn.zig",
                                   "        AirWriter.setExtraWord(sema, size_arg, @intFromEnum(total_ref));\n"
                                   "        // The alignment the allocation must satisfy (see `SpawnSite.alloc_align`), backfilled into\n"
                                   "        // the Sema placeholder like the total.\n"
                                   "        const alloc_align_ref = try pt.intRef(usize_ty, site.alloc_align);\n"
                                   "        AirWriter.setExtraWord(sema, align_arg, @intFromEnum(alloc_align_ref));",
                                   "        _ = size_arg;\n"
                                   "        // The alignment the allocation must satisfy (see `SpawnSite.alloc_align`), backfilled into\n"
                                   "        // the Sema placeholder like the total.\n"
                                   "        const alloc_align_ref = try pt.intRef(usize_ty, site.alloc_align);\n"
                                   "        _ = align_arg;",
                                   "no longer writes an extra word"),
}

for _name, (_relative, _old, _new, _pattern) in AIR_DATA_REPLACES.items():
    def _air_data(ctx: Fixtures, relative: str = _relative, old: str = _old,
                  new: str = _new, pattern: str | None = _pattern):
        root = _lowered_replace(ctx, relative, old, new)
        command = ctx.gate("check-air-data-lockstep.py", root / "z_lowering.zig",
                           ctx.repo / "src/Air.zig")
        return ExpectGreen(command) if pattern is None else ExpectRed(pattern, command)
    case(name=_name)(_air_data)


@case
def airdata_data_raw(ctx: Fixtures):
    root = _lowered_replace(
        ctx, "z_lowering/InstView.zig", "fn rawData(self: InstView) Air.Inst.Data {",
        "fn dataProbe(self: InstView) Air.Inst.Data {\n"
        "    return self.sema.air_instructions.items(.data)[@intFromEnum(self.inst)];\n}\n\n"
        "fn rawData(self: InstView) Air.Inst.Data {")
    return ExpectGreen(ctx.gate("check-air-data-lockstep.py", root / "z_lowering.zig",
                                ctx.repo / "src/Air.zig"))


# 3-7. walk, body containers, tag placement, ZIR and glossary cases.

@case
def walk(ctx: Fixtures):
    root = _lowered_replace(ctx, "z_lowering/Operands.zig",
                            "                .ty_op => walker.visitMemberOperands(&data.ty_op, mode, ctx),\n",
                            "                .ty_op => identity(mode),\n")
    return ExpectRed("skips form ty_op .*liveness reads operands",
                     ctx.gate("check-walk-lockstep.py", root / "z_lowering.zig",
                              ctx.repo / "src/Air.zig", ctx.repo / "src/Air/Liveness.zig",
                              ctx.repo / "src/Sema.zig"))


@case
def walk_record(ctx: Fixtures):
    root = _lowered_replace(
        ctx, "z_lowering/Operands.zig",
        ".ty_pl_vector_cmp => return walker.visitFixedRefs(idx, walker.tyPl(idx).payload, Air.VectorCmp, mode, ctx),",
        ".ty_pl_vector_cmp => return walker.visitFixedRefs(idx, walker.tyPl(idx).payload, Air.Bin, mode, ctx),")
    return ExpectRed("ty_pl_vector_cmp: extra arm names Bin, VectorCmp requires VectorCmp",
                     ctx.gate("check-walk-lockstep.py", root / "z_lowering.zig",
                              ctx.repo / "src/Air.zig", ctx.repo / "src/Air/Liveness.zig",
                              ctx.repo / "src/Sema.zig"))


@case
def body(ctx: Fixtures):
    root = _lowered_replace(ctx, "z_lowering/TagSets.zig",
                            "    .loop_switch_br, .dbg_inline_block,\n};",
                            "    .loop_switch_br,\n};")
    return ExpectRed("TagSets.body_host adds more than the z_call cleanup host: dbg_inline_block",
                     ctx.gate("check-body-container-lockstep.py", "--file", root / "z_lowering.zig"))


@case
def instloc(ctx: Fixtures):
    root = ctx.clone_pass()
    ctx.replace_once(root / "z_lowering/InstLoc.zig",
                     "        .z_call => {\n            const body = InstView.payloadAs(sema, inst, .ty_pl_z_call).cleanup orelse return null;",
                     "        .z_task => {\n            const body = InstView.payloadAs(sema, inst, .ty_pl_z_call).cleanup orelse return null;")
    return ExpectRed("locateNextExpansionRec does not reach: z_call",
                     ctx.gate("check-body-container-lockstep.py", "--file", root / "z_lowering.zig"))


@case
def order_recording(ctx: Fixtures):
    old = """            .block, .dbg_inline_block, .loop => {
                // Every source container with a block-parameter join has the same shape here: the"""
    new = """            .block => {
                try self.recordMember(body_id, inst, &previous);
            },
            .dbg_inline_block, .loop => {
                // Every source container with a block-parameter join has the same shape here: the"""
    root = _lowered_replace(ctx, "z_lowering/EmissionOrder.zig", old, new)
    return ExpectRed("recordBody does not descend into: block",
                     ctx.gate("check-body-container-lockstep.py", "--file", root / "z_lowering.zig"))


@case
def tagplace(ctx: Fixtures):
    root = _lowered_replace(ctx, "z_lowering/TagSets.zig",
                            "const non_register = [_]Air.Inst.Tag{\n",
                            "const non_register = [_]Air.Inst.Tag{\n    .breakpoint,\n")
    return ExpectRed("TagSets.non_register members with no arm",
                     ctx.gate("check-tag-placement.py", "--file", root / "z_lowering.zig"))


@case
def tagplace_mirror(ctx: Fixtures):
    root = _lowered_replace(
        ctx, "z_lowering/TagSets.zig",
        "const emitted_debug_arm = [_]Air.Inst.Tag{ .dbg_var_ptr, .dbg_var_val, .dbg_param_ptr };",
        "const emitted_debug_arm = [_]Air.Inst.Tag{ .dbg_var_ptr, .dbg_var_val };")
    return ExpectRed("emitted_debug_arm and emitted_debug_record disagree: dbg_param_ptr",
                     ctx.gate("check-tag-placement.py", "--file", root / "z_lowering.zig"))


@case
def tagplace_dropped_mirror(ctx: Fixtures):
    root = _lowered_replace(
        ctx, "z_lowering/TagSets.zig",
        "const no_op_debug_arm = [_]Air.Inst.Tag{.dbg_arg_inline};",
        "const no_op_debug_arm = [_]Air.Inst.Tag{};")
    return ExpectRed("no_op_debug_arm and emits_nothing disagree: dbg_arg_inline",
                     ctx.gate("check-tag-placement.py", "--file", root / "z_lowering.zig"))


@case
def zir(ctx: Fixtures):
    path = ctx.copy_repo("lib/std/zig/Zir.zig")
    ctx.replace_once(path, "            pl_node,\n", "")
    return ExpectRed("not in lockstep", ctx.gate("check-zir-data-lockstep.py", path))


@case
def gloss(ctx: Fixtures):
    path = ctx.copy_repo("docs/glossary.md")
    text = path.read_text()
    for candidate in ("TaskDrive.emitSequence", "SpillAnalysis.analyze", "lowerFnBody"):
        anchor = f"`{candidate}`"
        if anchor in text:
            path.write_text(text.replace(anchor, f"`{candidate}Gone`", 1))
            break
    else:
        raise RuntimeError("no glossary anchor to rename")
    return ExpectRed("stale anchor", ctx.gate("check-glossary-anchors.py", "--glossary", path))


@case
def gloss_local(ctx: Fixtures):
    _files(ctx, {
        "scope.zig": """pub const GateTestScope = struct {
    const kept: u8 = 0;

    fn read() u8 {
        const moved: u8 = 1;
        return moved;
    }
};
""",
        "glossary.md": "# gates-tests\n\n| a | `GateTestScope.moved` |\n",
    })
    return ExpectRed("stale anchor: GateTestScope.moved",
                     ctx.gate("check-glossary-anchors.py", "--glossary", ctx.path("glossary.md"),
                              "--source", ctx.path("scope.zig")))


@case
def srcparse(ctx: Fixtures):
    open_brace, close_brace = "{", "}"
    # Keep the forbidden spelling out of this tool's own source: the rogue file must contain it.
    depth_line = ("depth " + "+= line" + ".count(" + repr(open_brace) +
                  ") - line" + ".count(" + repr(close_brace) + ")")
    ctx.write("work/gates/rogue.py", f"""def scope(lines):
    depth = 0
    for line in lines:
        {depth_line}
    return depth
""")
    return ExpectRed("re-implemented source parsing",
                     ctx.gate("check-source-parsing.py", "--root", ctx.dir()))


@case
def irv(ctx: Fixtures):
    path = ctx.copy_repo("src/zig_llvm.cpp")
    ctx.replace_once(path, "static const bool assertions_on = true;",
                     "static const bool assertions_on = false;")
    return ExpectRed("FAIL", ctx.gate("check-ir-verifier.py", "--file", path))


@case
def docref(ctx: Fixtures):
    _files(ctx, {
        "docs/design.md": "",
        "lib/std/co.zig": "",
        "src/z_lowering.zig": "pub const lowerFnBody = 1;\n",
        "src/injected.zig": "// see docs/design.md for the rule\npub const x = 1;\n",
    })
    return ExpectRed("doc reference in source", ctx.gate("check-source-doc-refs.py", "--root", ctx.dir()))


@case
def specref(ctx: Fixtures):
    ctx.write("tests/zz-injected.zig", "// spec 5.2\npub fn main() void {}\n")
    return ExpectRed("new spec reference", ctx.gate("check-spec-refs.py", "--root", ctx.dir()))


@case
def specref_md(ctx: Fixtures):
    ctx.write("tests/zz-injected.zig", "// z-spec.md §6.9\npub fn main() void {}\n")
    return ExpectRed("new spec reference", ctx.gate("check-spec-refs.py", "--root", ctx.dir()))


@case
def zon(ctx: Fixtures):
    for name in ("zon-ordinary.zon", "zon-z-call.zon", "zon-z-fn.zon"):
        ctx.copy(ctx.tools / "testdata" / name, name)
    ctx.write("zon-z-call.zon", (ctx.tools / "testdata/zon-ordinary.zon").read_text())
    return ExpectRed("FAIL", ctx.gate("check-zon-z-keywords.sh", ctx.dir()))
