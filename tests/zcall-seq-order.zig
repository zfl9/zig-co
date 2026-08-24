const std = @import("std");
// B4: z_call 之后定义的显式类型 var，跨挂起使用——值必须正确（帧槽提升）
z_fn leaf(x: u32) u32 {
    return x * 2;
}
z_fn worker() u32 {
    var y: u32 = 0;
    const r = z_call leaf(10);
    y = r + 1;
    @yield();
    return y;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    _ = @resume(rt);
    _ = @resume(rt);
    if (rt.result != 21) @panic("b4a mismatch");
}
// B4 回归固化: z_call 之后定义的 var/const 与跨挂起链的登记顺序正确性
