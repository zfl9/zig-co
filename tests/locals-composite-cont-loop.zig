const std = @import("std");
// cont 后缀循环 + 复合 locals + 循环后挂起（B3/bug#3 形态二）：
// 曾双崩——①逃逸 break 块被登记重放 → zirBreak null；②循环头块内帧槽 load
// 的 reload 表项 slot_idx 被分支作用域恢复重置为 0（zRestoreLocalScope 漏带
// slot_idx）→ 边界重载从 l0（arr）读 → "[4]u32 vs comptime_int" 类型漂移。
// 修复：zBlockHasEscapingBreak 豁免 + 快照/还原全程携带 slot_idx
z_fn worker() u32 {
    var arr: [4]u32 = .{ 0, 0, 0, 0 };
    var i: u32 = 0;
    while (i < 3) : (i += 1) {
        arr[0] += 1;
    }
    @yield();
    return arr[0] * 10 + i;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    _ = @resume(rt);
    const sig = @resume(rt);
    if (sig != 1) @panic("not done");
    if (rt.result != 33) @panic("value mismatch");
}
