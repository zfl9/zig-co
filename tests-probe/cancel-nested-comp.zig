// 1b-7 探测：嵌套 cancel 透传（外层被 cancel→内层回卷→外层回卷）。
// outer：z_call inner(1) → z_call leafB(100)；inner：z_call leafA() → ret 7。
// 首驱 yield（g=1）后 @cancel；cancel 驱动：leafA 恢复自然 return→done join 查
// canceling→inner 回卷（ret 7 永不执行，后续 leafB 永不执行）；终局 canceled，g==11。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = struct {}; };
var g: u32 = 0;

z_fn leafA() void {
    g = g + 1;
    _ = @yield();
    g = g + 10;
}
z_fn leafB(v: u32) void {
    g = g + v;
    _ = @yield();
    g = g + 1000;
}
z_fn inner(v: u32) u32 {
    _ = v;
    z_call leafA(); // g: 1 → 11（cancel 驱动后 done → 回卷）
    return 7; // 永不执行
}
z_fn outer(v: u32) u32 {
    const r = z_call inner(v); // 回卷点
    z_call leafB(100); // 永不执行
    return r + 999; // 永不执行
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, outer, .{@as(u32, 1)});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    if (g != 1) return error.BadG;
    // 09-05 语义：@cancel＝置位＋驱动，一驱终局（canceled），禁再 @resume
    // （终局后重驱撞 drive 门卫 panic；2026-09-07 晚 P3-1 F 接管实证，§7.34）。
    @cancel(t, .{});
    switch (t.state) {
        .canceled => {},
        else => return error.NotCanceled,
    }
    if (g != 11) return error.BadFinal;
}
