// [V75] @shuffle/@splat/@Vector across a suspend (the var explicit-type spill shape).
// A const-bound @shuffle result cannot infer its type during scanning (graceful reject); after a var
// explicitly spills into a frame slot it PASSes. Expect: 49 (4*10+9).
const std = @import("std");
z_fn job() u32 {
    var v: @Vector(4, u32) = .{ 1, 2, 3, 4 };
    _ = &v;
    const mask = @Vector(4, i32){ 3, 2, 1, 0 };
    var w: @Vector(4, u32) = @shuffle(u32, v, undefined, mask);
    _ = &w;
    var s: @Vector(4, u32) = @splat(@as(u32, 9));
    _ = &s;
    @yield();
    return w[0] * 10 + s[2];
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 49) {
        std.debug.print("FAIL vector-shuffle-splat: got {d} want 49\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok vector-shuffle-splat: {d}\n", .{got});
}
