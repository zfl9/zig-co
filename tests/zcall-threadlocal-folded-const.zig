// A `threadlocal` address taken into a never-address-taken `const` and used as a `zcall` store's
// destination, with the rest of the task driven on a second thread. Expect: main 42, worker 0.
//
// This pins the frozen-value rule of `z-spec.md` §6.9 even when the frontend folds the binding:
// the AIR holds no slot and no load for `p`, so the store's destination operand is the
// `runtime_nav_ptr` from the entry block. That address was derived before the suspension and is a
// normal spill value, so the completing drive's store writes the main thread's instantiation.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

threadlocal var g: u32 = 0;

zfn idx(v: u32) u32 {
    @yield();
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
    while (t.state == .yielded) @resume(t, {});
    if (t.state != .done) return;
    shared.worker_g = g;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const t = try @spawn(heap.allocator(), store_through_folded_binding, .{});
    defer t.free(heap.allocator());
    if (t.state != .yielded) return error.WantParked;
    var shared = Shared{ .task = t };
    const worker = try std.Thread.spawn(.{}, drive, .{&shared});
    worker.join();
    if (shared.worker_g != 0) return error.WorkerInstanceWritten;
    if (g != 42) return error.MainInstanceStoreLost;
}
