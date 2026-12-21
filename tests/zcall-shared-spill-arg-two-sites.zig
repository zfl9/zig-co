const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// The shared-argument shape with a plain register definition (the spill path) instead of a
// block parameter: each call site's setup is filled from the live inner `.call`, so each site
// reads the spill load placed for it rather than the other site's load. Expect 6.
zfn callee(v: u32) u32 {
    @yield();
    return v;
}

zfn worker(c: bool) u32 {
    const x: u32 = (if (c) @as(u32, 1) else @as(u32, 2)) * 3;
    const a = zcall callee(x);
    const b = zcall callee(x);
    return a + b;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, worker, .{@as(bool, true)});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 6) return error.SnapshotViolation;
}
