const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// The normal path of @panic after a suspend inside a zfn (crash=false).
// Expect: 42. For the true path see panic-zfn-probe (a behavior observation).
zfn job(crash: bool) u32 {
    _ = @yield();
    if (crash) @panic("zfn-panic-probe");
    return 42;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{false});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 42) {
        std.debug.print("FAIL panic-zfn-safe: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok panic-zfn-safe: {d}\n", .{got});
}
