// 深组合: comptime 参数的替代方案——运行时参数 + 调用点编译期常量。
// z_fn 的 `comptime times` 参数声明期被拒(泛型重入限制), 这里用普通运行时
// 参数、调用点传常量(如 3)，actor 内跨挂起使用该值——覆盖「常量调用」路径。
const std = @import("std");

z_fn rep(seed: u32) u32 {
    @yield();
    return seed * 3; // 3: 编译期常量, seed: 调用点传入(5)
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, rep, .{5});
    var sig: u8 = undefined;
    var n: u32 = 0;
    while (true) {
        sig = @resume(rt);
        n += 1;
        if (n > 5) @panic("too many resumes");
        if (sig == 1) break;
    }
    if (rt.result != 15) @panic("zfn-const-call: want 15");
}