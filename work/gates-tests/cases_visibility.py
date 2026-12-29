"""Gate tests for export-surface and import-boundary gates on synthetic source trees."""

from __future__ import annotations

import pathlib
import re
import shutil

from fixtures import Fixtures
from runner import ExpectCheck, ExpectGreen, ExpectRed, case


def _tree(ctx: Fixtures, files: dict[str, str]) -> None:
    for relative, text in files.items():
        ctx.write(relative, text)


def _copy_case(ctx: Fixtures, source: str) -> None:
    shutil.copytree(ctx.scratch / source, ctx.dir(), dirs_exist_ok=True)


def _visibility(ctx: Fixtures, name: str) -> object:
    root = ctx.path("src")
    return ctx.gate("check-pub-visibility.py", "--facade", root / "foo.zig", "--refs", root)


def _audit_apply(ctx: Fixtures) -> object:
    root = ctx.path("src")
    return ctx.gate("audit-pub-visibility.py", "--facade", root / "foo.zig", "--refs", root, "--apply")


def _survivor(ctx: Fixtures, case_name: str, relative: str, token: str):
    path = ctx.scratch / case_name / relative
    return ExpectCheck(f"{token} survives --apply", lambda: token in path.read_text())


FOO_IMPORTS_NAMED = "pub const named = @import(\"foo/internal.zig\").named;\n"

# Basic surface: a surplus function, an alias, a root constant and qualifier resolution.

@case
def pub_visibility(ctx: Fixtures):
    _tree(ctx, {
        "src/foo.zig": FOO_IMPORTS_NAMED,
        "src/foo/internal.zig": "pub fn named() void {}\npub fn silent() void {}\n",
    })
    return ExpectRed("is named by no other file", _visibility(ctx, "pub_visibility"))


@case
def pub_visibility_ok(ctx: Fixtures):
    _tree(ctx, {
        "src/foo.zig": FOO_IMPORTS_NAMED,
        "src/foo/internal.zig": "const internal = @This();\n\npub fn named(self: internal) void {}\n",
        "src/external.zig": "const named = @import(\"foo.zig\").named;\n",
    })
    return ExpectGreen(_visibility(ctx, "pub_visibility_ok"))


@case
def pub_visibility_alias(ctx: Fixtures):
    _tree(ctx, {
        "src/foo.zig": FOO_IMPORTS_NAMED,
        "src/foo/internal.zig": "pub const internal = @This();\n\npub fn named(self: internal) void {}\n",
    })
    return ExpectRed("file-root alias .internal. is pub", _visibility(ctx, "pub_visibility_alias"))


@case
def pub_visibility_const(ctx: Fixtures):
    _tree(ctx, {
        "src/foo.zig": FOO_IMPORTS_NAMED,
        "src/foo/internal.zig": "pub const surplus = 1;\n\npub fn named() void {}\n",
    })
    return ExpectRed("pub const .surplus. is named by no other file", _visibility(ctx, "pub_visibility_const"))


@case
def pub_visibility_receiver(ctx: Fixtures):
    _tree(ctx, {
        "src/foo.zig": 'pub const internal = @import("foo/internal.zig");\n'
                       'pub const counts = @import("foo/counts.zig");\n',
        "src/external.zig": 'const facade = @import("foo.zig");\n\n'
                            'const internal = facade.internal;\nconst counts = facade.counts;\n',
        "src/foo/internal.zig": "const internal = @This();\n\npub const Placement = enum { direct };\n",
        "src/foo/counts.zig": "pub const Placement = enum { direct };\n",
        "src/foo/user.zig": 'const internal = @import("./internal.zig");\n\n'
                            'fn probe() internal.Placement {\n    return .direct;\n}\n',
    })
    return ExpectRed("counts.zig:[0-9]+: pub container .Placement. is named by no other file",
                     _visibility(ctx, "pub_visibility_receiver"))


@case
def pub_visibility_receiver_ok(ctx: Fixtures):
    _copy_case(ctx, "pub_visibility_receiver")
    ctx.write("src/foo/counts_user.zig", """const counts = @import("./counts.zig");

fn probeCounts() counts.Placement {
    return .direct;
}

fn probeDirect() @import("./counts.zig").Placement {
    return .direct;
}
""")
    return ExpectGreen(_visibility(ctx, "pub_visibility_receiver_ok"))


