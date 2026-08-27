const std = @import("std");
// V72 转正：defer 块内 @yield——帧机制下 defer 段挂起后仍正确续跑
// （defer 挂起实测安全：函数 return 路径上 yield，resume 后完成清理）。
z_fn job() u32 {
    defer {
        @yield();
    }
    return 5;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, job, .{});
    while (@resume(rt) != 1) {}
    if (rt.result != 5) { std.debug.print("FAIL defer-yield-cross: {d}\n", .{rt.result}); return error.SnapshotViolation; }
    std.debug.print("ok defer-yield-cross: {d}\n", .{rt.result});
}
