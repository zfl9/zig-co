const std = @import("std");
z_fn leaf() u32 { @yield(); return 3; }
z_fn worker() u32 {
    var x: u32 = 10;
    const p: *u32 = &x;
    _ = z_call leaf();
    p.* += 5;
    return x;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    while (@resume(rt) != 1) {}
    if (rt.result != 15) @panic("want 15");
}
