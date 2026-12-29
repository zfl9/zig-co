const std = @import("std");
const Heap = @import("lib/Heap.zig");
// An ordinary call result snapshotted across a suspend: `const v = g(x)` keeps 2 while `x` is
// written to 5 afterwards (g is pure).
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
fn g(y: u32) u32 {
    return y * 2;
}
zfn job() u32 {
    var x: u32 = 1;
    const v = g(x);
    x = 5;
    @yield();
    return v;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    if (got != 2) {
        std.debug.print("FAIL function-call-snapshot-cross: got {d} want 2\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok function-call-snapshot-cross: {d}\n", .{got});
}
