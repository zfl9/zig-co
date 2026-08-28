// 【V76】@as upcast 乘加截回跨挂起（根治）。
// 机制：`const b: u64 = @as(u64, a) * 2` 的 mul 被依赖表登记，边界重放
// 重算时 zirAsNode 的 dest_type 解析走 resolveTypeOrPoison——旧代码在
// 重放期无条件返回 poison（坑 52 兜底）→ analyzeAs 拿 null → 直接
// return operand（u8 原值无 zext）→ mul 以 u8 宽度重算 → 200*2 溢出
// panic。修复：重放期正常解析类型；解析失败由 zReanalyzeDependents
// 吞错并移除依赖 → 消费者落守卫拒绝，不再静默拿旧值。
// 期望：402（200*2+2）。
const std = @import("std");
// @as upcast（u8→u64）乘加后截回跨挂起。
// 期望：402（200*2+2）。

z_fn job() u32 {
    const a: u8 = 200;
    const b: u64 = @as(u64, a) * 2;
    @yield();
    return @as(u32, @intCast(b + 2));
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 402) {
        std.debug.print("FAIL upcast-cross: got {d} want 402\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok upcast-cross: {d}\n", .{got});
}

