const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// The cascade the cancel guard demands: every level of a z_call chain must notice the cancel and
// unwind, one level at a time, each running the defers it had entered. The dangerous case is the
// middle level: if it did not unwind it would read the result of a callee that unwound without
// writing it (undef), so the tail would compute from garbage instead of failing loudly. Pinned (2026-09-17): both g_m and g_o must be 1, terminal state `.canceled`, and neither tail may run.
var g_o: u32 = 0;
var g_m: u32 = 0;
z_fn leaf() u32 {
    _ = @yield();
    return 7;
}
z_fn middle() u32 {
    defer g_m += 1;
    const r = z_call leaf();
    return r + 1;
}
z_fn outer() u32 {
    defer g_o += 1;
    const r = z_call middle();
    return r + 100;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, outer, .{});
    @cancel(rt, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state != .canceled) return error.WantCanceled;
    if (g_o != 1) return error.OuterDeferSkipped;
    if (g_m != 1) return error.MiddleDeferSkipped;
}
