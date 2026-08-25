const std = @import("std");
z_fn leaf(v: u32) u32 { @yield(); return v; }
fn plain(c: *u32, x: u32) u32 { c.* += x; return c.*; }
z_fn worker() u32 {
    var n: u32 = 0;
    const r = z_call leaf(5);
    const r1 = plain(&n, r);
    return r1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    while (@resume(rt) != 1) {}
    if (rt.result != 5) @panic("want 5");
}
