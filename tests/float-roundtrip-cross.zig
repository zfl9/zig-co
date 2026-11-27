const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// f32 -> int -> f32 round trip across a suspend.
// Expect: 42.

zfn job() u32 {
    const f: f32 = 42.0;
    const i: u32 = @intFromFloat(f);
    const g: f32 = @floatFromInt(i);
    @yield();
    return @intFromFloat(g);
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    if (got != 42) {
        std.debug.print("FAIL float-roundtrip-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok float-roundtrip-cross: {d}\n", .{got});
}
