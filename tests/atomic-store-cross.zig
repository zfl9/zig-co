const std = @import("std");
// 【崩点变体】@atomicStore 跨挂起（p06 load 崩——store 对照）。
// 期望：5（store 后全局读）。
var g: u32 = 0;
z_fn job() u32 {
    @atomicStore(u32, &g, 5, .monotonic);
    @yield();
    return g;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 5) {
        std.debug.print("FAIL atomic-store: got {d} want 5\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok atomic-store: {d}\n", .{got});
}
