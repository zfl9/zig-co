// 【R3 转正】@task() 指针在嵌套 z_call 链稳定（多级取消检查）——
// 正常完成 8；挂起期间取消 → 恢复后观察 canceled 提前返回 0。

const std = @import("std");

z_fn leaf(v: u32) u32 {
    @yield();
    return v;
}

z_fn mid(v: u32) u32 {
    // 嵌套 z_call：leaf 挂起期间 mid 也挂起
    const r = z_call leaf(v);
    // 恢复后：@task() 应仍指向 root 帧（mid 的 root）
    const t = @task();
    if (t.canceled) return 0;
    return r + 1;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    // 场景 A：正常完成
    const rt = try @spawn(gpa, mid, .{7});
    while (@resume(rt) != 1) {}
    if (rt.result != 8) std.debug.panic("A want 8, got {d}", .{rt.result});
    // 场景 B：挂起期间取消 → mid 恢复后检查 @task().canceled → 提前返回 0
    const rt2 = try @spawn(gpa, mid, .{7});
    @cancel(rt2);
    while (@resume(rt2) != 1) {}
    if (rt2.result != 0) std.debug.panic("B want 0, got {d}", .{rt2.result});
    std.debug.print("ok: @task in nested z_call\n", .{});
}
