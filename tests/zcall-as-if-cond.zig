const std = @import("std");
// z_call 结果作为 if 条件: 条件表达式含挂起(z_call 自身), 结果值
// 在分支判断处使用; 分支内另有 @yield —— 总挂起 2 次,
// z_spawn 消耗首次(z_call 的 leaf)挂起 → n=1, sig=1 → t:11
z_fn leaf(v: u32) u32 {
    @yield();
    return v;
}
z_fn worker(flag: bool) u32 {
    if (z_call leaf(1) != 0 and flag) {
        @yield();
        return 5;
    } else {
        return 6;
    }
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{true});
    var sig: u8 = undefined;
    var n: u32 = 0;
    while (true) {
        sig = @resume(rt);
        if (sig == 1) break;
        n += 1;
    }
    std.debug.print("t:{d}{d}\n", .{ n, sig });
    if (rt.result != 5) @panic("value mismatch");
}
