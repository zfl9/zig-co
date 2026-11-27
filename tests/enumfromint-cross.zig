const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// @enumFromInt value transform plus a source variable write, across a suspend (e should stay a snapshot).
// Expect: 23 (e=2 snapshot; after n becomes 3, the new e'=3).
const E = enum(u8) { a = 1, b = 2, c = 3 };
zfn job() u32 {
    var n: u8 = 2;
    const e: E = @enumFromInt(n);
    n = 3;
    _ = @yield();
    return @intFromEnum(e) * 10 + @intFromEnum(@as(E, @enumFromInt(n)));
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 23) {
        std.debug.print("FAIL enumfromint-cross: got {d} want 23\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok enumfromint-cross: {d}\n", .{got});
}
