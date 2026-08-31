const std = @import("std");
// B2: z_fn 内 plain 边界 + anytype 泛型（P2，原 B2 plain 调 z_fn 为非法已收口）
// z_fn 内同段调用 plain helper，后 @yield 再使用 anytype 泛型结果，验证 plain 边界与 dedup 不干扰。
fn plainHelper(x: u32) u32 { return x * 2; }
z_fn leafAdd(a: u32, b: u32) u32 {
    return a + b;
}
z_fn worker() u32 {
    const p = plainHelper(3); // 6，同段 plain 调用
    const v = z_call leafAdd(p, 1); // 7，非泛型 z_call 跨段
    @yield();
    return v; // 跨段使用 anytype 结果
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), worker, .{});
    while (@resume(rt) == 0) {}
    if (rt.result != 7) @panic("plain generic anytype fail");
}
