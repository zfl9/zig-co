const std = @import("std");
z_fn leaf(v: u32) u32 { @yield(); return v; }
z_fn worker() u32 {
    var acc: u32 = 0;
    var i: u32 = 0;
    outer: while (i < 3) : (i += 1) {
        var j: u32 = 0;
        while (j < 2) : (j += 1) {
            if (i == 1 and j == 0) continue :outer;
            acc += z_call leaf(i * 10 + j);
        }
    }
    return acc;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    while (@resume(rt) != 1) {}
    if (rt.result != 42) @panic("want 42"); // (0,0)(0,1)(2,0)(2,1)=0+1+20+21
}
