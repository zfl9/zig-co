const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

// Booked 2026-10-15 (R3-06). Same shape as zcall-shared-arg-two-sites-seq, but the two stations
// sit in different cond_br arms: the else-arm setup stores the load placed in the then arm, and
// verifyEmittedBody sees the missing dominance (decline step=emit-verify-dominance) instead of
// letting LLVM abort. A legitimate shape, so the rejection is a false decline; it shares the
// relinkSiteArgs root cause with the crash case beside it.
// Expected after the fix: compiles and runs, done == 2.
z_fn child(v: u32) u32 {
    _ = @yield();
    return v;
}

z_fn worker(c: bool) u32 {
    const v = blk: {
        if (c) break :blk @as(u32, 1);
        break :blk @as(u32, 2);
    };
    var sum: u32 = 0;
    if (!c) {
        sum = z_call child(v);
    } else {
        sum = z_call child(v);
    }
    return sum + 1;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{@as(bool, true)});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 2) return error.SnapshotViolation;
}
