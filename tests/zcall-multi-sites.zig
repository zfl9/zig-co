const std = @import("std");
// 多 z_call 点:两个不同子函数(children c0/c1 槽)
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
    var a: u32 = z_call leaf_a(10); // 跨后续挂起:结果绑定必须帧槽(var)
    _ = &a; // 保持 var(跨挂起持久化);不触发 never-mutated 检查
    const b = z_call leaf_b(20);
    return a + b;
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
    if (rt.result != 51) @panic("value mismatch");
}
