const std = @import("std");
// Nesting: a generic outer -> a non-generic inner (z_call)
z_fn inner(v: u32) u32 {
    @yield();
    return v;
}
z_fn outer(comptime T: type, v: T) T {
    const tmp = z_call inner(@as(u32, @intCast(v)));
    @yield();
    return @as(T, @intCast(tmp));
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r1 = try @spawn(a, outer, .{ u32, @as(u32, 7) });
    while (@resume(r1) != 1) {}
    if (r1.result != 7) @panic("fail");
}
