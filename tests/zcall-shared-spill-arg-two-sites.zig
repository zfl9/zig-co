const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// The shared-argument shape with a plain register definition (the spill path) instead of a
// value container: both paths sync a call site's plan copy, so both must relink only the call site
// they rewrote. The second call site's setup read the first call site's load here too (the
// dangling-operand path), so this pins the spill side of the same rule. Expect 6.
zfn callee(v: u32) u32 {
    _ = @yield();
    return v;
}

zfn worker(c: bool) u32 {
    const x: u32 = (if (c) @as(u32, 1) else @as(u32, 2)) * 3;
    const a = zcall callee(x);
    const b = zcall callee(x);
    return a + b;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{@as(bool, true)});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 6) return error.SnapshotViolation;
}
