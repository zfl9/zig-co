const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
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
    @yield();
    return f(21);
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    if (got != 42) {
        std.debug.print("FAIL function-pointer-call-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok function-pointer-call-cross: {d}\n", .{got});
}
