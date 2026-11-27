const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = ?u32;
    pub const ResumeArg = struct {};
};
// Generic ?T return: the spawn path (R = ?u32, matching this unit) plus a zcall path
// from a call-flavor root (non-root callees are gate-free).
// The []const T sibling lives in zfn-generic-slice-return-cross (its own unit, since a
// unit admits one root type).
zfn optRet(comptime T: type, v: T) ?T {
    _ = @yield();
    return v;
}
zfn root() ?u32 {
    const o = zcall optRet(u32, @as(u32, 5));
    return o;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const a = gpa.allocator();
    const t1 = try @spawn(a, optRet, .{ u32, @as(u32, 5) });
    defer t1.free(a);
    while (t1.state == .yielded) @resume(t1, .{});
    if ((t1.state.done orelse 0) != 5) return error.OptFail;
    const t2 = try @spawn(a, root, .{});
    defer t2.free(a);
    while (t2.state == .yielded) @resume(t2, .{});
    if ((t2.state.done orelse 0) != 5) return error.RootFail;
}
