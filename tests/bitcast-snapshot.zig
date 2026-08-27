const std = @import("std");
// V71 转正：@bitCast 快照跨挂起（const bits = @as(u32, @bitCast(f)))，
// f 挂起前改写 9.0——快照语义：bits = @bitCast(5.0)=0x40A00000。
// 历史：V69 静默错值；V70 拒；V71 双修（no-op coerce 链 reload 全覆盖
// 防 ZFN dead-track 崩 + 识别臂 bitcast/as_node）提升生效。

// V70 关账转正：@bitCast 快照跨挂起（const bits = @as(u32, @bitCast(f)))，
// f 在挂起前被改写 —— 编译期优雅拒绝（snapshot violation）。
// 历史：V69 曾在重放路径触发守卫 fail 时消息遭吞错分支 destroy → 悬挂
// 条目 → InternPool assert（rc=134）；V69 双修（zDiscardSemaErr + 链
// 识别值变换）达优雅拒绝。V70 dep 守卫统一接 Full 版收口本形态。
z_fn job() u32 {
    var f: f32 = 5.0;
    const bits = @as(u32, @bitCast(f));
    f = 9.0;
    @yield();
    return bits;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const expected: u32 = 1084227584;
    if (rt.result != expected) {
        std.debug.print("FAIL bitcast-snapshot: got {d} want 1084227584\n", .{rt.result});
        return error.SnapshotViolation;
    }
    std.debug.print("ok bitcast-snapshot: {d}\n", .{rt.result});
}
