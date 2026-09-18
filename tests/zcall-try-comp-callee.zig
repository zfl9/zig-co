const std = @import("std");
// Pinned (2026-09-18): `try` over a `z_call` whose callee is a COMP -- the idiomatic forwarding shape
// ("return the child's result, or its error"). `try` lowers as a probe plus a propagation branch and is
// a different shape from `catch` (tests/zcall-catch-comp-callee.zig), so both are pinned.
// Hand-computed: leaf yields then returns 41; comp_child returns 42; root forwards 42.
pub const ztask_traits = struct {
    pub const ResultType = anyerror!u32;
    pub const ResumeArg = struct {};
};

const E = error{Deep};

var got: u32 = 0;

z_fn leaf() E!u32 {
    _ = @yield();
    return 41;
}

z_fn comp_child() E!u32 {
    const v = try z_call leaf();
    return v + 1;
}

z_fn root() anyerror!u32 {
    const v = try z_call comp_child();
    got = v;
    return v;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, root, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state != .done) return error.WantDone;
    const res = rt.state.done catch return error.Want42Done;
    if (res != 42) return error.Want42Done;
    if (got != 42) return error.Want42Got;
    std.debug.print("ok zcall-try-of-comp got={d}\n", .{got});
}
