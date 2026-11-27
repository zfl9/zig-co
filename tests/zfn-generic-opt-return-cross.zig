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
    const r1 = try @spawn(a, optRet, .{ u32, @as(u32, 5) });
    defer r1.free(a);
    while (r1.state == .yielded) @resume(r1, .{});
    if ((r1.state.done orelse 0) != 5) return error.OptFail;
    const r2 = try @spawn(a, root, .{});
    defer r2.free(a);
    while (r2.state == .yielded) @resume(r2, .{});
    if ((r2.state.done orelse 0) != 5) return error.RootFail;
}
