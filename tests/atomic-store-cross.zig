const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// The walker understands the atomic store's bin shape, so the
// crossing scan no longer refuses the body.
// [Crash variant] @atomicStore across a suspend (p06 crashes on load -- the store control).
// Expect: 5 (global read after the store).
var g: u32 = 0;
zfn job() u32 {
    @atomicStore(u32, &g, 5, .monotonic);
    _ = @yield();
    return g;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 5) {
        std.debug.print("FAIL atomic-store: got {d} want 5\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok atomic-store: {d}\n", .{got});
}
