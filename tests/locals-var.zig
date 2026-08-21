const std = @import("std");
z_fn child() u32 {
    @yield();
    return 5;
}
z_fn parent() u32 {
    var x: u32 = 1;
    const a = z_call child();
    x += a;       // x 定义在段0,用在区间1(跨)
    @yield();  // 挂起点
    return x;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, parent, .{});
    var n: u32 = 0;
    var sig: u8 = undefined;
    while (true) {
        sig = @resume(rt);
        n += 1;
        if (sig == 1) break;
    }
    if (rt.result != 6) @panic("value mismatch");
}
