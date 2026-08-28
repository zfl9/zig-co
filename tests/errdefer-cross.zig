const std = @import("std");
// errdefer 修改全局 + 错误路径跨挂起返回（errdefer 应在任务错误传播时
// 触发）。期望：error.Trigger（rt.result 错误呈现）+ g_ev==100。
var g_ev: u32 = 0;
const E4 = error{Trigger};
z_fn job() E4!u32 {
    errdefer g_ev += 100;
    @yield();
    return error.Trigger;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    if (rt.result) |_| {
        std.debug.print("FAIL errdefer-cross: expected error\n", .{});
        return error.SnapshotViolation;
    } else |e| {
        if (e != error.Trigger or g_ev != 100) {
            std.debug.print("FAIL errdefer-cross: e={s} g_ev={d}\n", .{@errorName(e), g_ev});
            return error.SnapshotViolation;
        }
        std.debug.print("ok errdefer-cross: err propagated, g_ev={d}\n", .{g_ev});
    }
}
