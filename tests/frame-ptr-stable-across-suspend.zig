const std = @import("std");
// V72 转正：帧内指针跨挂起稳定性——挂起前取 &v 存 const，挂起后经指针
// 写新值、原变量读回（同一帧槽地址）。惯用式：异步回调上下文句柄。
// 注意：指针不逃逸任务（任务 done 后帧内存随调度器回收，外部持有悬空）。
z_fn job() u32 {
    var v: u32 = 5;
    const p: *u32 = &v;
    @yield();
    p.* = 9;
    return v;  // 经帧内指针写入，v 读回 9
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, job, .{});
    while (@resume(rt) != 1) {}
    if (rt.result != 9) { std.debug.print("FAIL frame-ptr-stable: {d}\n", .{rt.result}); return error.SnapshotViolation; }
    std.debug.print("ok frame-ptr-stable: {d}\n", .{rt.result});
}
