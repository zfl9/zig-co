// 【V80 转正】comptime 可折叠数组长度（[blen(4)]u32）跨挂起：
// zirLenLazy 加 block_comptime 官方求值分支（resolveInlineBody，与 B3
// 泛型实例化同款机制），长度与字面量 [8]u32 同待遇；求值失败/非整值
// 降级留栈原拒绝路径。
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

