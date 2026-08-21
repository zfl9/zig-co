const std = @import("std");
// const 链: 基于提升值的算术结果跨多重挂起
// c = a + b 在段2 生成（ZIR 顺序），段3 使用 c —— c 的 AIR 值依赖 a 的
// 提升 load，若未重分析则 c 引用的 load 是段1 死值。
z_fn leaf(v: u32) u32 {
    @yield();
    return v * 10;
}
z_fn worker() u32 {
    const a: u32 = z_call leaf(1); // 提升 (后有挂起)
    const b: u32 = z_call leaf(2); // 提升 (后有挂起)
    const c = a + b; // 段2 内生成 add, 输入 = 段2 重载后的 a/b
    const d: u32 = z_call leaf(3); // 第三个挂起: 重载 a/b/c
    return c + d;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    const s1 = @resume(rt);
    const s2 = @resume(rt);
    const s3 = @resume(rt);
    const s4 = @resume(rt);
    std.debug.print("t:{d}{d}{d}{d}\n", .{ s1, s2, s3, s4 });
    if (rt.result != 60) @panic("value mismatch");
}