@case
def pub_visibility_receiver_fn(ctx: Fixtures):
    _tree(ctx, {
        "src/foo.zig": 'pub const internal = @import("foo/internal.zig");\n'
                       'pub const surplus = @import("foo/surplus.zig");\n',
        "src/external.zig": 'const facade = @import("foo.zig");\n\n'
                            'const internal = facade.internal;\nconst surplus = facade.surplus;\n',
        "src/foo/internal.zig": "pub fn callResult() void {}\n",
        "src/foo/surplus.zig": "pub fn callResult() void {}\n",
        "src/foo/user.zig": 'const internal = @import("./internal.zig");\n\n'
                            'fn probe() void {\n    internal.callResult();\n}\n',
    })
    return ExpectRed("surplus.zig:[0-9]+: pub fn .callResult. is named by no other file",
                     _visibility(ctx, "pub_visibility_receiver_fn"))


@case
def pub_visibility_container(ctx: Fixtures):
    _tree(ctx, {
        "src/foo.zig": 'pub const internal = @import("foo/internal.zig");\n',
        "src/external.zig": 'const facade = @import("foo.zig");\n\nconst internal = facade.internal;\n',
        "src/foo/internal.zig": "pub const surplus = struct {\n    value: u8,\n};\n",
    })
    return ExpectRed("pub container .surplus. is named by no other file",
                     _visibility(ctx, "pub_visibility_container"))


@case
def pub_visibility_container_apply(ctx: Fixtures):
    _copy_case(ctx, "pub_visibility_container")
    return ExpectGreen(_audit_apply(ctx))


@case
def pub_visibility_container_clean(ctx: Fixtures):
    _copy_case(ctx, "pub_visibility_container_apply")
    return ExpectGreen(_visibility(ctx, "pub_visibility_container_clean"))


# Nested declarations and the exposure of their owners.

@case
def pub_visibility_nested(ctx: Fixtures):
    _tree(ctx, {
        "src/foo.zig": FOO_IMPORTS_NAMED,
        "src/foo/internal.zig": """const Hidden = struct {
    pub fn add() void {}
};

pub fn named() void {
    Hidden.add();
}
""",
        "src/external.zig": """const Other = struct {
    pub fn add() void {}
};

fn probe() void {
    var other: Other = .{};
    other.add();
}
""",
    })
    return ExpectRed("internal.zig:[0-9]+: pub fn .add. is named by no other file",
                     _visibility(ctx, "pub_visibility_nested"))


@case
def pub_visibility_nested_ok(ctx: Fixtures):
    _copy_case(ctx, "pub_visibility_nested")
    ctx.write("src/foo/internal.zig", """const Hidden = struct {
    pub fn add(self: *Hidden) void {
        _ = self;
    }
};

pub const Exposed = Hidden;

pub fn named() void {
    var hidden: Hidden = .{};
    hidden.add();
}
""")
    ctx.write("src/foo.zig", FOO_IMPORTS_NAMED + 'pub const Exposed = @import("foo/internal.zig").Exposed;\n')
    ctx.write("src/external.zig", """const facade = @import("foo.zig");

fn probe() void {
    _ = facade.named;
    const exposed = facade.Exposed;
    exposed.add();
}
""")
    return ExpectGreen(_visibility(ctx, "pub_visibility_nested_ok"))


@case
def pub_visibility_nested_const(ctx: Fixtures):
    _tree(ctx, {
        "src/foo.zig": FOO_IMPORTS_NAMED,
        "src/foo/internal.zig": """const Hidden = struct {
    pub const entries = [_]u8{1};
};

pub fn named() void {}
""",
        "src/external.zig": """const Other = struct {
    const entries = [_]u8{2};
};

fn probe() void {
    _ = Other.entries;
}
""",
    })
    return ExpectRed("internal.zig:[0-9]+: pub const .entries. is named by no other file",
                     _visibility(ctx, "pub_visibility_nested_const"))


