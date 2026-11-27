const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// comptime var + inline for compile-time unrolling, result across a suspend.
// Expect: 42 (32+10).
// (The original external pow2(comptime) form is rejected in 0.15 as a redundant comptime --
//  a comptime var with inline for inlines into the zfn body, see the t3 verification)
zfn job() u32 {
    comptime var p: u32 = 1;
    inline for (0..5) |_| {
        p *= 2;
    }
    const v = p;
    _ = @yield();
    return v + 10;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 42) {
        std.debug.print("FAIL comptime-var-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok comptime-var-cross: {d}\n", .{got});
}
