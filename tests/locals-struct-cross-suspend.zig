const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = Pair;
    pub const ResumeArg = struct {};
};
// Composite-type locals (struct) across a suspend (second stage: decl_val lazy declaration type
// analysis promotes the frame slot)
const Pair = struct { a: u32, b: u32 };
zfn worker() Pair {
    var p: Pair = .{ .a = 1, .b = 2 };
    p.a += 5;
    _ = @yield();
    p.b += 7;
    _ = @yield();
    return p;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    // Re-driving a done task is UB, so drive exactly to completion.
    while (task.state == .yielded) @resume(task, .{});
    // p.a=1+5=6, p.b=2+7=9 -- both frame slots survive their own segment
    if (task.state.done.a != 6) return error.WantA6;
    if (task.state.done.b != 9) return error.WantB9;
}
