const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Probe: a *const fn(u32) u32 pointer value used for an indirect call after a suspend.
// Expect: the normal 42.
const F = *const fn (u32) u32;
var use_dbl: bool = true;
fn dbl(x: u32) u32 {
    return x * 2;
}
fn inc(x: u32) u32 {
    return x + 1;
}
zfn job() u32 {
    var fp: F = undefined;
    if (use_dbl) fp = dbl else fp = inc; // The branch is chosen at runtime (a global var prevents folding)
    const f = fp;
    _ = @yield();
    return f(21);
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 42) {
        std.debug.print("FAIL p04-fp-call-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok p04-fp-call-cross: {d}\n", .{got});
}
