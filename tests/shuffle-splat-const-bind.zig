// [V76] @shuffle reverse plus @splat fill across a suspend (root-cause fix).
// History: zirShuffle's elem_type resolution once went through resolveTypeOrPoison -- during replay it
// poisoned unconditionally, then a null .? unwrap panicked the compiler (during V75 this was turned
// into a graceful
// reject and moved to tests-reject). V76 normalized type resolution during replay and fixed it for
// good: @shuffle compiles and runs
// correctly in a z_fn context, and the const-bound w/s take correct values across segments.
// Expect: 49 (4*10+9).
const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// @shuffle reverse plus @splat fill across a suspend.
// Expect: 49 (4*10+9).

z_fn job() u32 {
    const v: @Vector(4, u32) = .{ 1, 2, 3, 4 };
    const mask = @Vector(4, i32){ 3, 2, 1, 0 };
    const w = @shuffle(u32, v, undefined, mask);
    const s: @Vector(4, u32) = @splat(@as(u32, 9));
    _ = @yield();
    return w[0] * 10 + s[2];
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 49) {
        std.debug.print("FAIL shuffle-splat-cross: got {d} want 49\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok shuffle-splat-cross: {d}\n", .{got});
}

