const std = @import("std");
// V72 转正：fail-zfn-comptime-param 的官方替代方案——运行时参数 +
// 调用点 comptime 常量实参（泛型风格异步任务惯用式）。z_fn 参数
// 不可为 comptime（帧声明期无编译期值），调用点常量走运行时传参。
z_fn fill(buf: []u32, size: usize) u32 {
    @yield();
    var i: usize = 0;
    while (i < size) : (i += 1) buf[i] = @intCast(i * 2);
    return @intCast(size);
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    var buf: [8]u32 = undefined;
    const rt = try @spawn(gpa, fill, .{ &buf, @as(usize, 8) });
    while (@resume(rt) != 1) {}
    if (rt.result != 8 or buf[7] != 14) {
        std.debug.print("FAIL comptime-const-arg: {d} {d}\n", .{ rt.result, buf[7] }); return error.SnapshotViolation;
    }
    std.debug.print("ok comptime-const-arg: {d} {d}\n", .{ rt.result, buf[7] });
}
