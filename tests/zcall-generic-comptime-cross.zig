const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// A generic zfn with an explicit comptime type parameter called through zcall.
// Same shape as zcall-generic-anytype-cross but with (comptime T, a: T, b: T).
zfn genericAdd(comptime T: type, a: T, b: T) T {
    _ = @yield();
    return a + b;
}
zfn worker() u32 {
    const v = zcall genericAdd(u32, 3, 4);
    return v;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), worker, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 7) {
        std.debug.print("FAIL zcall-generic-comptime: {d}\n", .{task.state.done});
        return error.ZCallGenericComptimeFail;
    }
    std.debug.print("ok zcall-generic-comptime: {d}\n", .{task.state.done});
}
