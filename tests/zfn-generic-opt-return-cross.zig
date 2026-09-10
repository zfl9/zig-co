const std = @import("std");
// Returning ?T / []const T -- the generic return body's has_ret_ty_body branch
z_fn optRet(comptime T: type, v: T) ?T {
    @yield();
    return v;
}
z_fn sliceRet(comptime T: type, s: []const T) []const T {
    @yield();
    return s;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r1 = try @spawn(a, optRet, .{ u32, @as(u32, 5) });
    while (@resume(r1) != 1) {}
    if ((r1.result orelse 0) != 5) @panic("opt fail");
    const arr = [_]u32{ 1, 2, 3 };
    const r2 = try @spawn(a, sliceRet, .{ u32, @as([]const u32, &arr) });
    while (@resume(r2) != 1) {}
    if (r2.result.len != 3) @panic("slice fail");
}
