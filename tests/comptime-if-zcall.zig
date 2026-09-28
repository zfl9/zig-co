const std = @import("std");
pub const ztask_traits = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// z_call inside each arm of `if (comptime c)`: the dead arm is pruned before lowering.
// Expect: true -> 101; false -> 202.
z_fn leaf(v: u32) u32 {
    _ = @yield();
    return v;
}
z_fn job(comptime c: bool) u32 {
    if (comptime c) {
        return z_call leaf(100) + 1;
    } else {
        return z_call leaf(200) + 2;
    }
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r1 = try @spawn(a, job, .{true});
    while (r1.state == .yielded) @resume(r1, .{});
    if (r1.state.done != 101) {
        std.debug.print("FAIL probe-comptime-if-zcall true: {d}\n", .{r1.state.done});
        return error.TrueBranchFail;
    }
    const r2 = try @spawn(a, job, .{false});
    while (r2.state == .yielded) @resume(r2, .{});
    if (r2.state.done != 202) {
        std.debug.print("FAIL probe-comptime-if-zcall false: {d}\n", .{r2.state.done});
        return error.FalseBranchFail;
    }
    std.debug.print("ok probe-comptime-if-zcall: 101 202\n", .{});
}
