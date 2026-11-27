const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// A generic zfn called through zcall (not only @spawn): the caller is a call-flavor
// compositor, the generic callee a yield-flavor one (one primitive per declaration).
// Coverage: generic instantiation on the zcall path (instance R registration +
// inner-callee lookup) with an anytype parameter.
zfn genericAdd(a: anytype, b: anytype) @TypeOf(a + b) {
    _ = @yield();
    return a + b;
}
zfn worker() u32 {
    const v = zcall genericAdd(@as(u32, 3), @as(u32, 4));
    return v;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), worker, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 7) {
        std.debug.print("FAIL zcall-generic-anytype: {d}\n", .{task.state.done});
        return error.ZCallGenericAnytypeFail;
    }
    std.debug.print("ok zcall-generic-anytype: {d}\n", .{task.state.done});
}
