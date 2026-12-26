// A live plain defer whose body leaves only no-runtime debug records, or a live errdefer with an
// empty body, still gives the zcall site a cleanup body (the latter analyzes to zero AIR members,
// so no payload range is attached). Neither has anything observable to run on cancel, so the
// pure-tail site may still elide its cancel guard; the runtime path stays identical.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn leaf() u32 {
    @yield();
    return 42;
}

zfn worker() u32 {
    defer {
        _ = 1;
    }
    return zcall leaf();
}

zfn errdefer_worker() u32 {
    errdefer {}
    return zcall leaf();
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();

    const normal = try @spawn(alloc, worker, .{});
    defer normal.free(alloc);
    while (normal.state == .yielded) @resume(normal, {});
    switch (normal.state) {
        .done => |value| if (value != 42) return error.Want42,
        else => return error.WantDone,
    }

    const canceled = try @spawn(alloc, worker, .{});
    defer canceled.free(alloc);
    if (canceled.state != .yielded) return error.WantYielded;
    @cancel(canceled, {});
    while (canceled.state == .yielded) @resume(canceled, {});
    if (canceled.state != .canceled) return error.WantCanceled;

    const err_normal = try @spawn(alloc, errdefer_worker, .{});
    defer err_normal.free(alloc);
    while (err_normal.state == .yielded) @resume(err_normal, {});
    switch (err_normal.state) {
        .done => |value| if (value != 42) return error.ErrWant42,
        else => return error.WantDoneErr,
    }

    const err_canceled = try @spawn(alloc, errdefer_worker, .{});
    defer err_canceled.free(alloc);
    if (err_canceled.state != .yielded) return error.WantYieldedErr;
    @cancel(err_canceled, {});
    while (err_canceled.state == .yielded) @resume(err_canceled, {});
    if (err_canceled.state != .canceled) return error.WantCanceledErr;
}
