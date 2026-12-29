const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// Nested optional payload deref across a suspend (??*u32).
// Expect: 8 (7+1).

zfn job() u32 {
    var x: u32 = 7;
    var p: ?*u32 = &x;
    const q: ??*u32 = p;
    p = null;
    @yield();
    return q.?.?.* + 1;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    if (got != 8) {
        std.debug.print("FAIL nested-optional-ptr-cross-snapshot: got {d} want 8\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok nested-optional-ptr-cross-snapshot: {d}\n", .{got});
}
