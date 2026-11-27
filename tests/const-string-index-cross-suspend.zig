const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// const string element read across a suspend: 'h'=104 from constant-section data; two reads agree at 104104.
zfn job() u32 {
    const s = "hello";
    const v = s[0];
    @yield();
    const result = @as(u32, v) * 1000 + @as(u32, s[0]);
    if (result != 104104) @panic("const string index cross-suspend violated");
    return result;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 104104) return error.WrongResult;
}
