const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// The same shared cross-suspend argument with one call site per cond_br arm: the else-arm setup
// must read the load placed in its own arm, not the load the then arm placed. Pin the emitted
// dominance as well as the value: the else arm resumes through the entry dispatch without the
// then arm's load, so a shared plan copy has to be caught by the verifier instead of reaching
// the backend. Expect 2.
zfn callee(v: u32) u32 {
    _ = @yield();
    return v;
}

zfn worker(c: bool) u32 {
    const v = blk: {
        if (c) break :blk @as(u32, 1);
        break :blk @as(u32, 2);
    };
    var sum: u32 = 0;
    if (!c) {
        sum = zcall callee(v);
    } else {
        sum = zcall callee(v);
    }
    return sum + 1;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{@as(bool, true)});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 2) return error.SnapshotViolation;
}
