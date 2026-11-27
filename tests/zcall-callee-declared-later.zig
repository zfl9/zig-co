const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

// The callee is declared after its caller. Declaration order must not matter, and the site decode
// depends on the callee's frame type having been registered by the callee's own lowering, so this pins
// that the analysis order, not the source order, supplies it.
zfn worker() u32 {
    const r = zcall leaf(3);
    return r;
}

zfn leaf(v: u32) u32 {
    _ = @yield();
    return v * 10;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 30) return error.Want30;
}
