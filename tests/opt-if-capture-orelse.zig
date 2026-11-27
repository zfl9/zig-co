// An if-capture `|v|` whose payload is the zcall argument, plus an `orelse` on the same optional
// after the suspend point: the capture is not a formal parameter, so its argument slot has to be read
// back on the far side of the continuation label. Expect 6+100 + 6 = 112.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
zfn leaf(v: u32) u32 {
    _ = @yield();
    return v + 100;
}
zfn worker(n: ?u32) u32 {
    var r: u32 = 0;
    if (n) |v| {
        r = zcall leaf(v);
    } else {
        r = 9;
    }
    const w = n orelse 3;
    return r + w;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{@as(u32, 6)});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 112) return error.Want112;
}
