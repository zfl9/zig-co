const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
const TaskPtr = *@Task();
zfn worker(v: u32) u32 {
    @yield();
    return v + 1;
}
// Driving another task from a defer body works: the drive-layer z instructions (@resume/@cancel/@spawn)
// are not gated by the defer depth, because they never suspend the deferring zfn -- the defer
// runs at scope exit and simply drives a different task to completion. Contrast the suspend
// primitives, which are rejected inside defer/errdefer (rej-defer-suspend / rej-defer-zcall).
fn driver(t: TaskPtr) u32 {
    defer {
        if (t.state == .yielded) @resume(t, {});
    }
    return 0;
}
// A `try` error path clones the live defers into its own body, so a defer that drives
// another task puts a drive-layer z instruction inside the try body; the locator must reach
// try bodies and the write-back must rebuild the Air.Try/TryPtr body window.
fn try_driver(t: TaskPtr, value: anyerror!u32) !u32 {
    defer {
        if (t.state == .yielded) @resume(t, {});
    }
    return try value;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const a = heap.allocator();
    const t = try @spawn(a, worker, .{@as(u32, 41)});
    defer settle_and_free(t, a);
    _ = driver(t);
    switch (t.state) {
        .done => |v| if (v != 42) return error.Want42,
        else => return error.WantDone,
    }
    const t_try = try @spawn(a, worker, .{@as(u32, 7)});
    defer settle_and_free(t_try, a);
    if (try try_driver(t_try, 7) != 7) return error.WantTryPayload;
    switch (t_try.state) {
        .done => |v| if (v != 8) return error.WantTryDone,
        else => return error.WantTryState,
    }
    const t_err = try @spawn(a, worker, .{@as(u32, 9)});
    defer settle_and_free(t_err, a);
    const try_err = try_driver(t_err, error.ResumeInDeferProbe);
    if (try_err) |_| {
        return error.WantTryError;
    } else |err| {
        if (err != error.ResumeInDeferProbe) return error.WantProbeError;
    }
    switch (t_err.state) {
        .done => |v| if (v != 10) return error.WantTryErrDone,
        else => return error.WantTryErrState,
    }
    std.debug.print("ok: resume inside defer\n", .{});
}
