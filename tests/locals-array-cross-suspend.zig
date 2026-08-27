const std = @import("std");
// 复合类型 locals(数组)跨挂起（phase2: 惰性类型指令解算提升帧槽）
// [4]u32 = array_type(4, 常量u32)——len/elem 全常量, 惰性解成功→帧槽
z_fn worker() u32 {
    var arr: [4]u32 = .{ 0, 0, 0, 0 };
    arr[0] = 1;
    @yield();
    arr[1] = 2;
    @yield();
    return arr[0] + arr[1];
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    var sig = @resume(rt);
    while (sig != 1) sig = @resume(rt);
    if (@resume(rt) != 1) @panic("ldone broken");
    if (rt.result != 3) @panic("want arr[0]+arr[1]=3");
}