const std = @import("std");
z_fn pick(a: bool, v: u32) u32 { @yield(); return if (a) v else v * 100; }
z_fn worker(n: u32) u32 {
    const x = if (n % 2 == 0) z_call pick(true, n) else z_call pick(false, n);
    @yield();
    return x + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const r1 = try @spawn(alloc, worker, .{@as(u32, 4)});
    while (@resume(r1) != 1) {}
    if (r1.result != 5) @panic("want 5");
    const r2 = try @spawn(alloc, worker, .{@as(u32, 5)});
    while (@resume(r2) != 1) {}
    if (r2.result != 501) @panic("want 501");
}
