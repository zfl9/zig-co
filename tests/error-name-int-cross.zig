const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// @errorName first slice byte plus @intFromError across a suspend.
// Expect: 65 ('A').
const E = error{Alpha};
zfn job() u32 {
    const e: E = error.Alpha;
    const nm = @errorName(e);
    const i = @intFromError(e);
    @yield();
    return nm[0] + (i & 0);
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    if (got != 65) {
        std.debug.print("FAIL error-name-int-cross: got {d} want 65\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok error-name-int-cross: {d}\n", .{got});
}
