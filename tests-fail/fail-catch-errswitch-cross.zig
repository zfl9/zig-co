const std = @import("std");
const E = error{ TooBig, TooSmall };
z_fn maybe(v: u32) E!u32 { @yield(); if (v > 10) return error.TooBig; return v; }
z_fn worker(n: u32) u32 {
    const v = z_call maybe(n) catch |err| switch (err) {
        error.TooBig => 111,
        error.TooSmall => 0,
    };
    @yield();
    return v + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{@as(u32, 77)});
    while (@resume(rt) != 1) {}
    if (rt.result != 112) @panic("want 112");
}
