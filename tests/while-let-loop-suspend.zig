const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// A suspend inside a while-let loop body: opt decrements 3->2->1 each round while acc accumulates;
// expect 3+2+1=6.
zfn job() u32 {
    var opt: ?u32 = 3;
    var acc: u32 = 0;
    while (opt) |v| {
        acc += v;
        opt = if (v > 1) v - 1 else null;
        _ = @yield();
    }
    const result = acc;
    if (result != 6) @panic("while-let loop suspend violated");
    return result;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const rt = try @spawn(gpa.allocator(), job, .{});
    defer rt.free(gpa.allocator());
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 6) return error.WrongResult;
}