@case
def pub_visibility_nested_const_ok(ctx: Fixtures):
    _copy_case(ctx, "pub_visibility_nested_const")
    ctx.write("src/foo/internal.zig", """pub const Hidden = struct {
    pub const entries = [_]u8{1};
};

pub fn named() void {}
""")
    ctx.write("src/foo.zig", FOO_IMPORTS_NAMED + 'pub const Exposed = @import("foo/internal.zig").Hidden;\n')
    ctx.write("src/external.zig", """const facade = @import("foo.zig");

fn probe() void {
    _ = facade.named;
    _ = facade.Exposed.entries;
}
""")
    return ExpectGreen(_visibility(ctx, "pub_visibility_nested_const_ok"))


@case
def pub_visibility_nested_method_exposure(ctx: Fixtures):
    _tree(ctx, {
        "src/foo.zig": FOO_IMPORTS_NAMED,
        "src/foo/internal.zig": """const Hidden = struct {
    pub fn add(self: *Hidden) void {
        _ = self;
    }
};

pub fn named() void {}
""",
        "src/external.zig": """const Other = struct {
    pub fn add(self: @This()) void {
        _ = self;
    }
};

fn probe() void {
    var other: Other = .{};
    other.add();
}
""",
    })
    return ExpectRed("internal.zig:[0-9]+: pub fn .add. is named by no other file",
                     _visibility(ctx, "pub_visibility_nested_method_exposure"))


@case
def pub_visibility_nested_method_exposure_ok(ctx: Fixtures):
    _copy_case(ctx, "pub_visibility_nested_method_exposure")
    ctx.write("src/foo/internal.zig", """pub const Hidden = struct {
    pub fn add(self: *Hidden) void {
        _ = self;
    }
};

pub fn named() void {}
""")
    ctx.write("src/foo.zig", FOO_IMPORTS_NAMED + 'pub const Exposed = @import("foo/internal.zig").Hidden;\n')
    ctx.write("src/external.zig", """const facade = @import("foo.zig");

fn probe() void {
    _ = facade.named;
    var exposed: facade.Exposed = .{};
    exposed.add();
}
""")
    return ExpectGreen(_visibility(ctx, "pub_visibility_nested_method_exposure_ok"))


BUILDER = """fn Builder(comptime T: type) type {
    return struct {
%s    };
}
"""

@case
def pub_visibility_builder(ctx: Fixtures):
    _tree(ctx, {
        "src/foo.zig": FOO_IMPORTS_NAMED + 'pub const Exposed = @import("foo/internal.zig").Exposed;\n',
        "src/foo/internal.zig": BUILDER % """        pub fn visit(self: @This()) void {
            _ = self;
            _ = T;
        }
""" + '\npub const Exposed = Builder(void);\n\npub fn named() void {}\n',
        "src/external.zig": """const facade = @import("foo.zig");

fn probe() void {
    _ = facade.named;
    var exposed: facade.Exposed = .{};
    exposed.visit();
}
""",
    })
    return ExpectGreen(_visibility(ctx, "pub_visibility_builder"))


@case
def pub_visibility_factory_static(ctx: Fixtures):
    _tree(ctx, {
        "src/foo.zig": FOO_IMPORTS_NAMED + 'pub const Exposed = @import("foo/internal.zig").Exposed;\n',
        "src/foo/internal.zig": BUILDER % """        pub fn visit() void {
            _ = T;
        }
""" + '\npub const Exposed = Builder(void);\n\npub fn named() void {}\n',
        "src/external.zig": """const facade = @import("foo.zig");

fn probe() void {
    _ = facade.named;
    facade.Exposed.visit();
}
""",
    })
    return ExpectGreen(_visibility(ctx, "pub_visibility_factory_static"))


@case
def pub_visibility_local_alias(ctx: Fixtures):
    _tree(ctx, {
        "src/foo.zig": FOO_IMPORTS_NAMED + 'pub const Exposed = @import("foo/internal.zig").Hidden;\n',
        "src/foo/internal.zig": "pub const Hidden = struct {\n    pub const entries = [_]u8{1};\n};\n\n"
                                "pub fn named() void {}\n",
        "src/external.zig": """const facade = @import("foo.zig");

fn probe() u8 {
    _ = facade.named;
    const Exposed = facade.Exposed;
    return Exposed.entries[0];
}
""",
    })
    return ExpectGreen(_visibility(ctx, "pub_visibility_local_alias"))


