const std = @import("std");
// expect-fail(坑 47 验证): 推断类型 var 绑定 z_call 结果后跨挂起使用
// 应报错(推断类型不进帧, 重放读垃圾)。
z_fn leaf() u32 {
    @yield();
    return 5;
}
z_fn worker() u32 {
    var a = z_call leaf();
    a += 1;
    @yield();
    return a;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    _ = @resume(rt);
    _ = @resume(rt);
}