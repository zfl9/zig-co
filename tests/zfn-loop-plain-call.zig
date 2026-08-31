// 【R2 转正】z_fn 内 while 循环 + 普通函数调用（曾 Liveness 崩溃）——
// 修复：循环头预扫描只认 z_call modifier（Sema.zig），普通 call 不再触发
// 循环头刷新注入。sum = plain(0..2) = 1+2+3 = 6。

const std = @import("std");
fn plain(v: u32) u32 { return v + 1; }
z_fn mid(n: u32) u32 {
    var sum: u32 = 0;
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        sum += plain(i);
    }
    return sum;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, mid, .{3});
    while (@resume(rt) != 1) {}
    if (rt.result != 6) @panic("bad");
}