# Static functions and local receivers.

@case
def pub_visibility_static_fn(ctx: Fixtures):
    _tree(ctx, {
        "src/foo.zig": FOO_IMPORTS_NAMED,
        "src/foo/internal.zig": "pub fn alloc(value: u32) void {\n    _ = value;\n}\n\npub fn named() void {}\n",
        "src/external.zig": """const facade = @import("foo.zig");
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
""",
    })
    return ExpectRed("internal.zig:[0-9]+: pub fn .alloc. is named by no other file",
                     _visibility(ctx, "pub_visibility_static_fn"))


@case
def pub_visibility_nested_static_unrelated(ctx: Fixtures):
    _tree(ctx, {
        "src/foo.zig": 'pub const Holder = @import("foo/internal.zig").Holder;\n',
        "src/foo/internal.zig": "pub const Holder = struct {\n    pub fn add() void {}\n};\n\n"
                                "pub fn named() void {}\n",
        "src/external.zig": """const facade = @import("foo.zig");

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
""",
    })
    return ExpectRed("internal.zig:[0-9]+: pub fn .add. is named by no other file",
                     _visibility(ctx, "pub_visibility_nested_static_unrelated"))


@case
def pub_visibility_local_type_alias(ctx: Fixtures):
    _tree(ctx, {
        "src/foo.zig": FOO_IMPORTS_NAMED + 'pub const Hidden = @import("foo/internal.zig").Hidden;\n',
        "src/foo/internal.zig": "pub const Hidden = struct {\n    pub const entries = [_]u8{1};\n};\n\n"
                                "pub fn named() void {}\n",
        "src/external.zig": """const facade = @import("foo.zig");

fn probe() u8 {
    _ = facade.named;
    const Alias = facade.Hidden;
    return Alias.entries[0];
}
""",
    })
    return ExpectGreen(_visibility(ctx, "pub_visibility_local_type_alias"))


# Namespace-level values whose declared type decides how a method call resolves.

COUNTER = """pub const Counter = struct {
    value: u32 = 0,

    pub fn bump(self: *Counter) void {
        self.value += 1;
    }
};
"""

@case
def pub_visibility_namespace_value(ctx: Fixtures):
    _tree(ctx, {
        "src/foo.zig": 'pub const Counter = @import("foo/internal.zig").Counter;\n'
                       'pub const Holder = @import("foo/internal.zig").Holder;\n'
                       'pub const global: Counter = .{};\n'
                       "pub const deferred: Counter = make();\npub const unknown = make();\n\n"
                       "fn make() Counter {\n    return .{};\n}\n",
        "src/foo/internal.zig": COUNTER + "\npub const Holder = struct {\n"
                                "    pub const annotated: Counter = .{};\n"
                                "    pub const pointer: *Counter = undefined;\n"
                                "    pub const inferred = make();\n\n"
                                "    fn make() Counter {\n        return .{};\n    }\n};\n",
        "src/external.zig": """const facade = @import("foo.zig");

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
""",
    })
    return ExpectGreen(_visibility(ctx, "pub_visibility_namespace_value"))


@case
def pub_visibility_namespace_value_other(ctx: Fixtures):
    _tree(ctx, {
        "src/foo.zig": 'pub const Counter = @import("foo/internal.zig").Counter;\n',
        "src/foo/internal.zig": COUNTER,
        "src/external.zig": """const facade = @import("foo.zig");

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
""",
    })
    return ExpectRed("internal.zig:[0-9]+: pub fn .bump. is named by no other file",
                     _visibility(ctx, "pub_visibility_namespace_value_other"))


@case
def pub_visibility_namespace_value_apply(ctx: Fixtures):
    _copy_case(ctx, "pub_visibility_namespace_value")
    return ExpectGreen(_audit_apply(ctx))


@case
def pub_visibility_namespace_value_survivor(ctx: Fixtures):
    return _survivor(ctx, "pub_visibility_namespace_value_apply", "src/foo/internal.zig", "pub fn bump")


