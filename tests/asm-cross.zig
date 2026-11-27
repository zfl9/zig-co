const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// asm volatile register constraints operating on a local in the frame, across a suspend.
// Expect: 42 (21 shifted left by 1).

zfn job() u32 {
    var x: u32 = 21;
    asm volatile ("shl $1, %[v]"
        : [v] "+r" (x),
    );
    const v = x;
    _ = @yield();
    return v;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 42) {
        std.debug.print("FAIL asm-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok asm-cross: {d}\n", .{got});
}
