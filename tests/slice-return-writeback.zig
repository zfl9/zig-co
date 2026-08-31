// 【R3 转正】z_fn 返回 slice 并写回 main buffer（ret-slice-escape 写对照）——
// 填 99 后返回，main 验证。

const std = @import("std");

z_fn fill_slice(buf: []u32) []u32 {
    @yield();
    for (buf) |*b| b.* = 99;
    return buf;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    var buf: [4]u32 = .{ 1, 2, 3, 4 };
    const rt = try @spawn(gpa, fill_slice, .{&buf});
    while (@resume(rt) != 1) {}
    // 返回的 slice 应指向 main 的 buf（写回生效）
    const s = rt.result;
    if (s.len != 4) std.debug.panic("len want 4, got {d}", .{s.len});
    var ok = true;
    for (s) |v| {
        if (v != 99) ok = false;
    }
    if (!ok) std.debug.panic("fill failed: {d}{d}{d}{d}", .{ s[0], s[1], s[2], s[3] });
    if (buf[0] != 99 or buf[3] != 99) std.debug.panic("main buf not written", .{});
    std.debug.print("ok: slice write-back\n", .{});
}