@case
def pub_visibility_value_receiver_cross_file(ctx: Fixtures):
    _tree(ctx, {
        "src/foo.zig": 'pub const Counter = @import("foo/internal.zig").Counter;\npub var value: Counter = .{};\n',
        "src/foo/internal.zig": COUNTER,
        "src/external.zig": """const foo = @import("foo.zig");

fn probe() void {
    _ = foo.Counter;
    foo.value.bump();
}
""",
    })
    return ExpectGreen(_visibility(ctx, "pub_visibility_value_receiver_cross_file"))


@case
def pub_visibility_value_receiver_other(ctx: Fixtures):
    _tree(ctx, {
        "src/foo.zig": 'pub const Counter = @import("foo/internal.zig").Counter;\n'
                       'pub const Other = @import("foo/internal.zig").Other;\n'
                       'pub var value: Counter = .{};\n',
        "src/foo/internal.zig": COUNTER + """
pub const Other = struct {
    value: u8 = 0,

    pub fn bump(self: *Other) void {
        self.value += 1;
    }
};
""",
        "src/external.zig": """const foo = @import("foo.zig");

fn probe() void {
    _ = foo.Counter;
    _ = foo.Other;
    foo.value.bump();
}
""",
    })
    return ExpectRed("internal.zig:[0-9]+: pub fn .bump. is named by no other file",
                     _visibility(ctx, "pub_visibility_value_receiver_other"))


@case
def pub_visibility_value_receiver_shadowed(ctx: Fixtures):
    _tree(ctx, {
        "src/foo.zig": 'pub const Other = @import("foo/internal.zig").Other;\npub var value: Other = .{};\n',
        "src/foo/internal.zig": """pub const Other = struct {
    value: u8 = 0,

    pub fn bump(self: *Other) void {
        self.value += 1;
    }
};
""",
        "src/external.zig": """const foo = @import("foo.zig");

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
""",
    })
    return ExpectGreen(_visibility(ctx, "pub_visibility_value_receiver_shadowed"))


@case
def pub_visibility_value_receiver_shadowed_apply(ctx: Fixtures):
    _copy_case(ctx, "pub_visibility_value_receiver_shadowed")
    return ExpectGreen(_audit_apply(ctx))


@case
def pub_visibility_value_receiver_shadowed_survivor(ctx: Fixtures):
    return _survivor(ctx, "pub_visibility_value_receiver_shadowed_apply",
                     "src/foo/internal.zig", "pub fn bump")


@case
def pub_visibility_root_alias_selector(ctx: Fixtures):
    _tree(ctx, {
        "src/foo.zig": 'pub const Counter = @import("foo/internal.zig").Counter;\n',
        "src/foo/internal.zig": "pub const Counter = struct {\n    pub fn make() u32 {\n        return 1;\n    }\n};\n",
        "src/external.zig": 'const Counter = @import("foo/internal.zig").Counter;\n'
                            'const facade = @import("foo.zig");\n\n'
                            'fn probe() void {\n    _ = facade.Counter;\n    _ = Counter.make();\n}\n',
    })
    return ExpectGreen(_visibility(ctx, "pub_visibility_root_alias_selector"))


@case
def pub_visibility_builder_sibling(ctx: Fixtures):
    _tree(ctx, {
        "src/foo.zig": 'pub const Exposed = @import("foo/internal.zig").Exposed;\n'
                       'pub const named = @import("foo/internal.zig").named;\n',
        "src/foo/internal.zig": BUILDER % """        pub fn visit() void {
            _ = T;
        }

        pub fn spare() void {
            _ = T;
        }
""" + '\npub const Exposed = Builder(void);\n\npub fn named() void {}\n',
        "src/external.zig": """const facade = @import("foo.zig");

fn probe() void {
    _ = facade.named;
    facade.Exposed.visit();
}
""",
    })
    return ExpectRed("internal.zig:[0-9]+: pub fn .spare. is named by no other file",
                     _visibility(ctx, "pub_visibility_builder_sibling"))


@case
def pub_visibility_builder_sibling_apply(ctx: Fixtures):
    _copy_case(ctx, "pub_visibility_builder_sibling")
    return ExpectGreen(_audit_apply(ctx))


@case
def pub_visibility_builder_sibling_survivor(ctx: Fixtures):
    return _survivor(ctx, "pub_visibility_builder_sibling_apply", "src/foo/internal.zig", "pub fn visit")


