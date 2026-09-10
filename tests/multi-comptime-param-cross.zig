const std = @import("std");
// Multiple comptime parameters (type + value + value) with a cross-segment z_call (R5 layout pressure)
z_fn leaf(x: u32) u32 { return x + 1; }
z_fn worker(comptime T: type, comptime n: u32, x: T) T {
    const v: u32 = @as(u32, x) + n;
    const r = z_call leaf(v);
    @yield();
    return @as(T, @intCast(r - 1 + n));
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r1 = try @spawn(a, worker, .{ u32, 5, 10 });
    while (@resume(r1) == 0) {}
    if (r1.result != 20) @panic("u32 multi comptime fail"); // 10+5=15 leaf 16 -1+5=20
    const r2 = try @spawn(a, worker, .{ u16, 2, 3 });
    while (@resume(r2) == 0) {}
    if (r2.result != 7) @panic("u16 fail"); // 3+2=5 leaf 6 -1+2=7
}
