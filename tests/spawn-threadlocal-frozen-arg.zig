// A `@spawn` argument that is a `threadlocal` address, with the task's later drives on a second
// thread. Expect: main 42, worker 0.
//
// `z-spec.md` §6.9 names the argument's evaluation point: a `@spawn` argument is evaluated at the
// spawn point, on the spawning thread, and written into the root frame's `params` slot before the
// first drive. The callee therefore reads a *value* -- the main thread's `g` -- for as long as the
// task lives, whatever thread drives it afterwards. The store after the suspension runs on the
// worker, and still writes the spawning thread's instantiation.
//
// Contrast `tests/zcall-store-delivery-threadlocal-cross-thread.zig`: there the destination is a
// place, so the completing drive names the instantiation; here the argument is a value, so the
// spawn point does. A per-drive re-evaluation of the argument would flip these two assertions, and
// that semantics is refused in `docs/closed-issues.md`.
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
    const t = try @spawn(heap.allocator(), store_arg, .{&g});
    defer t.free(heap.allocator());
    if (t.state != .yielded) return error.WantParked;
    var shared = Shared{ .task = t };
    const worker = try std.Thread.spawn(.{}, drive, .{&shared});
    worker.join();
    if (shared.worker_g != 0) return error.WorkerInstanceWritten;
    if (g != 42) return error.SpawnedInstanceLost;
}
