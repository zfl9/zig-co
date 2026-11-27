const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// Probe: @constCast removes const, then the pointer deref crosses a suspend.
// Expect: the normal 6.
zfn job() u32 {
    var x: u32 = 5;
    const p: *const u32 = &x;
    const q = @constCast(p);
    @yield();
    return q.* + 1;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    if (got != 6) {
        std.debug.print("FAIL p11-constcast-cross: got {d} want 6\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok p11-constcast-cross: {d}\n", .{got});
}
