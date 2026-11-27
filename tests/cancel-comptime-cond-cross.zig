const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// comptime condition branch x @yield: the comptime constant do_cancel decides which branch runs; each branch
// assigns an initial value -> @yield -> then accumulates. Verifies branch frame synthesis and
// cross-segment values after comptime folding.
// (2026-09-03 correction: an earlier assertion had want 1/2 wrong -- v += 10/20 after ignoring the yield;
// the behavior was always correct: the true branch is 1+10=11, the false branch 2+20=22.)
zfn worker(comptime do_cancel: bool) u32 {
    var v: u32 = 0;
    if (comptime do_cancel) {
        v = 1;
        _ = @yield();
        v += 10;
    } else {
        v = 2;
        _ = @yield();
        v += 20;
    }
    return v;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const a = gpa.allocator();
    const r1 = try @spawn(a, worker, .{true});
    defer r1.free(a);
    while (r1.state == .yielded) @resume(r1, .{});
    if (r1.state.done != 11) return error.ComptimeTrueFail;
    const r2 = try @spawn(a, worker, .{false});
    defer r2.free(a);
    while (r2.state == .yielded) @resume(r2, .{});
    if (r2.state.done != 22) return error.ComptimeFalseFail;
    std.debug.print("ok cancel-comptime-cond: 11/22\n", .{});
}