@case
def pub_visibility_method_fn(ctx: Fixtures):
    _tree(ctx, {
        "src/foo.zig": FOO_IMPORTS_NAMED,
        "src/foo/internal.zig": "const Module = @This();\n\n"
                                "pub fn method(self: *Module, value: u32) void {\n"
                                "    _ = self;\n    _ = value;\n}\n\npub fn named() void {}\n",
        "src/external.zig": """const facade = @import("foo.zig");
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
""",
    })
    return ExpectGreen(_visibility(ctx, "pub_visibility_method_fn"))


@case
def pub_visibility_anytype_fn(ctx: Fixtures):
    _copy_case(ctx, "pub_visibility_method_fn")
    ctx.write("src/foo/internal.zig", "const Module = @This();\n\n"
              "pub fn generic(value: anytype) void {\n    _ = value;\n}\n\npub fn named() void {}\n")
    ctx.write("src/external.zig", """const facade = @import("foo.zig");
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
""")
    return ExpectGreen(_visibility(ctx, "pub_visibility_anytype_fn"))


@case
def pub_visibility_pub_export(ctx: Fixtures):
    _tree(ctx, {
        "src/foo.zig": FOO_IMPORTS_NAMED,
        "src/foo/internal.zig": "pub export fn surplus_pub() void {}\nexport fn abi_only() void {}\n\n"
                                "pub fn named() void {}\n",
        "src/external.zig": 'const facade = @import("foo.zig");\n\nfn probe() void {\n    facade.named();\n}\n',
    })
    return ExpectRed("internal.zig:[0-9]+: pub fn .surplus_pub. is named by no other file",
                     _visibility(ctx, "pub_visibility_pub_export"))


@case
def pub_visibility_pub_export_abi(ctx: Fixtures):
    log = ctx.scratch / "pub_visibility_pub_export.out"
    return ExpectCheck("bare export left alone",
                       lambda: re.search(r"internal\.zig:[0-9]+: pub fn .abi_only.", log.read_text(errors="replace")) is None)


@case
def pub_visibility_builder_field_escape(ctx: Fixtures):
    _tree(ctx, {
        "src/foo.zig": 'pub const payloadAs = @import("foo/internal.zig").payloadAs;\n',
        "src/foo/internal.zig": """fn Window(comptime T: type) type {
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
""",
        "src/external.zig": """const facade = @import("foo.zig");

fn probe() void {
    const payload = facade.payloadAs(0);
    _ = payload.window.get();
}
""",
    })
    return ExpectGreen(_visibility(ctx, "pub_visibility_builder_field_escape"))


@case
def pub_visibility_builder_field_hidden(ctx: Fixtures):
    _tree(ctx, {
        "src/foo.zig": FOO_IMPORTS_NAMED,
        "src/foo/internal.zig": """fn Window(comptime T: type) type {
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
""",
        "src/external.zig": """const facade = @import("foo.zig");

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
""",
    })
    return ExpectRed("internal.zig:[0-9]+: pub fn .get. is named by no other file",
                     _visibility(ctx, "pub_visibility_builder_field_hidden"))


# Import boundaries: a fork-owned facade's internal file must not be imported from outside.

@case
def import_boundaries(ctx: Fixtures):
    _tree(ctx, {
        "src/foo.zig": 'pub const internal = @import("foo/internal.zig");\n',
        "src/foo/internal.zig": "pub const value = 1;\n",
        "src/external.zig": 'const internal = @import("foo/internal.zig");\n',
    })
    return ExpectRed("external import of internal module",
                     ctx.gate("check-import-boundaries.py", "--root", ctx.dir(),
                              "--baseline", ctx.repo / ".git-upstream"))


@case
def import_boundaries_ok(ctx: Fixtures):
    _tree(ctx, {
        "src/foo.zig": 'pub const internal = @import("foo/internal.zig");\n',
        "src/foo/internal.zig": "pub const value = 1;\n",
        "src/external.zig": 'const facade = @import("foo.zig");\n',
    })
    return ExpectGreen(ctx.gate("check-import-boundaries.py", "--root", ctx.dir(),
                                "--baseline", ctx.repo / ".git-upstream"))
