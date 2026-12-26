// A pure-return `zcall` site still keeps its cancel guard when a plain defer or an errdefer is live
// at the site: the guard's cancel arm is what runs that cleanup. The `zcall-tail-cancel` gate pins
// the guards in the pre-optimization IR (and their cold cleanup-arm markers); this case pins the
// observable half -- the live cleanup runs exactly once on the cancel path, before the terminal
// `.canceled`, and does not run on the normal path.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

var g_cleanup: u32 = 0;
var g_err_cleanup: u32 = 0;

zfn callee(v: u32) u32 {
    @yield();
    return v + 1;
}

zfn worker(v: u32) u32 {
    defer g_cleanup += 1;
    return zcall callee(v);
}

zfn errdefer_worker(v: u32) u32 {
    errdefer g_err_cleanup += 1;
    return zcall callee(v);
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();

    const normal = try @spawn(alloc, worker, .{41});
    while (normal.state == .yielded) @resume(normal, {});
    switch (normal.state) {
        .done => |value| if (value != 42) return error.Want42,
        else => return error.WantDone,
    }
    if (g_cleanup != 1) return error.CleanupNotRunOnDone;
    normal.free(alloc);

    g_cleanup = 0;
    const canceled = try @spawn(alloc, worker, .{7});
    switch (canceled.state) {
        .yielded => {},
        else => return error.WantYielded,
    }
    @cancel(canceled, {});
    while (canceled.state == .yielded) @resume(canceled, {});
    switch (canceled.state) {
        .canceled => {},
        else => return error.WantCanceled,
    }
    if (g_cleanup != 1) return error.CleanupNotRunOnCancel;
    canceled.free(alloc);

    const err_normal = try @spawn(alloc, errdefer_worker, .{41});
    while (err_normal.state == .yielded) @resume(err_normal, {});
    switch (err_normal.state) {
        .done => |value| if (value != 42) return error.ErrWant42,
        else => return error.WantDoneErr,
    }
    if (g_err_cleanup != 0) return error.ErrdeferNotRunOnDone;
    err_normal.free(alloc);

    g_err_cleanup = 0;
    const err_canceled = try @spawn(alloc, errdefer_worker, .{7});
    switch (err_canceled.state) {
        .yielded => {},
        else => return error.WantYieldedErr,
    }
    @cancel(err_canceled, {});
    while (err_canceled.state == .yielded) @resume(err_canceled, {});
    switch (err_canceled.state) {
        .canceled => {},
        else => return error.WantCanceledErr,
    }
    if (g_err_cleanup != 1) return error.ErrdeferNotRunOnCancel;
    err_canceled.free(alloc);
}
