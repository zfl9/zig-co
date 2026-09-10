const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = f64;
    pub const ResumeArg = struct {};
};
z_fn leaf(f: f64) f64 { _ = @yield(); return f / 2; }
// NOTE: worker's own yield dropped (mix): acc still crosses leaf's suspension via
// the z_call, which is the float-spill shape under test.
z_fn worker() f64 {
    var acc: f64 = 1.5;
    acc += z_call leaf(8.0);
    acc *= 2.0;
    return acc;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (@abs(rt.state.done - 11.0) > 0.001) return error.Want11;
}
