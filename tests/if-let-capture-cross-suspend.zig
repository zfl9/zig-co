const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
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
    @yield();
    const result = acc * 1000 + (opt orelse 0);
    if (result != 5000) @panic("if-let capture cross-suspend violated");
    return result;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 5000) return error.WrongResult;
}
