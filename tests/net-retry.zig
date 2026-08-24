// 真实场景: 请求重试——第一次 z_call 请求失败（child 返回 error），catch 回退
// 0 后重试第二次（新 child 实例成功）。模拟网络请求重试；g_req 全局计数跨
// 调用实例递增（每次 z_call 是新的 child）。
const std = @import("std");

var g_req: u32 = 0;
var g_retry: u32 = 0;

z_fn req(id: u32) anyerror!u32 {
    g_req += 1;
    @yield();
    if (g_req == 1) return error.NetFail; // 第一次调用必然失败
    return id;
}

z_fn client(id: u32) u32 {
    var r: u32 = z_call req(id) catch 0;
    if (r == 0) {
        g_retry += 1;
        r = z_call req(id) catch 0;
    }
    return r;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, client, .{42});
    var sig: u8 = 0;
    var n: u32 = 0;
    while (sig != 1) {
        n += 1;
        if (n > 8) std.debug.panic("net-retry: too many resumes", .{});
        sig = @resume(rt);
    }
    if (rt.result != 42) std.debug.panic("net-retry: want 42, got {d}", .{rt.result});
    if (g_req != 2) std.debug.panic("net-retry: reqs want 2, got {d}", .{g_req});
    if (g_retry != 1) std.debug.panic("net-retry: retries want 1, got {d}", .{g_retry});
}