const std = @import("std");
// Nested z_call depth 3 -- a->b->c, a three-level cross-segment result chain
z_fn c(v: u32) u32 {
    @yield();
    return v * 3;
}
z_fn b(v: u32) u32 {
    const x = z_call c(v + 1);
    return x + 1;
}
z_fn a(v: u32) u32 {
    const x = z_call b(v + 1);
    return x + 1;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const r = try @spawn(alloc, a, .{@as(u32, 1)});
    while (@resume(r) != 1) {}
    if (r.result != 11) @panic("want 11");
}
