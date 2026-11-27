// Boundary nail: a non-void task whose tail return consumes a value computed after the first
// suspend. The value's only other use is the second call site's argument, which the call site
// setup serves directly, so the tail needs the value's spill slot.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn leaf(v: u32) u32 {
    _ = @yield();
    return v;
}

zfn worker(n: u32) u32 {
    _ = zcall leaf(n);
    const w = n + 10;
    _ = zcall leaf(w);
    return w;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{@as(u32, 5)});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 15) return error.Want15;
}
