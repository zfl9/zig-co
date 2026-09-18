const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Probe: a @Vector(4,u32) local element snapshot read across a suspend plus a write back.
// Expect: the normal 204 (v[1]=2 snapshot, v[1]=9, v[3]=4).
z_fn job() u32 {
    var v: @Vector(4, u32) = .{ 1, 2, 3, 4 };
    const x = v[1];
    v[1] = 9;
    _ = @yield();
    return x * 100 + v[3];
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 204) {
        std.debug.print("FAIL p03-vector-elem-cross: got {d} want 204\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok p03-vector-elem-cross: {d}\n", .{got});
}
