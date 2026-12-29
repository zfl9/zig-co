const std = @import("std");
const Heap = @import("lib/Heap.zig");
// `catch` over a zcall whose callee is a compositor: leaf yields then returns 41, compositor_child
// adds 1 and returns 42; nothing fails, so the catch arm must not run and root sees 42.
pub const ZContext = struct {
    pub const Result = void;
    pub const ResumeArg = void;
};

const E = error{Deep};

var arm_runs: u32 = 0;
var got: u32 = 0;

zfn leaf() E!u32 {
    @yield();
    return 41;
}

zfn compositor_child() E!u32 {
    const v = try zcall leaf();
    return v + 1;
}

zfn root() void {
    const v = zcall compositor_child() catch blk: {
        arm_runs += 1;
        break :blk 0;
    };
    got = v;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, root, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    if (task.state != .done) return error.WantDone;
    if (arm_runs != 0) return error.ArmsRan;
    if (got != 42) return error.Want42;
    std.debug.print("ok zcall-catch-of-compositor got={d}\n", .{got});
}
