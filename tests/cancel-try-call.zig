const std = @import("std");
const Heap = @import("lib/Heap.zig");
// Cancel x error-union result: the callee's return value is a plain value in the result slot, and
// `DriveStatus` carries only yielded/done -- an error never rides that channel. The call site's done-path
// guard therefore treats success and error alike: with a cancel pending it cuts before the caller's
// own code, and `try` (an error-union probe plus a branch) is caller code.
// This pins the leaf-callee half: the leaf senses the cancel and returns an ERROR, the caller's probe
// must never run, and the error is abandoned. `catch` with a counter stands in for `try` -- it is the
// same probe with an observation point (a bare `const v = try f()` has nowhere to observe), and the z lowering pass
// requires the arm to USE the error, so the arm inspects it rather than dropping it.
// The compositor-callee half lives in tests/cancel-try-chain.zig (a chain with probes at both levels), and
// tests/cancel-no-tail-effects.zig pins the same chain without probes.
// Observable state, not `.done`: reading an inactive union field after a cancel would read 0xAA
// (tests/zfn-error-union-cancel.zig documents the same trap).
pub const ZContext = struct {
    pub const Result = anyerror!u32;
    pub const ResumeArg = void;
};

const E = error{Cal};

// Leaf: senses the cancel request and returns an ERROR anyway. Cooperatively that is its call, and the
// caller must never see the error on the cancel path.
var leaf_err_returned_error: u32 = 0;
zfn leaf_err() E!u32 {
    @yield();
    if (@task().canceling) {
        leaf_err_returned_error += 1;
        return error.Cal;
    }
    return 7;
}

// Root compositor: probes the leaf's result. On the cancel path the guard cuts the site's tail first, so
// neither the probe's catch arm nor the code after it runs.
var leaf_caller_caught: u32 = 0;
var leaf_caller_tail: u32 = 0;
zfn leaf_caller() anyerror!u32 {
    const v = zcall leaf_err() catch |err| blk: {
        leaf_caller_caught += 1;
        break :blk if (err == error.Cal) @as(u32, 0) else 1;
    };
    leaf_caller_tail += 1;
    return v;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();

    const t = try @spawn(alloc, leaf_caller, .{});
    defer t.free(alloc);
    @cancel(t, {});
    while (t.state == .yielded) @resume(t, {});
    if (t.state != .canceled) return error.WantCanceled;
    if (leaf_err_returned_error != 1) return error.LeafNeverReturnedError;
    if (leaf_caller_caught != 0) return error.CallerProbeRan;
    if (leaf_caller_tail != 0) return error.CallerTailRan;

    std.debug.print("ok cancel-try-call\n", .{});
}
