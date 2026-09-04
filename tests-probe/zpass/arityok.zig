// 期望：链接成功，RUN=0（compositor 纯转发最小环：drive→leaf yield→resume 链→done）。
const std = @import("std");

z_fn leaf(a: u32) void {
    _ = a;
    @yield();
}

z_fn comp() void {
    z_call leaf(41);
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), comp, .{});
    _ = t;
}
