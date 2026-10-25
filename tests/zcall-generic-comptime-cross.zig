const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// A generic z_fn with an explicit comptime type parameter called through z_call.
// Same shape as zcall-generic-anytype-cross but with (comptime T, a: T, b: T).
z_fn genericAdd(comptime T: type, a: T, b: T) T {
    _ = @yield();
    return a + b;
}
z_fn worker() u32 {
    const v = z_call genericAdd(u32, 3, 4);
    return v;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), worker, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 7) {
        std.debug.print("FAIL zcall-generic-comptime: {d}\n", .{rt.state.done});
        return error.ZCallGenericComptimeFail;
    }
    std.debug.print("ok zcall-generic-comptime: {d}\n", .{rt.state.done});
}
