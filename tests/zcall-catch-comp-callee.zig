const std = @import("std");
// Pinned (2026-09-18): `catch` over a `z_call` whose callee is a COMP. The halves were covered
// separately (tests/zcall-nested-3depth.zig: comp calls comp without a probe;
// tests/zcall-catch-if-fallback.zig: a probe over a LEAF callee), so the combination is the point here.
// Hand-computed: leaf yields then returns 41; comp_child returns 42; nothing fails, so the arm must not
// run and the root must see 42.
pub const ztask_traits = struct {
    pub const ResultType = void;
    pub const ResumeArg = struct {};
};

const E = error{Deep};

var arm_runs: u32 = 0;
var got: u32 = 0;

z_fn leaf() E!u32 {
    _ = @yield();
    return 41;
}

z_fn comp_child() E!u32 {
    const v = try z_call leaf();
    return v + 1;
}

z_fn root() void {
    const v = z_call comp_child() catch blk: {
        arm_runs += 1;
        break :blk 0;
    };
    got = v;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, root, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state != .done) return error.WantDone;
    if (arm_runs != 0) return error.ArmsRan;
    if (got != 42) return error.Want42;
    std.debug.print("ok zcall-catch-of-comp got={d}\n", .{got});
}
