const std = @import("std");
// A z_call result chain: a->b->job over three levels; the result survives two suspends; expect 10.
z_fn a() u32 {
    @yield();
    return 5;
}

z_fn b() u32 {
    const x = z_call a();
    @yield();
    if (x != 5) @panic("zcall chain inner result violated");
    return x * 2;
}

z_fn job() u32 {
    const r = z_call b();
    @yield();
    if (r != 10) @panic("zcall chain outer result violated");
    return r;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    if (rt.result != 10) @panic("wrong result");
}
