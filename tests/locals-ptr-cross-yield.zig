const std = @import("std");
// bug#1 root-cause verification: &i (a frame-slot pointer) is used inside a segment after a suspend
// -- once the frame-slot mechanism
// is restored, address-taking and re-derived references produce a new pointer (no leftover from the
// entry segment). Value assertion: 20.
fn use_ptr(p: *u32) u32 { return p.*; }
z_fn worker() u32 {
    var i: u32 = 10;
    @yield();
    return use_ptr(&i) + i; // Segment 1: &i passed as an argument plus a frame-slot read of i
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    const s1 = @resume(rt);
    const s2 = @resume(rt);
    std.debug.print("s:{d}{d} r={d}\n", .{ s1, s2, rt.result });
    if (rt.result != 20) @panic("value mismatch");
}