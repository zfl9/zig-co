const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// [*]u32 unbounded pointer indexed across a suspend (pointing at an array inside the frame).
// Expect: 60 (20+40).

zfn job() u32 {
    var arr: [4]u32 = .{ 10, 20, 30, 40 };
    const p: [*]u32 = &arr;
    @yield();
    return p[1] + p[3];
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    if (got != 60) {
        std.debug.print("FAIL manyitem-ptr-cross: got {d} want 60\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok manyitem-ptr-cross: {d}\n", .{got});
}
