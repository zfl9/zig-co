const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// A scalar switch result across a suspend plus a snapshot kept after the source variable is written.
// Expect: 23 (r=20 snapshot, n=3).

zfn job() u32 {
    var n: u8 = 2;
    const r: u32 = switch (n) {
        1 => 10,
        2 => 20,
        else => 0,
    };
    n = 3;
    _ = @yield();
    return r + n;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 23) {
        std.debug.print("FAIL switch-scalar-cross: got {d} want 23\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok switch-scalar-cross: {d}\n", .{got});
}
