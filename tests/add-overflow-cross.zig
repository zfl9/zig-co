const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// [Crash variant] @addWithOverflow returns struct{value, overflow} across a suspend.
// Expect: 2 (4e9+4e9 overflows, true).
zfn job() u32 {
    const r = @addWithOverflow(@as(u32, 4000000000), @as(u32, 4000000000));
    const ov = r[1];
    _ = @yield();
    return if (ov != 0) 2 else 0;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 2) {
        std.debug.print("FAIL add-overflow: got {d} want 2\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok add-overflow: {d}\n", .{got});
}
