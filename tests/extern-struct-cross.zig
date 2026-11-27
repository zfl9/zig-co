const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// extern struct field snapshot across a suspend plus a write (alignment and layout differ from a
// plain struct).
// Expect: 3005 (3*1000+5).
const E = extern struct { a: u32, b: u16 };
zfn job() u32 {
    var e: E = .{ .a = 5, .b = 3 };
    const v = e.b;
    e.b = 9;
    _ = @yield();
    return v * 1000 + e.a;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 3005) {
        std.debug.print("FAIL extern-struct-cross: got {d} want 3005\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok extern-struct-cross: {d}\n", .{got});
}
