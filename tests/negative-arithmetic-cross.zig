// An arithmetic const binding across a suspend must snapshot its value even though the source is
// written afterwards: with x = -21, `v = x * 2` is -42, so `v + 84` is 42.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
zfn job() u32 {
    var x: i32 = -21;
    const v = x * 2;
    x = 5;
    @yield();
    return @intCast(v + 84);
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    if (got != 42) {
        std.debug.print("FAIL negative-arithmetic-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok negative-arithmetic-cross: {d}\n", .{got});
}
