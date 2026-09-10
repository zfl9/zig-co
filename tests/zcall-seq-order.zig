const std = @import("std");
// An explicit-type var defined after a z_call and used across a suspend -- the value must be
// correct (frame-slot promotion)
z_fn leaf(x: u32) u32 {
    return x * 2;
}
z_fn worker() u32 {
    var y: u32 = 0;
    const r = z_call leaf(10);
    y = r + 1;
    @yield();
    return y;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    _ = @resume(rt);
    _ = @resume(rt);
    if (rt.result != 21) @panic("b4a mismatch");
}
// B4 regression pin: the registration order of a var/const defined after a z_call and a cross-suspend chain
