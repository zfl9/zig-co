const std = @import("std");
z_fn step(v: u32) u32 { @yield(); return v + 1; }
z_fn worker() u32 {
    var it: ?u32 = 0;
    var hops: u32 = 0;
    while (it) |cur| {
        hops += 1;
        it = if (cur >= 4) null else z_call step(cur);
    }
    return hops;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    while (@resume(rt) != 1) {}
    if (rt.result != 5) @panic("want 5");
}
