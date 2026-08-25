const std = @import("std");
z_fn leaf(v: u32) u32 { @yield(); return v * 2; }
z_fn worker() u32 {
    const arr = [_]u32{ 1, 2, 3, 4 };
    var acc: u32 = 0;
    for (arr) |x| {
        acc += z_call leaf(x);
        @yield();
    }
    return acc;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    while (@resume(rt) != 1) {}
    if (rt.result != 20) @panic("want 20");
}
