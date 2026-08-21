const std = @import("std");
// 压力: 循环内 z_call + @yield——每轮 z_call 结果 const 提升(r 跨挂起),
// acc 帧槽跨挂起读写, 循环 label 每轮重进。
// 期望 result = sum(0..99) = 4950。
z_fn leaf(v: u32) u32 {
    @yield();
    return v;
}
z_fn loop_call(n: u32) u32 {
    var i: u32 = 0;
    var acc: u32 = 0;
    while (i < n) : (i += 1) {
        const r = z_call leaf(i);
        @yield();
        acc += r;
    }
    return acc;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const r = try @spawn(alloc, loop_call, .{100});
    var s: u8 = 0;
    var n: usize = 0;
    while (s != 1) {
        s = @resume(r);
        n += 1;
        if (n > 500) @panic("too many resumes");
    }
    if (r.result != 4950) @panic("value mismatch");
    std.debug.print("t:ok\n", .{});
}
