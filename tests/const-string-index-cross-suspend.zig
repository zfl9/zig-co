const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// const string element read across a suspend: 'h'=104 from constant-section data; two reads agree at 104104.
zfn job() u32 {
    const s = "hello";
    const v = s[0];
    _ = @yield();
    const result = @as(u32, v) * 1000 + @as(u32, s[0]);
    if (result != 104104) @panic("const string index cross-suspend violated");
    return result;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 104104) return error.WrongResult;
}
