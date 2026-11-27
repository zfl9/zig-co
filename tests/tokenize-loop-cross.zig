const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// A std.mem.tokenizeAny loop with one @yield per token (an iterator across segments xN).
// Expect: 42 (4*10+2).

zfn job() u32 {
    const text = "  a b  c d ";
    var it = std.mem.tokenizeAny(u8, text, " ");
    var n: u32 = 0;
    while (it.next()) |_| {
        n += 1;
        _ = @yield();
    }
    return n * 10 + 2;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 42) {
        std.debug.print("FAIL tokenize-loop-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok tokenize-loop-cross: {d}\n", .{got});
}
