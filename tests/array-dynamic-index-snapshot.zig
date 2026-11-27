const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// Dynamic index snapshot read across a suspend: arr[i] snapshots 7, writes arr[i]=9, and a fresh
// read after the suspend yields 9;
// expect 7009 (v=7 snapshot *1000 + fresh 9).
zfn job() u32 {
    var arr = [_]u32{ 5, 6, 7, 8 };
    const i: u32 = 2;
    const v = arr[i];
    arr[i] = 9;
    @yield();
    const result = v * 1000 + arr[i];
    if (result != 7009) @panic("dynamic index snapshot violated");
    return result;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 7009) return error.WrongResult;
}
