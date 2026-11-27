const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// A suspend inside a while-let loop body: opt decrements 3->2->1 each round while acc accumulates;
// expect 3+2+1=6.
zfn job() u32 {
    var opt: ?u32 = 3;
    var acc: u32 = 0;
    while (opt) |v| {
        acc += v;
        opt = if (v > 1) v - 1 else null;
        @yield();
    }
    const result = acc;
    if (result != 6) @panic("while-let loop suspend violated");
    return result;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 6) return error.WrongResult;
}
