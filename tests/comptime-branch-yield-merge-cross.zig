const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// A1: @yield inside a comptime branch, merged afterwards and used (P1; branch-promote does not
// cover comptime conditions)
// if (comptime cond) { @yield(); } else { @yield(); } then a merged cross-segment value is used;
// verifies dispatch and reload for comptime-condition branches (both branches are suspend points,
// so the merged result needs a frame slot).
zfn worker(comptime cond: bool, x: u32) u32 {
    var v: u32 = x;
    if (comptime cond) {
        v += 1;
        _ = @yield();
        v += 2;
    } else {
        v += 10;
        _ = @yield();
        v += 20;
    }
    return v;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const a = gpa.allocator();
    const t1 = try @spawn(a, worker, .{ true, 5 });
    defer t1.free(a);
    while (t1.state == .yielded) @resume(t1, .{});
    // true: 5+1=6, yield, 6+2=8
    if (t1.state.done != 8) return error.TrueBranchFail;
    const t2 = try @spawn(a, worker, .{ false, 5 });
    defer t2.free(a);
    while (t2.state == .yielded) @resume(t2, .{});
    // false: 5+10=15, yield, 15+20=35
    if (t2.state.done != 35) return error.FalseBranchFail;
}
