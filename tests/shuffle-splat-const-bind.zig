// @shuffle reverse plus @splat fill across a suspend: zirShuffle's elem_type resolution is
// normalized during replay, so @shuffle compiles and runs correctly in a zfn context, and the
// const-bound w/s take correct values across segments.
// Expect: 49 (4*10+9).
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// @shuffle reverse plus @splat fill across a suspend.
// Expect: 49 (4*10+9).

zfn job() u32 {
    const v: @Vector(4, u32) = .{ 1, 2, 3, 4 };
    const mask = @Vector(4, i32){ 3, 2, 1, 0 };
    const w = @shuffle(u32, v, undefined, mask);
    const s: @Vector(4, u32) = @splat(@as(u32, 9));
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
        std.debug.print("FAIL shuffle-splat-cross: got {d} want 49\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok shuffle-splat-cross: {d}\n", .{got});
}
