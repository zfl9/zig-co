// T1 转正（V59 B1 根治后形态稳定）: 双 try 解包结果组合跨段——
// 两个 try z_call 同段, return a+b 跨挂起（B1 曾 Liveness 残留崩 rc=134）
const std = @import("std");

z_fn maybe(id: u32) anyerror!u32 {
    @yield();
    if (id > 10) return error.TooBig;
    return id * 2;
}

z_fn worker() anyerror!u32 {
    const a = try z_call maybe(1);
    const b = try z_call maybe(2);
    @yield();
    return a + b;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    var sig: u8 = undefined;
    var n: u32 = 0;
    while (true) {
        sig = @resume(rt);
        n += 1;
        if (n > 8) std.debug.panic("zfn-try-two-call: too many resumes", .{});
        if (sig == 1) break;
    }
    // a=2, b=4 → 6
    if ((try rt.result) != 6) std.debug.panic("zfn-try-two-call: want 6, got {d}", .{try rt.result});
}