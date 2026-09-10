const std = @import("std");
// pointer parameter across a suspend: dereferenced after @yield
z_fn worker(ptr: *u32) u32 {
    ptr.* = 10;
    @yield();
    ptr.* += 5;
    return ptr.*;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    var x: u32 = 0;
    const rt = try @spawn(alloc, worker, .{&x});
    var n: u32 = 0;
    var sig: u8 = undefined;
    while (true) {
        sig = @resume(rt);
        n += 1;
        if (sig == 1) break;
    }
    std.debug.print("t:{d} x={d} r={d}\n", .{ n, x, rt.result });
    if (x != 15 or rt.result != 15) @panic("pointer param mismatch");
}