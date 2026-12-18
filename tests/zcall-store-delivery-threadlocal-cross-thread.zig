// A `zcall` result whose destination is a `threadlocal var`, driven to completion from a second
// thread: the destination address was derived before the suspension, so it is a frozen spill value
// pointing at the main thread's instantiation. Expect: main 42, worker 0.
//
// This is the cross-thread reading of `tests/zcall-store-delivery-threadlocal-target.zig`. The
// callee writes the caller-side result slot; the caller tail loads it and executes the source
// store on the worker drive, but the saved TLS destination still names the main thread's `g`.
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
    if (shared.worker_g != 0) return error.WorkerInstanceWritten;
    if (g != 42) return error.MainInstanceStoreLost;
}
