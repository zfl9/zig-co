// [V76] A const-bound @shuffle result crossing a suspend, with no explicit frame slot.
// `vector-shuffle-splat.zig` forces its vectors into slots (`_ = &w;`), and its header used to claim
// that the const-bound shape is a graceful reject because the scanner cannot infer the type. That
// claim predates the shuffle_one/shuffle_two arms in `RefWalker`, and `Air.typeOfIndex` answers for
// both tags, so the scanner does infer it: the shuffle result takes a frame slot like any other
// value and the post-suspend read sees the right lane. Expect: 40 (mask {3,2,1,0} selects v[3]).
const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
z_fn job() u32 {
    var v: @Vector(4, u32) = .{ 1, 2, 3, 4 };
    _ = &v;
    const mask = @Vector(4, i32){ 3, 2, 1, 0 };
    const w = @shuffle(u32, v, undefined, mask);
    _ = @yield();
    return w[0] * 10;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 40) {
        std.debug.print("FAIL shuffle-const-bound: got {d} want 40\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok shuffle-const-bound: {d}\n", .{got});
}
