const std = @import("std");
// Boundary: two z_calls in a single expression (const x = z_call f(1) + z_call g(2))
z_fn f(v: u32) u32 {
    @yield();
    return v * 10;
}
z_fn g(v: u32) u32 {
    @yield();
    return v + 100;
}
z_fn worker() u32 {
    const x = z_call f(1) + z_call g(2);
    @yield();
    return x;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    const s1 = @resume(rt);
    const s2 = @resume(rt);
    const s3 = @resume(rt);
    const s4 = @resume(rt);
    std.debug.print("t:{d}{d}{d}{d}\n", .{ s1, s2, s3, s4 });
    if (rt.result != 112) @panic("value mismatch");
}
