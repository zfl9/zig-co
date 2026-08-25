const std = @import("std");
z_fn leaf(v: u32) u32 { @yield(); return v + 100; }
z_fn worker(n: ?u32) u32 {
    var r: u32 = 0;
    if (n) |v| { r = z_call leaf(v); } else { r = 9; }
    const w = n orelse 3;
    return r + w;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{@as(u32, 6)});
    while (@resume(rt) != 1) {}
    if (rt.result != 112) @panic("want 112");
}
