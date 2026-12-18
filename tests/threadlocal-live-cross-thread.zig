// A suspension separates two live `threadlocal` accesses, and the resumed drive runs on a second
// thread. The pre-suspend write uses the main thread's instance; the post-suspend `runtime_nav_ptr`
// is emitted after the continuation, so it derives the worker thread's instance on the resuming
// drive. Expect: main 1, worker 2, result 2.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

threadlocal var g: u32 = 0;

zfn job() u32 {
    g = 1;
    @yield();
    g = 2;
    return g;
}

const Shared = struct {
    task: ?*@Task() = null,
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
    const t = try @spawn(heap.allocator(), job, .{});
    defer t.free(heap.allocator());
    if (t.state != .yielded) return error.WantParked;
    if (g != 1) return error.MainPreSuspendLost;
    var shared = Shared{ .task = t };
    const worker = try std.Thread.spawn(.{}, drive, .{&shared});
    worker.join();
    if (t.state != .done) return error.NotDone;
    if (shared.worker_g != 2) return error.WorkerLiveAccessLost;
    if (g != 1) return error.MainInstanceChanged;
    if (t.state.done != 2) return error.ResultMismatch;
}
