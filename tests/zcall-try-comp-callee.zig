const std = @import("std");
const Heap = @import("lib/Heap.zig");
// Pinned (2026-09-18): `try` over a `zcall` whose callee is a COMP -- the idiomatic forwarding shape
// ("return the callee's result, or its error"). `try` lowers as a probe plus a propagation branch and is
// a different shape from `catch` (tests/zcall-catch-comp-callee.zig), so both are pinned.
// Hand-computed: leaf yields then returns 41; comp_child returns 42; root forwards 42.
pub const ZTaskContext = struct {
    pub const Result = anyerror!u32;
    pub const ResumeArg = struct {};
};

const E = error{Deep};

var got: u32 = 0;

zfn leaf() E!u32 {
    _ = @yield();
    return 41;
}

zfn comp_child() E!u32 {
    const v = try zcall leaf();
    return v + 1;
}

zfn root() anyerror!u32 {
    const v = try zcall comp_child();
    got = v;
    return v;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, root, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, .{});
    if (task.state != .done) return error.WantDone;
    const res = task.state.done catch return error.Want42Done;
    if (res != 42) return error.Want42Done;
    if (got != 42) return error.Want42Got;
    std.debug.print("ok zcall-try-of-comp got={d}\n", .{got});
}
