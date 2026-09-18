const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = Pair;
    pub const ResumeArg = struct {};
};
// Composite-type locals (struct) across a suspend (second stage: decl_val lazy declaration type
// analysis promotes the frame slot)
const Pair = struct { a: u32, b: u32 };
z_fn worker() Pair {
    var p: Pair = .{ .a = 1, .b = 2 };
    p.a += 5;
    _ = @yield();
    p.b += 7;
    _ = @yield();
    return p;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    // Re-driving a done task is UB, so drive exactly to completion.
    while (rt.state == .yielded) @resume(rt, .{});
    // p.a=1+5=6, p.b=2+7=9 -- both frame slots survive their own segment
    if (rt.state.done.a != 6) return error.WantA6;
    if (rt.state.done.b != 9) return error.WantB9;
}