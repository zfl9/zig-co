// 深组合: try 解包错误联合 z_call 结果 + 跨挂起使用（地道 zig 构造）。
// try 的载荷解包结果跨多段（跨两个 @yield）使用=支持路径（实测通过）。
// 注: 两个 try 解包结果的组合跨段是已知边界（Liveness 残留崩，见 progress）。
const std = @import("std");

z_fn maybe(id: u32) anyerror!u32 {
    @yield();
    if (id > 10) return error.TooBig;
    return id * 2;
}

z_fn chef(n: u32) anyerror!u32 {
    const a = try z_call maybe(n);
    @yield();
    @yield();
    return a;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, chef, .{5});
    var sig: u8 = undefined;
    var n: u32 = 0;
    while (true) {
        sig = @resume(rt);
        n += 1;
        if (n > 8) std.debug.panic("too many resumes", .{});
        if (sig == 1) break;
    }
    // chef(5): a = maybe(5) = 10，跨两个 @yield 使用
    if ((try rt.result) != 10) std.debug.panic("zfn-try-call: want 10, got {d}", .{try rt.result});
}