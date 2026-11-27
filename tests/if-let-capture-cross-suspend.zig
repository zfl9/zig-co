const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// if-let optional capture across a suspend: acc captures opt's current value 5, opt is set to null, and
// after the suspend acc*1000 + (opt orelse 0) = 5000.
zfn job() u32 {
    var opt: ?u32 = 5;
    var acc: u32 = 0;
    if (opt) |val| {
        acc = val;
        opt = null;
    }
    _ = @yield();
    const result = acc * 1000 + (opt orelse 0);
    if (result != 5000) @panic("if-let capture cross-suspend violated");
    return result;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 5000) return error.WrongResult;
}
