const std = @import("std");
// 期望: 复合类型 locals(数组)跨挂起使用 → 编译拒绝
// (phase 1: 仅简单类型提升帧槽; 数组留栈, 重放路径读不到)
// 注意: `while c : (cont)` + 数组 + 循环后挂起的组合会触发分析器崩
// (bug#3, 见 progress.md)——本测试用线性形式稳定验证拒绝路径。
z_fn worker() u32 {
    var arr: [4]u32 = .{ 0, 0, 0, 0 };
    arr[0] = 1;
    @yield();
    return arr[0];
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    _ = rt;
}