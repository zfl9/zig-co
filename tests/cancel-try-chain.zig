const std = @import("std");
const Heap = @import("lib/Heap.zig");
// The chain half of the cancel x error-union semantics: a root compositor probes a compositor
// callee (catch), and that compositor in turn probes a leaf (try). A cancel must cut both call sites, so no
// probe, arm or tail runs anywhere in the chain, and the task ends .canceled.
// The single-call-site half lives in tests/cancel-try-call.zig; tests/cancel-no-tail-effects.zig pins the
// same chain without probes. Together they show the guard is about the call site, not about the callee's
// kind: a leaf that returns an error and a compositor that is force-unwound (its own result never written)
// reach the caller exactly alike.
// The state is the observable contract, not .done: the root's result type is an error union and after a
// cancel its .done payload is unreachable (0xAA in Debug, see tests/zfn-error-union-cancel.zig).
pub const ZContext = struct {
    pub const Result = anyerror!u32;
    pub const ResumeArg = void;
};

const E = error{Deep};

// Leaf: senses the cancel and returns an ERROR, so the failure is real and not merely unwritten.
var leaf_err_seen: u32 = 0;
var leaf_tail: u32 = 0;
zfn leaf() E!u32 {
    @yield();
    if (@task().canceling) {
        leaf_err_seen += 1;
        return error.Deep;
    }
    leaf_tail += 1;
    return 41;
}

// Middle compositor: probes the leaf with the literal `try` form.
var inner_tail: u32 = 0;
zfn inner_comp() anyerror!u32 {
    const v = try zcall leaf();
    inner_tail += 1;
    return v + 1;
}

// Root compositor: probes the compositor callee, discarding the error by OMITTING the capture -- `_ = err;` is
// rejected upstream with "error set is discarded" (Sema's zirEnsureResultNonError), and a dummy
// `catch |_|` is rejected too ("discard of error capture; omit it instead").
var outer_arm: u32 = 0;
var outer_tail: u32 = 0;
zfn comp_caller() anyerror!u32 {
    const v = zcall inner_comp() catch blk: {
        outer_arm += 1;
        break :blk 0;
    };
    outer_tail += 1;
    return v;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, comp_caller, .{});
    defer task.free(alloc);
    @cancel(task, {});
    while (task.state == .yielded) @resume(task, {});
    if (task.state != .canceled) return error.WantCanceled;
    if (leaf_err_seen != 1) return error.LeafNeverReturnedError;
    if (leaf_tail != 0) return error.LeafTailRan;
    if (inner_tail != 0) return error.InnerTailRan;
    if (outer_arm != 0) return error.OuterArmRan;
    if (outer_tail != 0) return error.OuterTailRan;
    std.debug.print("ok cancel-try-chain\n", .{});
}
