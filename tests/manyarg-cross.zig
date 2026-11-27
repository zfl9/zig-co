const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// A 12-parameter zfn (register-spill boundary) summing across a suspend.
// Expect: 78 (1..12).
zfn job(a: u32, b: u32, c: u32, d: u32, e: u32, f: u32, g: u32, h: u32, i: u32, j: u32, k: u32, l: u32) u32 {
    _ = @yield();
    return a + b + c + d + e + f + g + h + i + j + k + l;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{ 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12 });
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 78) {
        std.debug.print("FAIL manyarg-cross: got {d} want 78\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok manyarg-cross: {d}\n", .{got});
}
