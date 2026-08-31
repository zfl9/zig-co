// 【R2 转正】@cImport C 互操作跨挂起（真实网络程序封装 C 库）——
// 用系统 libc 头（stdio.h）的 abs()：跨挂起调用 C 函数。
// 注：@cInclude 相对路径在 z fork 会误报 "libc headers not available"
// （路径解析失败路径），绝对路径/系统头可用——R2 实证。
const std = @import("std");
const c = @cImport({
    @cInclude("stdlib.h");
});

z_fn cabs(v: i32) i32 {
    @yield();
    return c.abs(v);
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, cabs, .{-42});
    while (@resume(rt) != 1) {}
    if (rt.result != 42) std.debug.panic("want 42, got {d}", .{rt.result});
    std.debug.print("ok: cimport abs\n", .{});
}
