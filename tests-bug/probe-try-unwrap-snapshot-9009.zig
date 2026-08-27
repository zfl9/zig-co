const std = @import("std");
// V69 探针转正：err union try unwrap（`try val`）快照跨挂起，且 err 载荷
// 在挂起前被用户改写 —— 期望编译期优雅拒绝（snapshot violation）。
// .@"try"/.try_cold 是 pl_op 形态控制流 unwrap（V69 加入守卫下钻），
// 未被提升机制覆盖 → 保守拒绝（曾静默错值 9009）。
const E = error{Oops};

z_fn job() E!u32 {
    var val: E!u32 = 5;
    const v = try val;
    val = 9;
    @yield();
    return v * 1000 + try val;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
}
