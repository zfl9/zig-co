const std = @import("std");
z_fn leaf(v: u32) u32 { @yield(); return v; }
fn plain(x: u32, y: u32) u32 { return x + y; }
z_fn worker() u32 {
    var n: u32 = 0;
    n += 1;
    const r1 = plain(n, z_call leaf(5));
    return r1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    while (@resume(rt) != 1) {}
    if (rt.result != 6) @panic("want 6");
}
