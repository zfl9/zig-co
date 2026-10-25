const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// A generic z_fn called through z_call (not only @spawn): the caller is a call-flavor
// compositor, the generic callee a yield-flavor one (one primitive per declaration).
// Coverage: generic instantiation on the z_call path (instance R registration +
// inner-callee lookup) with an anytype parameter.
z_fn genericAdd(a: anytype, b: anytype) @TypeOf(a + b) {
    _ = @yield();
    return a + b;
}
z_fn worker() u32 {
    const v = z_call genericAdd(@as(u32, 3), @as(u32, 4));
    return v;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), worker, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 7) {
        std.debug.print("FAIL zcall-generic-anytype: {d}\n", .{rt.state.done});
        return error.ZCallGenericAnytypeFail;
    }
    std.debug.print("ok zcall-generic-anytype: {d}\n", .{rt.state.done});
}
