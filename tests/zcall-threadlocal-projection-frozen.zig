// A folded `const` pointer into a `threadlocal` array element, used as a `zcall` store's
// destination across a suspension and driven to completion on a second thread. The projected
// pointer is derived before the suspension and saved as an ordinary spill value, so the completed
// store writes the main thread's element. Expect: main 42, worker 0.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

threadlocal var arr: [2]u32 = .{ 0, 0 };

zfn idx(v: u32) u32 {
    @yield();
    return v;
}

zfn store_elem() u32 {
    const p: *u32 = &arr[1];
    p.* = zcall idx(42);
    return 0;
}

const Shared = struct {
    task: ?*@Task() = null,
    worker_g: u32 = 0,
};

fn drive(shared: *Shared) void {
    const t = shared.task.?;
    while (t.state == .yielded) @resume(t, {});
    if (t.state != .done) return;
    shared.worker_g = arr[1];
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const t = try @spawn(heap.allocator(), store_elem, .{});
    defer t.free(heap.allocator());
    if (t.state != .yielded) return error.WantParked;
    var shared = Shared{ .task = t };
    const worker = try std.Thread.spawn(.{}, drive, .{&shared});
    worker.join();
    if (t.state != .done) return error.NotDone;
    if (shared.worker_g != 0) return error.WorkerInstanceWritten;
    if (arr[1] != 42) return error.MainStoreLost;
}
