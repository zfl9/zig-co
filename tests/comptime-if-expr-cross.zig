const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// [Crash variant] the `if (comptime true) 42 else 0` expression form (the statement form
// already crashes -- the expression path control).
// Expect: 42.
zfn job() u32 {
    const v = if (comptime true) 42 else 0;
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
    if (got != 42) {
        std.debug.print("FAIL comptime-if-expr: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok comptime-if-expr: {d}\n", .{got});
}
