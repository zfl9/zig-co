const std = @import("std");
const Heap = @import("lib/Heap.zig");
// A sentinel slice field ([:0]const u8) across a suspend: len plus element reads.
// Expect: 144 (5*8+104).
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
const S = struct { name: [:0]const u8 };
zfn job() u32 {
    const s: S = .{ .name = "hello" };
    const n: u32 = @intCast(s.name.len);
    _ = @yield();
    return n * 8 + s.name[0];
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 144) {
        std.debug.print("FAIL sentinel-slice-cross: got {d} want 144\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok sentinel-slice-cross: {d}\n", .{got});
}
