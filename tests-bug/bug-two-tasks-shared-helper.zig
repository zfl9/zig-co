const std = @import("std");
z_fn fib(n: u32) u32 { @yield(); if (n < 2) return n; const a = z_call fib(n - 1); const b = z_call fib(n - 2); return a + b; }
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const t1 = try @spawn(alloc, fib, .{@as(u32, 5)});
    const t2 = try @spawn(alloc, fib, .{@as(u32, 6)});
    var d1: u8 = 0; var d2: u8 = 0;
    while (d1 != 1 or d2 != 1) {
        if (d1 != 1) d1 = @resume(t1);
        if (d2 != 1) d2 = @resume(t2);
    }
    if (t1.result != 5) @panic("fib5");
    if (t2.result != 8) @panic("fib6");
}
