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
zfn worker() u32 {
    var acc: u32 = 0;
    var i: u32 = 0;
    outer: while (i < 3) : (i += 1) {
        var j: u32 = 0;
        while (j < 2) : (j += 1) {
            if (i == 1 and j == 0) continue :outer;
            acc += zcall leaf(i * 10 + j);
        }
    }
    return acc;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 42) return error.Want42; // (0,0)(0,1)(2,0)(2,1)=0+1+20+21
}
