const std = @import("std");
// Deeply nested 5-level z_call with @yield at each level (verifies deep call-stack propagation and
// the PerThread frame chain)
z_fn leaf(x: u32) u32 { return x + 1; }
z_fn l4(x: u32) u32 { const r = z_call leaf(x); @yield(); return r; }
z_fn l3(x: u32) u32 { const r = z_call l4(x); @yield(); return r; }
z_fn l2(x: u32) u32 { const r = z_call l3(x); @yield(); return r; }
z_fn l1(x: u32) u32 { const r = z_call l2(x); @yield(); return r; }
z_fn worker(x: u32) u32 { const r = z_call l1(x); @yield(); return r; }
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), worker, .{5});
    while (@resume(rt) == 0) {}
    if (rt.result != 6) @panic("5level fail");
}
