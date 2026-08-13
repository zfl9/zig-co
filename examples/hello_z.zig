// z 家族最小示例：counter 任务 + 手动驱动
// 语法层已支持（步骤 2），Sema 实现进行中（步骤 3）
const std = @import("std");

fn print(x: u32) void {
    std.debug.print("{d} ", .{x});
}

// z_fn：可挂起函数（ztask 的 z_function 直译）
z_fn counter(limit: u32) void {
    var i: u32 = 0;
    while (i < limit) : (i += 1) {
        print(i);
        const ev = z_yield; // 挂起：store index + return yield 信号
        if (ev == .canceled) return; // 取消语义：同步触达、异步完成
    }
}

pub fn main() void {
    // z_spawn：根任务帧（纯值，零隐藏分配）
    var root = z_spawn counter(3);
    // 手动驱动：resume 带事件入参
    while (!root.done()) root.resume(.none);
    std.debug.print("\ndone\n", .{});
}
