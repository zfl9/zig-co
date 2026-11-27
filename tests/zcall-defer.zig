const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// defer interleaved with multiple z_calls (a user scenario):
//   defer registration is expanded at compile time on the return path (in reverse); a suspend
//   (jumping to lexit) bypasses
//   the defer -- after resume it continues, and the final return runs d3 d2 d1 in reverse order.
//   a uses var (an explicit type -> frame-slot promotion) across later suspend points; a const
//   across a suspend is not
//   supported yet (variable spill-on-demand is a pending item -- the compiler aborts).
zfn leaf(v: u32) u32 {
    _ = @yield();
    return v * 10;
}
zfn worker() u32 {
    defer std.debug.print("d1 ", .{});
    var a: u32 = zcall leaf(1); // suspend point 1 (leaf's first suspend is consumed by @spawn)
    _ = &a;
    defer std.debug.print("d2 ", .{});
    // suspend point 2; b does not cross a suspend (used directly in the return)
    const b = zcall leaf(2);
    defer std.debug.print("d3 ", .{});
    return a + b;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    // leaf(1) finishes -> worker suspends in leaf(2); leaf(2) finishes -> return ->
    // d3 d2 d1. Drive exactly to completion (re-driving done is UB).
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 30) return error.Want30;
}
