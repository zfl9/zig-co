const std = @import("std");
// 【高危形态】z_fn 返回指向自身帧内 buffer 的 slice——任务结束后
// main 读 rt.result 指向已释放/复用帧内存。测现行为（可能崩/垃圾/
// 巧合正常——无论哪个都需语义裁决：拒绝 or 文档化生命周期）。

z_fn job() []u32 {
    var buf: [4]u32 = .{ 1, 2, 3, 4 };
    @yield();
    return &buf;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: []u32 = rt.result;
    std.debug.print("ret-slice-escape: got={d},{d},{d},{d}\n", .{ got[0], got[1], got[2], got[3] });
    if (got[0] != 1) return error.SnapshotViolation;
}
