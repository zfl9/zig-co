const std = @import("std");
// Stress: 8 z_call promotion slots plus a dependency chain -- each const result is used across later suspends
// and they form arithmetic dependencies on each other (a later const's add depends on an earlier value).
// Expect result = 1+2+...+8 = 36.
z_fn leaf(v: u32) u32 {
    @yield();
    return v;
}
z_fn many() u32 {
    const a = z_call leaf(1);
    @yield();
    const b = z_call leaf(2);
    @yield();
    const c = z_call leaf(3);
    @yield();
    const d = z_call leaf(4);
    @yield();
    const e = z_call leaf(5);
    @yield();
    const f = z_call leaf(6);
    @yield();
    const g = z_call leaf(7);
    @yield();
    const h = z_call leaf(8);
    @yield();
    return a + b + c + d + e + f + g + h;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const r = try @spawn(alloc, many, .{});
    var s: u8 = 0;
    while (s != 1) s = @resume(r);
    if (r.result != 36) @panic("value mismatch");
    std.debug.print("t:ok\n", .{});
}
