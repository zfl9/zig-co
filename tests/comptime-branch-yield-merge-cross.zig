const std = @import("std");
// A1: @yield inside a comptime branch, merged afterwards and used (P1; branch-promote does not
// cover comptime conditions)
// if (comptime cond) { @yield(); } else { @yield(); } then a merged cross-segment value is used;
// verifies dispatch and reload for comptime-condition branches (both branches are suspend points,
// so the merged result needs a frame slot).
z_fn worker(comptime cond: bool, x: u32) u32 {
    var v: u32 = x;
    if (comptime cond) {
        v += 1;
        @yield();
        v += 2;
    } else {
        v += 10;
        @yield();
        v += 20;
    }
    return v;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r1 = try @spawn(a, worker, .{ true, 5 });
    while (@resume(r1) == 0) {}
    // true: 5+1=6, yield, 6+2=8
    if (r1.result != 8) @panic("true branch fail");
    const r2 = try @spawn(a, worker, .{ false, 5 });
    while (@resume(r2) == 0) {}
    // false: 5+10=15, yield, 15+20=35
    if (r2.result != 35) @panic("false branch fail");
}
