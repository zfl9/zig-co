const std = @import("std");
// 边界: while 循环内 z_call(循环两次, 每次 z_call 挂起)
z_fn leaf(v: u32) u32 {
    @yield();
    return v;
}
z_fn worker() u32 {
    var acc: u32 = 0;
    var i: u32 = 0;
    while (i < 2) : (i += 1) {
        acc += z_call leaf(i + 1);
        @yield();
    }
    return acc;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    const s1 = @resume(rt);
    const s2 = @resume(rt);
    const s3 = @resume(rt);
    const s4 = @resume(rt);
    const s5 = @resume(rt);
    std.debug.print("t:{d}{d}{d}{d}{d}\n", .{ s1, s2, s3, s4, s5 });
    if (rt.result != 3) @panic("want acc=1+2=3 from looped z_calls");
    var sig = @resume(rt);
    while (sig != 1) sig = @resume(rt);
    if (@resume(rt) != 1) @panic("ldone broken");
}
