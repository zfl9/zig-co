const std = @import("std");
// cont 后缀循环 + 循环后挂起（B3/bug#3 形态一，简单 local）：
// 循环头块的出口 break 指向外层 loop——曾因"无挂起子树块被登记为跨段依赖、
// 边界重放脱离 label 链"导致 zirBreak null 崩（zBlockHasEscapingBreak 根治）
z_fn worker() u32 {
    var i: u32 = 0;
    while (i < 3) : (i += 1) {
        i += 0;
    }
    @yield();
    return i * 10;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    _ = @resume(rt);
    const sig = @resume(rt);
    if (sig != 1) @panic("not done");
    if (rt.result != 30) @panic("value mismatch");
}
