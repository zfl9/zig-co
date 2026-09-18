const std = @import("std");
// Pinned (2026-09-18): the sanctioned way to ignore a caught error is to OMIT the capture. Naming an
// error value you never use is an error either way -- `catch |err| { _ = err; ... }` is rejected with
// "error set is discarded" (Sema's zirEnsureResultNonError), and a dummy `catch |_|` is rejected with
// "discard of error capture; omit it instead". Both diagnostics come from upstream Sema, so this is a
// language rule and not a zpass restriction.
// Hand-computed: maybe(77) returns error.Deep, so the arm runs once and produces 0.
pub const ztask_traits = struct {
    pub const ResultType = void;
    pub const ResumeArg = struct {};
};

const E = error{Deep};

var arm_runs: u32 = 0;
var got: u32 = 0;

z_fn maybe(v: u32) E!u32 {
    _ = @yield();
    if (v > 10) return error.Deep;
    return v;
}

z_fn root() void {
    const v = z_call maybe(@as(u32, 77)) catch blk: {
        arm_runs += 1;
        break :blk 0;
    };
    got = v;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, root, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state != .done) return error.WantDone;
    if (arm_runs != 1) return error.ArmNeverRan;
    if (got != 0) return error.WantZero;
    std.debug.print("ok zcall-catch-omit-capture arm_runs={d}\n", .{arm_runs});
}
