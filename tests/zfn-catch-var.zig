// T2 转正（V59 B2 根治后形态稳定）: catch 解包结果显式 var 绑定 + 跨挂起使用
// （B2 曾误拒: 块 def_seq 记录时机错；现 def_seq=结果诞生时刻=支持）
const std = @import("std");

z_fn maybe(id: u32) anyerror!u32 {
    @yield();
    if (id > 10) return error.TooBig;
    return id * 2;
}

z_fn chef(n: u32) u32 {
    var b: u32 = z_call maybe(n + 100) catch 7;
    b *= 1; // var 需一次突变（zig 语义）
    @yield();
    return b;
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
        if (n > 5) std.debug.panic("zfn-catch-var: too many resumes", .{});
        if (sig == 1) break;
    }
    // maybe(105) 错 → catch 7
    if (rt.result != 7) std.debug.panic("zfn-catch-var: want 7, got {d}", .{rt.result});
}