const std = @import("std");
z_fn leaf(v: u32) u32 { @yield(); return v; }
const C = struct {
    n: u32 = 0,
    fn bump(self: *C, x: u32) u32 { self.n += x; return self.n; }
};
z_fn worker() u32 {
    var c = C{};
    const r1 = c.bump(z_call leaf(5));
    return r1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    while (@resume(rt) != 1) {}
    if (rt.result != 5) @panic("want 5");
}
