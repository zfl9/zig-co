// A `zcall` result whose destination is a `threadlocal var`, driven to completion from a second
// thread: the store runs in the worker's drive, so the worker's instantiation is the one it must
// write. Expect: worker 42, main 0.
//
// This is the cross-thread reading of `tests/zcall-store-delivery-threadlocal-target.zig`. The
// destination is a `runtime_nav_ptr`, a place the delivery derives again after the continuation
// label (`compileStoreDestination` answers `.rederived`), so the address the callee receives belongs
// to the thread running that drive. Reading the source's instruction instead would freeze the first
// drive's instantiation into the frame and write the main thread's `g` from the worker's drive, so
// both halves are asserted: the worker's instance must hold 42 and the main thread's must stay 0.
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

zfn store_threadlocal() u32 {
    g = zcall idx(42);
    return g;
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
    const t = try @spawn(heap.allocator(), store_threadlocal, .{});
    defer t.free(heap.allocator());
    if (t.state != .yielded) return error.WantParked;
    var shared = Shared{ .task = t };
    const worker = try std.Thread.spawn(.{}, drive, .{&shared});
    worker.join();
    if (shared.worker_g != 42) return error.WorkerStoreLost;
    if (g != 0) return error.MainInstanceWritten;
}
