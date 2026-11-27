const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// New scenario (v48 pre-scan recurses into condbr branches, v46 branch snapshots): a switch
// branch inside a loop with @yield. Each round takes a different branch by the parity of i, with
// 2/1 suspends each.
// Expect result = sum(1..8) = 36.
zfn worker() u32 {
    var i: u32 = 1;
    var acc: u32 = 0;
    while (i <= 8) : (i += 1) {
        switch (i % 2) {
            0 => {
                _ = @yield();
                acc += i;
            },
            else => {
                _ = @yield();
                _ = @yield();
                acc += i;
            },
        }
    }
    return acc;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    var round: usize = 0;
    while (task.state == .yielded) {
        @resume(task, .{});
        round += 1;
        if (round > 500) return error.TooManyRounds;
    }
    if (task.state.done != 36) return error.ValueMismatch;
    std.debug.print("r:{d}\n", .{task.state.done});
}
