const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// `@truncate` value-transform chain snapshot: `const v: u32 = @truncate(big)` keeps 9 while `big`
// is written 0 before the yield.
zfn job() u32 {
    var big: u64 = 0x1_0000_0009;
    const v: u32 = @truncate(big);
    big = 0;
    @yield();
    const result = v;
    if (result != 9) @panic("trunc chain snapshot violated");
    return result;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 9) return error.WrongResult;
}
