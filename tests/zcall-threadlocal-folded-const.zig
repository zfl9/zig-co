// A `threadlocal` address taken into a never-address-taken `const` and used as a `zcall` store's
// destination, with the rest of the task driven on a second thread. Expect: worker 42, main 0.
//
// This pins the folded-binding rule of `z-spec.md` §6.9: the frontend folds a `const` binding into
// its use when it is never address-taken, so the AIR holds no slot and no load for `p` -- the
// store's destination operand *is* the `runtime_nav_ptr` from the entry block. That makes the
// destination a place, and a place is derived in the drive that performs the store, so the
// completing drive's instantiation is the one written. The same shape with the address routed
// through storage (`var p` with an assignment, or a call result) is a value and writes the
// evaluation point's instantiation instead -- `tests/zcall-threadlocal-frozen-arg.zig`.
//
// The two answers differ, and this case exists so the difference stays the contract's rather than
// an accident: `docs/closed-issues.md` refuses a lowering that would intervene in the fold, and
// `docs/open-issues.md` is not the place to relitigate it. Both halves are asserted, so a change
// that makes `const` behave like `var` fails here rather than passing quietly.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

threadlocal var g: u32 = 0;

zfn idx(v: u32) u32 {
    _ = @yield();
    return v;
}

zfn store_through_folded_binding() u32 {
    const p: *u32 = &g;
    p.* = zcall idx(42);
    return 0;
}

const Shared = struct {
    task: ?*@Task() = null,
    /// The worker thread's own `g` after it drove the task to completion.
    worker_g: u32 = 0,
};

fn drive(shared: *Shared) void {
    const t = shared.task.?;
    while (t.state == .yielded) @resume(t, .{});
    if (t.state != .done) return;
    shared.worker_g = g;
}

pub fn main() !void {
    var gpa: std.heap.GeneralPurposeAllocator(.{}) = .{};
    const t = try @spawn(gpa.allocator(), store_through_folded_binding, .{});
    if (t.state != .yielded) return error.WantParked;
    var shared = Shared{ .task = t };
    const worker = try std.Thread.spawn(.{}, drive, .{&shared});
    worker.join();
    if (shared.worker_g != 42) return error.PlaceSideLost;
    if (g != 0) return error.FoldedInstanceWritten;
}
