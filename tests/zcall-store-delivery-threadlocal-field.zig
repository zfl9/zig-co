// A `zcall` result stored into a field of a `threadlocal struct`, driven to completion from a
// second thread. Expect: worker 42, main 0.
//
// The callee writes the caller-side result slot, and the caller tail loads it and stores through
// the thread-local field pointer. The TLS address is rematerialized at the crossing reader so the
// worker's drive writes the worker thread's instance, not the main thread's. The placement line in
// `check-placement-reach.py` (`stack=1`) is the pin; a refusal would still produce the same values
// through the caller-side slot.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

const Counter = struct { hits: u32, note: u32 };
threadlocal var g: Counter = .{ .hits = 0, .note = 0 };

zfn idx(v: u32) u32 {
    @yield();
    return v;
}

zfn store_threadlocal_field() u32 {
    g.hits = zcall idx(42);
    return g.hits;
}

const Shared = struct {
    task: ?*@Task() = null,
    /// The worker thread's own `g.hits` after it drove the task to completion.
    worker_hits: u32 = 0,
};

fn drive(shared: *Shared) void {
    const t = shared.task.?;
    while (t.state == .yielded) @resume(t, {});
    if (t.state != .done) return;
    shared.worker_hits = g.hits;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const t = try @spawn(heap.allocator(), store_threadlocal_field, .{});
    defer t.free(heap.allocator());
    if (t.state != .yielded) return error.WantParked;
    var shared = Shared{ .task = t };
    const worker = try std.Thread.spawn(.{}, drive, .{&shared});
    worker.join();
    if (shared.worker_hits != 42) return error.WorkerStoreLost;
    if (g.hits != 0) return error.MainInstanceWritten;
}
