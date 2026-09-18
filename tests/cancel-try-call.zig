const std = @import("std");
// Cancel x error-union result: the callee's return value is a plain value in the result slot, and
// `ActorRet` carries only yielded/done -- an error never rides that channel. The station's done-road
// guard therefore treats success and error alike: with a cancel pending it cuts before the caller's
// own code, and `try` (an error-union probe plus a branch) is caller code.
// This pins the leaf-callee half: the leaf senses the cancel and returns an ERROR, the caller's probe
// must never run, and the error is abandoned. `catch` with a counter stands in for `try` -- it is the
// same probe with an observation point (a bare `const v = try f()` has nowhere to observe), and zpass
// requires the arm to USE the error, so the arm inspects it rather than dropping it.
// The comp-callee half is already pinned by tests/cancel-no-tail-effects.zig: a three-level chain whose
// middle comp is force-unwound asserts the unwritten result is never read and no tail runs.
// Observable state, not `.done`: reading an inactive union field after a cancel would read 0xAA
// (tests/zfn-erru-cancel.zig documents the same trap).
pub const ztask_meta = struct {
    pub const ResultType = anyerror!u32;
    pub const ResumeArg = struct {};
};

const E = error{Cal};

// Leaf: senses the cancel request and returns an ERROR anyway. Cooperatively that is its call, and the
// caller must never see the error on the cancel path.
var leaf_err_returned_error: u32 = 0;
z_fn leaf_err() E!u32 {
    _ = @yield();
    if (@task().canceling) {
        leaf_err_returned_error += 1;
        return error.Cal;
    }
    return 7;
}

// Root comp: probes the leaf's result. On the cancel path the guard cuts first, so neither the probe's
// arm nor the tail runs.
var leaf_caller_caught: u32 = 0;
var leaf_caller_tail: u32 = 0;
z_fn leaf_caller() anyerror!u32 {
    const v = z_call leaf_err() catch |err| blk: {
        leaf_caller_caught += 1;
        break :blk if (err == error.Cal) @as(u32, 0) else 1;
    };
    leaf_caller_tail += 1;
    return v;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();

    const t = try @spawn(alloc, leaf_caller, .{});
    @cancel(t, .{});
    while (t.state == .yielded) @resume(t, .{});
    if (t.state != .canceled) return error.WantCanceled;
    if (leaf_err_returned_error != 1) return error.LeafNeverReturnedError;
    if (leaf_caller_caught != 0) return error.CallerProbeRan;
    if (leaf_caller_tail != 0) return error.CallerTailRan;

    std.debug.print("ok cancel-try-call\n", .{});
}
