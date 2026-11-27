const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// comptime constant local across a suspend: a comptime value occupies no frame slot and has no
// snapshot problem; expect 5.
zfn job() u32 {
    const val: u32 = comptime 5;
    _ = @yield();
    const result = val;
    if (result != 5) @panic("comptime local cross-suspend violated");
    return result;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 5) return error.WrongResult;
}
