// A cross-suspend error-union value fed to a `switch` over the error set: the payload of the
// chosen prong is read after the suspend, so both the unwrapped payload and the arm's own
// unreachable tail have to survive the resume edge. Expect 100 + 12 = 112.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
const E = error{ TooBig, TooSmall };
zfn maybe(v: u32) E!u32 {
    _ = @yield();
    if (v > 10) return error.TooBig;
    return v;
}
// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    _ = @yield();
}
zfn worker(n: u32) u32 {
    const v = zcall maybe(n) catch |err| switch (err) {
        error.TooBig => 111,
        error.TooSmall => 0,
    };
    _ = zcall yield_leaf();
    return v + 1;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{@as(u32, 77)});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 112) return error.Want112;
}
