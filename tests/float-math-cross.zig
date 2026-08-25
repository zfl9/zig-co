const std = @import("std");
z_fn leaf(f: f64) f64 { @yield(); return f / 2; }
z_fn worker() f64 {
    var acc: f64 = 1.5;
    acc += z_call leaf(8.0);
    @yield();
    acc *= 2.0;
    return acc;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    while (@resume(rt) != 1) {}
    if (@abs(rt.result - 11.0) > 0.001) std.debug.panic("want 11 got {d}", .{rt.result});
}
