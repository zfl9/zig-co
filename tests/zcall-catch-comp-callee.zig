const std = @import("std");
const Heap = @import("lib/Heap.zig");
// Pinned (2026-09-18): `catch` over a `zcall` whose callee is a COMP. The halves were covered
// separately (tests/zcall-nested-3depth.zig: comp calls comp without a probe;
// tests/zcall-catch-if-fallback.zig: a probe over a LEAF callee), so the combination is the point here.
// Hand-computed: leaf yields then returns 41; comp_child returns 42; nothing fails, so the arm must not
// run and the root must see 42.
pub const ZTaskContext = struct {
    pub const Result = void;
    pub const ResumeArg = struct {};
};

const E = error{Deep};

var arm_runs: u32 = 0;
var got: u32 = 0;

zfn leaf() E!u32 {
    _ = @yield();
    return 41;
}

zfn comp_child() E!u32 {
    const v = try zcall leaf();
    return v + 1;
}

zfn root() void {
    const v = zcall comp_child() catch blk: {
        arm_runs += 1;
        break :blk 0;
    };
    got = v;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, root, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, .{});
    if (task.state != .done) return error.WantDone;
    if (arm_runs != 0) return error.ArmsRan;
    if (got != 42) return error.Want42;
    std.debug.print("ok zcall-catch-of-comp got={d}\n", .{got});
}
