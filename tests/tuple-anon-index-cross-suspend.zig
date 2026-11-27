const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// Anonymous tuple element read across a suspend: t[0] reads 5 and after the suspend t[0] is still
// the constant tuple value ->
// snapshot semantics agree; expect 5005.
zfn job() u32 {
    const t = .{ @as(u32, 5), @as(u32, 9) };
    const v = t[0];
    @yield();
    const result = v * 1000 + t[0];
    if (result != 5005) @panic("tuple anon index cross-suspend violated");
    return result;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 5005) return error.WrongResult;
}
