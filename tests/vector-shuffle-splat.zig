// [V75] @shuffle/@splat/@Vector across a suspend (the var explicit-type spill shape).
// A const-bound @shuffle result used to be read as a graceful reject ("cannot infer its type during
// scanning"), but that predated the shuffle_one/shuffle_two arms in `RefWalker`; the shape is
// covered now, and `tests/shuffle-const-bound.zig` pins it. This case keeps the explicitly spilled
// variant, where the vectors are address-taken into frame slots. Expect: 49 (4*10+9).
const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
z_fn job() u32 {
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
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 49) {
        std.debug.print("FAIL vector-shuffle-splat: got {d} want 49\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok vector-shuffle-splat: {d}\n", .{got});
}
