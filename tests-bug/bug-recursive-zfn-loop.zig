const std = @import("std");
z_fn down(n: u32) u32 {
    @yield();
    if (n == 0) return 100;
    const sub = z_call down(n - 1);
    return sub + n;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, down, .{@as(u32, 3)});
    while (@resume(rt) != 1) {}
    if (rt.result != 106) @panic("want 106");
}
