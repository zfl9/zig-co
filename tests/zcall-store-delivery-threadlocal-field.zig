// A `zcall` result whose destination is a field of a `threadlocal struct`, driven to completion from
// a second thread: the place is a `runtime_nav_ptr` root plus a field projection, and both the
// sampling and the projection belong to the thread running the delivery. Expect: worker 42, main 0.
//
// The corpus pins the composition's two halves separately -- the `nav` root with no step in
// `tests/zcall-store-delivery-threadlocal-target.zig`, a field projection over promoted storage in
// `...-derived-field.zig` -- and this case is the composition itself: `compileDeliveryPlace` accepts
// a projection over the `runtime_nav_ptr` leaf, so the delivery stays `direct` and
// `replayDeliveryPlace` emits the nav after the continuation label and projects off that. The count
// line in `check-placement-reach.py` (`direct=1 stack=0`) is the pin; a refusal would keep the same
// values through the caller-side slot.
//
// The drive matters for the same reason as `...-threadlocal-cross-thread.zig`: a builtin copied into
// the body at the first drive names the main thread's instantiation, so driving from the worker is
// what makes the two answers differ. Reading the source's instruction instead of replaying the nav
// would leave the worker's field at 0 and write the main thread's.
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
