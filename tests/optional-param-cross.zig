// 【V75】optional 值参数 + orelse 解包绑定跨挂起。
// 机制：同 errunion-param——orelse 块结果入快照槽（值快照）。
const std = @import("std");
// ?u32 值参数（optional 值，非指针）跨挂起 orelse 解包。
// 期望：6（5+1）。
z_fn job(e: ?u32) u32 {
    const v = e orelse 0;
    @yield();
    return v + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{@as(?u32, 5)});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 6) {
        std.debug.print("FAIL optional-param-cross: got {d} want 6\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok optional-param-cross: {d}\n", .{got});
}
