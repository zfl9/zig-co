const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// A `@bitCast` snapshot across a suspend: `const bits = @as(u32, @bitCast(f))` keeps the bits of
// 5.0 (0x40A00000) while `f` is rewritten to 9.0 before the yield.
zfn job() u32 {
    var f: f32 = 5.0;
    const bits = @as(u32, @bitCast(f));
    f = 9.0;
    @yield();
    return bits;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const expected: u32 = 1084227584;
    if (task.state.done != expected) {
        std.debug.print("FAIL bitcast-snapshot: got {d} want 1084227584\n", .{task.state.done});
        return error.SnapshotViolation;
    }
    std.debug.print("ok bitcast-snapshot: {d}\n", .{task.state.done});
}
