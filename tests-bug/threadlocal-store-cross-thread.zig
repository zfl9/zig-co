// A zfn that stores a `zcall` result into a `threadlocal var`, driven to completion from a second
// thread. The source's `g` names the executing thread's instance, and the store runs in the worker's
// drive, so the worker's instance is the one it must write. Expect: worker 42, main 0.
//
// Today the store's destination is the `runtime_nav_ptr` value the first drive computed (Sema lowers
// a thread-local nav to that instruction), and the delivery falls back to the caller-side slot, so the
// value is parked in the frame's `locals` slot on the first drive and re-loaded on the resumed one.
// Freezing a per-thread address into the frame makes the worker's drive write the *main* thread's
// instance: this case reports `error.WorkerStoreLost` (worker 0) and, were that check absent,
// `error.MainInstanceWritten` (main 42). The refusal of a `direct` store delivery for a `threadlocal`
// destination does not cover this path -- it only keeps the child from writing the destination itself.
//
// Booked in `docs/open-issues.md`: `runtime_nav_ptr` is currently classified as an ordinary
// definition, so the spill plan parks a per-thread address across the suspension. The two candidate
// contracts (re-derive the address per drive, or declare a task thread-affine) are recorded there.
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
    while (t.state == .yielded) @resume(t, .{});
    if (t.state != .done) return;
    shared.worker_g = g;
}

pub fn main() !void {
    var gpa: std.heap.GeneralPurposeAllocator(.{}) = .{};
    const t = try @spawn(gpa.allocator(), store_threadlocal, .{});
    if (t.state != .yielded) return error.WantParked;
    var shared = Shared{ .task = t };
    const worker = try std.Thread.spawn(.{}, drive, .{&shared});
    worker.join();
    if (shared.worker_g != 42) return error.WorkerStoreLost;
    if (g != 0) return error.MainInstanceWritten;
}
