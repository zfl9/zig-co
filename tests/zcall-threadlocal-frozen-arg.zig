// A `threadlocal` address handed to a `zcall` callee as an argument, with the rest of the task
// driven on a second thread. Expect: main 42, worker 0.
//
// `z-spec.md` §6.9 names the sampling point: a `zcall` argument is evaluated once, in the drive that
// first reaches the call site, and the call setup writes it into the callee frame's `params` slot.
// From then on the callee reads a value. The store after the yield therefore runs in the worker's
// drive but writes the main thread's instantiation -- the opposite of
// `tests/zcall-store-delivery-threadlocal-cross-thread.zig`, where the destination is a place and
// the drive that performs the store names the instantiation. Both are the contract's answer, and
// a lowering that re-evaluated the argument on every drive would flip one of them, which
// `docs/closed-issues.md` refuses.
//
// A `const` initializer is the shape this case deliberately does not use: the frontend folds
// `const p = &g` into the store's operand, which turns the destination into a place again and writes
// the completing drive's instantiation -- `tests/zcall-threadlocal-folded-const.zig`, which pins that
// answer as the spec's (`z-spec.md` §6.9, the folded-binding rule).
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

threadlocal var g: u32 = 0;

zfn store_arg(p: *u32) u32 {
    @yield();
    p.* = 42;
    return 0;
}

zfn caller() u32 {
    // The identity coercion stays folded in AIR, so the site still delivers its result directly,
    // while the source shape keeps the site off the pure-tail merge path: the argument transfer
    // this case pins only happens when the site survives. A `noinline` callee would keep the
    // site too, but it also forbids LLVM inlining; the identity `@as` gives up only the Sema-level
    // merge.
    return @as(u32, zcall store_arg(&g));
}

const Shared = struct {
    task: ?*@Task() = null,
    /// The worker thread's own `g` after it drove the task to completion.
    worker_g: u32 = 0,
};

fn drive(shared: *Shared) void {
    const t = shared.task.?;
    while (t.state == .yielded) @resume(t, {});
    if (t.state != .done) return;
    shared.worker_g = g;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const t = try @spawn(heap.allocator(), caller, .{});
    defer t.free(heap.allocator());
    if (t.state != .yielded) return error.WantParked;
    var shared = Shared{ .task = t };
    const worker = try std.Thread.spawn(.{}, drive, .{&shared});
    worker.join();
    if (shared.worker_g != 0) return error.WorkerInstanceWritten;
    if (g != 42) return error.SetupInstanceLost;
}
