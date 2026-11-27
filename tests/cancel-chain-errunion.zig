const std = @import("std");
const Heap = @import("lib/Heap.zig");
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
zfn leaf() error{No}!u32 {
    _ = @yield();
    return 7;
}
zfn middle() error{No}!u32 {
    defer g_m += 1;
    const r = try zcall leaf();
    return r + 1;
}
zfn outer() error{No}!u32 {
    defer g_o += 1;
    const r = try zcall middle();
    return r + 100;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, outer, .{});
    defer task.free(alloc);
    @cancel(task, .{});
    while (task.state == .yielded) @resume(task, .{});
    if (task.state != .canceled) return error.WantCanceled;
    if (g_o != 1) return error.OuterDeferSkipped;
    if (g_m != 1) return error.MiddleDeferSkipped;
}
