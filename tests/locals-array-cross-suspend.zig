const std = @import("std");
// Composite-type locals (array) across a suspend (second stage: lazy type-instruction resolution
// promotes the frame slot)
// [4]u32 = array_type(4, constant u32) -- len and elem are all constants, so the lazy resolution
// succeeds -> frame slot
z_fn worker() u32 {
    var arr: [4]u32 = .{ 0, 0, 0, 0 };
    arr[0] = 1;
    @yield();
    arr[1] = 2;
    @yield();
    return arr[0] + arr[1];
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    var sig = @resume(rt);
    while (sig != 1) sig = @resume(rt);
    if (@resume(rt) != 1) @panic("ldone broken");
    if (rt.result != 3) @panic("want arr[0]+arr[1]=3");
}