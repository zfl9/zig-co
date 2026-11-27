const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Probe: the result of @call(.always_inline, pl, .{6}) across a suspend.
// Expect: the normal 42.
fn pl(x: u32) u32 {
    return x * 7;
}
zfn job() u32 {
    const r = @call(.always_inline, pl, .{6});
    _ = @yield();
    return r;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 42) {
        std.debug.print("FAIL p13-call-mod-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok p13-call-mod-cross: {d}\n", .{got});
}
