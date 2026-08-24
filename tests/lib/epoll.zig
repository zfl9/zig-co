// tests/lib/epoll.zig —— 模拟 epoll 事件循环调度器（测试库）
//
// 思路与真实 epoll 事件循环一致：
//   1. 每连接 = 一个 z_fn task（handler），内部按阶段挂起（读→处理→写）
//   2. 就绪表（ReadySpec）= 内核事件到达计划（fd 在哪个轮次有事件）
//   3. pollTasks() = epoll_wait + dispatch：逐轮扫描就绪表，对「已就绪且
//      未完成」的连接执行 @resume（推进 handler 一个阶段）
//   4. cancelPending() = 超时驱逐（协作制 @cancel）
//   5. shutdownAll() = 优雅关闭（批量 cancel + 逐个 resume 到完成）
//
// 注：真实 epoll 的 @resume(rt, event) 事件 payload 属 F1 事件系统（未实现），
// 这里就绪表只决定「何时 resume」；Event 枚举用于测试内模拟事件类型分发。
// 本库为纯普通代码（无 z_fn）——所有 z 原语通过泛型帧类型 T 施加。

const std = @import("std");

/// 模拟内核事件类型（当前仅作标记：@resume 尚无事件 payload）
pub const Event = enum(u8) {
    readable,
    writable,
    timer,
    shutdown,

    pub fn label(self: Event) []const u8 {
        return switch (self) {
            .readable => "R",
            .writable => "W",
            .timer => "T",
            .shutdown => "S",
        };
    }
};

/// 就绪表项：fd（= tasks 下标）在 round 轮（1-based）收到 event 事件
pub const ReadySpec = struct {
    fd: u32,
    round: u32,
    event: Event,
};

fn isReady(ready: []const ReadySpec, fd: u32, round: u32) bool {
    // 事件已到达（计划轮次 <= 本轮时钟）→ 连接就绪可执行
    for (ready) |rs| {
        if (rs.fd == fd and rs.round <= round) return true;
    }
    return false;
}

/// 轮询驱动（epoll_wait + dispatch 循环）：
/// 每轮 resume「已就绪且未完成」的 task 一次（run-to-next-suspend）。
/// 返回 dispatch 总轮数（含全部完成的最后一轮；1-based）。
pub fn pollTasks(
    comptime T: type,
    tasks: []const T,
    sigs: []u8,
    ready: []const ReadySpec,
    max_round: u32,
) u32 {
    var round: u32 = 0;
    while (true) {
        round += 1; // 本轮时钟
        var pending = false;
        for (tasks, 0..) |t, i| {
            if (sigs[i] == 1) continue;
            pending = true;
            if (!isReady(ready, @intCast(i), round)) continue; // 事件未到，继续等
            sigs[i] = @resume(t);
        }
        if (!pending) break;
        if (round >= max_round) break;
    }
    return round;
}

/// 超时驱逐：对所有未完成 task 执行协作制 @cancel。
/// 被取消者在下一个挂起点观察/在 z_call 完成路径提前返回（信号 1）。
pub fn cancelPending(comptime T: type, tasks: []const T, sigs: []u8) usize {
    var n: usize = 0;
    for (tasks, 0..) |t, i| {
        if (sigs[i] != 1) {
            @cancel(t);
            n += 1;
        }
    }
    return n;
}

/// 优雅关闭：cancel 全部挂起者，然后逐个 resume 到完成。
/// 返回完成计数（应 == tasks.len）。
pub fn shutdownAll(comptime T: type, tasks: []const T, sigs: []u8) usize {
    _ = cancelPending(T, tasks, sigs);
    var done: usize = 0;
    for (tasks, 0..) |t, i| {
        var guard: u32 = 0;
        while (sigs[i] != 1) : (guard += 1) {
            if (guard > 64) @panic("shutdownAll: stuck task");
            sigs[i] = @resume(t);
        }
        done += 1;
    }
    return done;
}