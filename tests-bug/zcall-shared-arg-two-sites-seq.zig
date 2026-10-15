const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

// Booked 2026-10-15 (R3-06). One cross-suspend value passed as an argument to two z_call
// stations: the second setup store reads the load placed for the first station, which does not
// dominate it. The flat emitter commits (no marker residue), then LLVM aborts with
//   Instruction does not dominate all uses!  (load %30 / store %30)
//   LLVM ERROR: Broken module found, compilation aborted!
// Root cause: relinkSiteArgs (z_lower.zig) relinks every site's argument copy instead of only
// the current site's; both the placeReads (value container) and the spill rewrite call sites
// have the same bug. The cond_br-arm form of the same shape is booked beside this file.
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
    const a = z_call child(v);
    const b = z_call child(v);
    return a + b;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{@as(bool, true)});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 2) return error.SnapshotViolation;
}
