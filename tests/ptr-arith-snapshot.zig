const std = @import("std");
// V71 转正：经指针中转的元素快照读（const p=&arr; const v=p[2]），
// arr[2] 挂起前改写 9——快照语义：v = 定义时刻 7（7009）。历史：V69
// 静默错值 9009 后守卫拒；V71 识别臂 make_ptr_const 透传提升生效。

// V69 探针转正：经指针中转的元素快照读（const p=&arr; const v=p[2]），
// arr[2] 在挂起前被改写 —— 期望编译期优雅拒绝（snapshot violation）。
// 守卫链（V69）沿 ptr_elem_val → load → bitcast → field_ptr…→arg 帧派生
// 根完整下钻，判为栈根（任务帧可写）+ 有用户写 → 拒绝。
// 曾静默错值 9009：v 被边界新鲜化（读到写后值 9 而非快照 7）。
z_fn job() u32 {
    var arr = [_]u32{ 5, 6, 7, 8 };
    const p: [*]u32 = &arr;
    const v = p[2];
    arr[2] = 9;
    @yield();
    return v * 1000 + p[2];
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const expected: u32 = 7009;
    if (rt.result != expected) {
        std.debug.print("FAIL ptr-arith-snapshot: got {d} want 7009\n", .{rt.result});
        return error.SnapshotViolation;
    }
    std.debug.print("ok ptr-arith-snapshot: {d}\n", .{rt.result});
}
