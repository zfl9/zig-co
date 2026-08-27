const std = @import("std");
// V72 转正：z_fn 返回 ?u32——true/false 两个任务分别返回 42/null，
// main 侧 orelse 解包断言。optional 返回值经任务指针 rt.result 读取。
z_fn job(found: bool) ?u32 {
    @yield();
    if (found) return 42;
    return null;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, job, .{true});
    while (@resume(rt) != 1) {}
    const v = rt.result orelse { std.debug.print("FAIL ret-optional: null\n", .{}); return error.SnapshotViolation; };
    if (v != 42) { std.debug.print("FAIL ret-optional: {d}\n", .{v}); return error.SnapshotViolation; }
    const rt2 = try @spawn(gpa, job, .{false});
    while (@resume(rt2) != 1) {}
    if (rt2.result != null) { std.debug.print("FAIL ret-optional: expected null\n", .{}); return error.SnapshotViolation; }
    std.debug.print("ok ret-optional: {d} + null\n", .{v});
}
