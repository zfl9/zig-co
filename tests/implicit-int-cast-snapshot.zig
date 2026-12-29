const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// A `@as` implicit int cast snapshot across a suspend: `const v = @as(u32, small)` keeps 5 while
// `small` is rewritten to 9 before the yield. Result: 5 * 1000 + 9 = 5009.
zfn job() u32 {
    var small: u8 = 5;
    const v = @as(u32, small);
    small = 9;
    @yield();
    return @as(u32, v) * 1000 + @as(u32, small);
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const expected: u32 = 5009;
    if (task.state.done != expected) {
        std.debug.print("FAIL implicit-int-cast-snapshot: got {d} want 5009\n", .{task.state.done});
        return error.SnapshotViolation;
    }
    std.debug.print("ok implicit-int-cast-snapshot: {d}\n", .{task.state.done});
}
