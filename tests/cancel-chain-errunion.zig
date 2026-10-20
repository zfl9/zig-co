const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = error{No}!u32;
    pub const ResumeArg = struct {};
};
// The dangerous shape: an error-union chain. `try` on a result the unwound callee never wrote
// would read an undefined error union, so the branch taken depends on garbage -- a silent wrong
// answer rather than a visible failure. Each level must unwind on its own (the cancel guard), running
// the defers it had entered. Pinned (2026-09-17): both defers run once, terminal state `.canceled`.
var g_o: u32 = 0;
var g_m: u32 = 0;
z_fn leaf() error{No}!u32 {
    _ = @yield();
    return 7;
}
z_fn middle() error{No}!u32 {
    defer g_m += 1;
    const r = try z_call leaf();
    return r + 1;
}
z_fn outer() error{No}!u32 {
    defer g_o += 1;
    const r = try z_call middle();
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
