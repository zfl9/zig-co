const std = @import("std");
// 【高危形态】z_fn 返回指向自身帧内 struct 的指针（逃逸）。任务帧
// 生命周期 = rt 持有期契约下应仍有效——测现行为并文档化。
// 期望：42。
const P = struct { x: u32 };
z_fn job() *P {
    var v: P = .{ .x = 42 };
    @yield();
    return &v;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got = rt.result.x;
    if (got != 42) {
        std.debug.print("FAIL ret-frame-ptr: got {d}\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok ret-frame-ptr: {d}\n", .{got});
}
