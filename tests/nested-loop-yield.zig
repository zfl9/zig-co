const std = @import("std");
// 新场景（v48 预扫描递归进嵌套 loop）：双重循环内 @yield。
// 外层 4 轮 × 内层 3 轮 = 12 次挂起。期望 result = 12。
z_fn nested() u32 {
    var total: u32 = 0;
    var i: u32 = 0;
    while (i < 4) : (i += 1) {
        var j: u32 = 0;
        while (j < 3) : (j += 1) {
            @yield();
            total += 1;
        }
    }
    return total;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, nested, .{});
    var n: u32 = 0;
    var sig: u8 = undefined;
    while (true) {
        sig = @resume(rt);
        n += 1;
        if (sig == 1) break;
        if (n > 200) @panic("too many rounds");
    }
    std.debug.print("n={d}\n", .{n});
    if (rt.result != 12) @panic("value mismatch");
}