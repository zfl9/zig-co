const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// **u32 double pointer double deref across a suspend.
// Expect: 42.

zfn job() u32 {
    var x: u32 = 42;
    var p: *u32 = &x;
    const pp: **u32 = &p;
    @yield();
    return pp.*.*;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    if (got != 42) {
        std.debug.print("FAIL double-pointer-deref-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok double-pointer-deref-cross: {d}\n", .{got});
}
