const std = @import("std");
// Stress: a long dependency chain -- const-promoted values plus arithmetic-dependent instructions
// carried segment by
// segment across 4 suspend points. Every boundary has to re-analyze the dependencies of b=a+1, c=b+1, d=c+1.
// Expect result = 4.
z_fn leaf(v: u32) u32 {
    @yield();
    return v;
}
z_fn chain() u32 {
    const a = z_call leaf(1);
    @yield();
    const b = a + 1;
    @yield();
    const c = b + 1;
    @yield();
    const d = c + 1;
    @yield();
    return d;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const r = try @spawn(alloc, chain, .{});
    var s: u8 = 0;
    while (s != 1) s = @resume(r);
    if (r.result != 4) @panic("value mismatch");
    std.debug.print("t:ok\n", .{});
}
