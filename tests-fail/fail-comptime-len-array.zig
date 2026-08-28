// error: 数组长度表达式来自（编译期可折叠的）函数调用 [blen(4)]u32 ——
//        类型判为泛型实例（generic instantiation），帧提升不支持。
//        （暂以优雅拒绝收口；改善方向：长度 const 折叠后再判——与
//        字面量 [8]u32 同待遇。const N = blen(4) 形态是否放行待集中
//        处理时验证。）
const std = @import("std");
// 编译期求值的数组长度（blen(4)）跨挂起。
// 期望：42。
fn blen(n: u32) u32 { return n * 2; }
z_fn job() u32 {
    var buf: [blen(4)]u32 = [_]u32{0} ** 8;
    buf[3] = 42;
    @yield();
    return buf[3];
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 42) {
        std.debug.print("FAIL comptime-len-array-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok comptime-len-array-cross: {d}\n", .{got});
}

