const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
const TaskPtr = *@Task();
z_fn worker(v: u32) u32 {
    _ = @yield();
    return v + 1;
}
// Driving another task from a defer body works: the drive-layer pseudo-instructions (@resume/@cancel/@spawn)
// are not gated by the defer depth, because they never suspend the deferring actor -- the defer
// runs at scope exit and simply drives a different task to completion. Contrast the suspend
// primitives, which are rejected inside defer/errdefer (rej-defer-suspend / rej-defer-zcall).
fn driver(t: TaskPtr) u32 {
    defer {
        if (t.state == .yielded) @resume(t, .{});
    }
    return 0;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa_state.allocator();
    const t = try @spawn(a, worker, .{@as(u32, 41)});
    _ = driver(t);
    switch (t.state) {
        .done => |v| if (v != 42) return error.Want42,
        else => return error.WantDone,
    }
    std.debug.print("ok: resume inside defer\n", .{});
}
