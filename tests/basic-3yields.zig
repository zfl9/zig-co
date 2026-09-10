const std = @import("std");
// 3 suspend points plus a parameter plus a return value plus loop driving
z_fn worker(times: u32) u32 {
    var acc: u32 = 0;
    var i: u32 = 0;
    while (i < times) : (i += 1) {
        @yield();
        acc += 1;
    }
    return acc;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const root = try @spawn(alloc, worker, .{3});
    var sig: u8 = undefined;
    var n: u32 = 0;
    while (true) {
        sig = @resume(root);
        if (sig == 1) break;
        n += 1;
    }
    std.debug.print("yields={d} sig={d}\n", .{ n, sig });
    if (root.result != 3) @panic("value mismatch");
}
