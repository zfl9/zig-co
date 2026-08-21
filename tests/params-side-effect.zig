const std = @import("std");
// z_call 参数求值时机: 参数表达式在调用点(段 0)求值一次进帧 params,
// 挂起/恢复后不重复求值 —— 帧槽 seq 保持 1。
// (注意: 带副作用的块表达式 blk 跨挂起会被依赖重放重复执行, 属坑 49
// 已知边界, 测试避免使用)
z_fn leaf(v: u32) u32 {
    @yield();
    return v;
}
z_fn worker() u32 {
    var seq: u32 = 0;
    seq += 1; // 段 0, 不跨挂起
    const a = z_call leaf(seq); // 参数 = 1, 求值一次
    @yield();
    std.debug.print("r{d} ", .{a * 10 + seq}); // a=1, seq=1 → 11
    return a;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    const s1 = @resume(rt);
    const s2 = @resume(rt);
    std.debug.print("t:{d}{d}\n", .{ s1, s2 });
    if (rt.result != 1) @panic("value mismatch");
}
