const std = @import("std");
// 综合:跨挂起变量(帧 locals) + 两个 z_call + z_yield 混合
z_fn leaf_a(v: u32) u32 {
    @yield();
    return v + 1;
}
z_fn leaf_b(v: u32) u32 {
    @yield();
    @yield();
    return v * 2;
}
z_fn parent() u32 {
    var acc: u32 = 100;         // 帧 locals 槽(跨挂起)
    const r1 = z_call leaf_a(10); // z_call 结果先绑定(不跨)
    acc += r1;                  // 111(acc 读取在 z_call 后,不跨挂起)
    @yield();                // 挂起(acc 跨挂起:帧槽)
    const r2 = z_call leaf_b(20);
    acc += r2;                  // 151
    return acc;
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
    if (rt.result != 151) @panic("value mismatch");
}
