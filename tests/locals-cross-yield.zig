const std = @import("std");
z_fn child() u32 {
    @yield();
    return 5;
}
z_fn parent() u32 {
    var x: u32 = 1;   // 显式类型 → 帧 locals 槽
    const a = z_call child();
    x += a;           // 跨挂起点使用(帧槽,应该可以!)
    @yield();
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
