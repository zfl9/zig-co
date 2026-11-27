const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// New scenario (v48: the pre-scan recurses into nested loops): @yield inside a doubly nested loop.
// Outer 4 rounds x inner 3 rounds = 12 suspends. Expect result = 12.
zfn nested() u32 {
    var total: u32 = 0;
    var i: u32 = 0;
    while (i < 4) : (i += 1) {
        var j: u32 = 0;
        while (j < 3) : (j += 1) {
            _ = @yield();
            total += 1;
        }
    }
    return total;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, nested, .{});
    defer task.free(alloc);
    // 12 yields in nested loops, 12 drives (the spawn runs to the first yield).
    var n: u32 = 0;
    while (task.state == .yielded) {
        @resume(task, .{});
        n += 1;
        if (n > 200) return error.TooManyRounds;
    }
    std.debug.print("n={d}\n", .{n});
    if (task.state.done != 12) return error.ValueMismatch;
}
