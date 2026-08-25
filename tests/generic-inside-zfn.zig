const std = @import("std");
fn twice(comptime T: type, v: T) T { return v * 2; }
z_fn leaf(v: u32) u32 { @yield(); return v; }
z_fn worker() u32 {
    const a = twice(u32, 21);
    const b = z_call leaf(a);
    const c = twice(u32, b);
    return c;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    while (@resume(rt) != 1) {}
    if (rt.result != 84) @panic("want 84");
}
