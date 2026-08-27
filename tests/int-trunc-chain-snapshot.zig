const std = @import("std");
// @truncate 值变换链快照（V69）：显式类型 const v 绑定 @truncate(big)=9，
// big 随后写 0、挂起——v 必须保持绑定时刻快照值 9（值入提升槽）。
// 历史：V69 前 trunc 链既不提升也不拦截 → 段 1 重放期读已写 big=0
// （静默错值）甚至错误收集崩溃；修复后快照正确。
z_fn job() u32 {
    var big: u64 = 0x1_0000_0009;
    const v: u32 = @truncate(big);
    big = 0;
    @yield();
    const result = v;
    if (result != 9) @panic("trunc chain snapshot violated");
    return result;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    if (rt.result != 9) @panic("wrong result");
}
