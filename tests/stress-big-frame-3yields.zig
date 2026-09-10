const std = @import("std");
// A large frame making three suspend round trips -- verifies that a multi-field struct frame
// persists across segments without loss
const Big = struct { a: u64, b: u64, c: u64, d: u64, e: u64, f: u64, g: u64, h: u64 };

z_fn worker(v: Big) Big {
    var x: Big = v;
    @yield();
    x.a += 1;
    @yield();
    x.h += 2;
    @yield();
    return x;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r = try @spawn(a, worker, .{Big{ .a = 1, .b = 2, .c = 3, .d = 4, .e = 5, .f = 6, .g = 7, .h = 8 }});
    while (@resume(r) != 1) {}
    const got = r.result;
    if (got.a != 2 or got.h != 10) @panic("big fail");
}
