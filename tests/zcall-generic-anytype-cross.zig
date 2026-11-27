const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// A generic zfn called through zcall (not only @spawn): the caller is a call-flavor
// compositor, the generic callee a yield-flavor one (one primitive per declaration).
// Coverage: generic instantiation on the zcall path (instance R registration +
// inner-callee lookup) with an anytype parameter.
zfn genericAdd(a: anytype, b: anytype) @TypeOf(a + b) {
    @yield();
    return a + b;
}
zfn worker() u32 {
    const v = zcall genericAdd(@as(u32, 3), @as(u32, 4));
    return v;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), worker, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 7) {
        std.debug.print("FAIL zcall-generic-anytype: {d}\n", .{task.state.done});
        return error.ZCallGenericAnytypeFail;
    }
    std.debug.print("ok zcall-generic-anytype: {d}\n", .{task.state.done});
}
