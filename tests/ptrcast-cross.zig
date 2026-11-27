const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// @ptrCast same-width reinterpret (u32 -> u8 LE low byte) with a deref across a suspend.
// Expect: 52 (0x34=52, x86_64 little endian).

zfn job() u32 {
    var x: u32 = 0x1234;
    const p: *u8 = @as(*u8, @ptrCast(&x));
    _ = @yield();
    return p.*;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 52) {
        std.debug.print("FAIL ptrcast-cross: got {d} want 52\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok ptrcast-cross: {d}\n", .{got});
}
