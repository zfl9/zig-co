const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// *const [4]u32 array pointer indexed read across a suspend (the pointer targets arr inside the frame).
// Expect: 24 (2*10+4).

zfn job() u32 {
    var arr: [4]u32 = .{ 1, 2, 3, 4 };
    const p: *const [4]u32 = &arr;
    @yield();
    return p[1] * 10 + p[3];
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    if (got != 24) {
        std.debug.print("FAIL array-ptr-index-cross: got {d} want 24\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok array-ptr-index-cross: {d}\n", .{got});
}
