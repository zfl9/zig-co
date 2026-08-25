const std = @import("std");
z_fn leaf(v: u32) u32 { @yield(); return v; }
z_fn worker(base: u32) u32 {
    var acc: u32 = base;
    inline for ([_]u32{ 1, 2, 3 }) |c| {
        acc += c;
    }
    const r = z_call leaf(acc);
    return r;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{@as(u32, 10)});
    while (@resume(rt) != 1) {}
    if (rt.result != 16) @panic("want 16");
}
