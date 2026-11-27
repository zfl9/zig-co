// @shuffle/@splat/@Vector across a suspend (the var explicit-type spill shape).
// A const-bound @shuffle result used to be read as a graceful reject ("cannot infer its type during
// scanning"), but that predated the shuffle_one/shuffle_two arms in `RefRewriter`; the shape is
// covered now, and `tests/shuffle-const-bound.zig` pins it. This case keeps the explicitly spilled
// variant, where the vectors are address-taken into frame slots. Expect: 49 (4*10+9).
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
zfn job() u32 {
    var v: @Vector(4, u32) = .{ 1, 2, 3, 4 };
    _ = &v;
    const mask = @Vector(4, i32){ 3, 2, 1, 0 };
    var w: @Vector(4, u32) = @shuffle(u32, v, undefined, mask);
    _ = &w;
    var s: @Vector(4, u32) = @splat(@as(u32, 9));
    _ = &s;
    _ = @yield();
    return w[0] * 10 + s[2];
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 49) {
        std.debug.print("FAIL vector-shuffle-splat: got {d} want 49\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok vector-shuffle-splat: {d}\n", .{got});
}
