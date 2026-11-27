const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// Large payload union (128B, crossing cache lines) across a suspend.
// Expect: 42 (7*6).
const BU = union(enum) { small: u32, big: [128]u8 };
zfn job() u32 {
    const u: BU = .{ .big = [_]u8{7} ** 128 };
    const s = u.big[0];
    @yield();
    return s * 6;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    if (got != 42) {
        std.debug.print("FAIL big-union-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok big-union-cross: {d}\n", .{got});
}
