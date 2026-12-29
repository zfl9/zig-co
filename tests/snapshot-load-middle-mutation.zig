const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// A const snapshot across a suspend with an intervening user write: `const v = arr[0]` keeps 5
// although `arr[0]` is written to 9 before the yield; result is 5 * 1000 + 9 = 5009.

zfn worker() u32 {
    var arr: [2]u32 = .{ 5, 6 };
    _ = &arr;
    const v = arr[0]; // snapshot at definition time: 5
    arr[0] = 9; // user write (between the definition and the suspend point)
    @yield();
    return v * 1000 + arr[0]; // expect 5009
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), worker, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got = task.state.done;
    if (got != 5009) {
        std.debug.print("FAIL: want 5009, got {d}\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok: {d}\n", .{got});
}
