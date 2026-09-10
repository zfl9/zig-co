const std = @import("std");
// comptime condition branch x @yield: the comptime constant do_cancel decides which branch runs; each branch
// assigns an initial value -> @yield -> then accumulates. Verifies branch frame synthesis and
// cross-segment values after comptime folding.
// (2026-09-03 correction: an earlier assertion had want 1/2 wrong -- v += 10/20 after ignoring the yield;
// the behavior was always correct: the true branch is 1+10=11, the false branch 2+20=22.)
z_fn worker(comptime do_cancel: bool) u32 {
    var v: u32 = 0;
    if (comptime do_cancel) {
        v = 1;
        @yield();
        v += 10;
    } else {
        v = 2;
        @yield();
        v += 20;
    }
    return v;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r1 = try @spawn(a, worker, .{true});
    while (@resume(r1) == 0) {}
    if (r1.result != 11) @panic("comptime cancel true fail");
    const r2 = try @spawn(a, worker, .{false});
    while (@resume(r2) == 0) {}
    if (r2.result != 22) @panic("comptime cancel false fail");
    std.debug.print("ok cancel-comptime-cond: 11/22\n", .{});
}
