const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// @yield inside a loop (multi-round suspends)
zfn counter() u32 {
    var i: u32 = 0;
    while (i < 3) : (i += 1) {
        @yield();
    }
    return i;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, counter, .{});
    defer task.free(alloc);
    // 3 yields, 3 drives (the spawn runs to the first yield).
    var n: u32 = 0;
    while (task.state == .yielded) {
        @resume(task, {});
        n += 1;
    }
    std.debug.print("n={d}\n", .{n});
    if (task.state.done != 3) return error.ValueMismatch;
}
