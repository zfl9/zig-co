// 【R3 转正】指针参数传给 z_call 子任务（跨任务共享缓冲）——
// orchestrator 把 main 的 &buf 传给 writer 子任务写 999。

const std = @import("std");

z_fn writer(buf: *u32) void {
    @yield();
    buf.* = 999;
}

z_fn orchestrator(buf: *u32) u32 {
    @yield();
    z_call writer(buf);  // 指针传给子任务
    return buf.*;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    var buf: u32 = 0;
    const rt = try @spawn(gpa, orchestrator, .{&buf});
    while (@resume(rt) != 1) {}
    if (buf != 999 or rt.result != 999) {
        std.debug.panic("want 999, got buf={d} r={d}", .{ buf, rt.result });
    }
    std.debug.print("ok: ptr through z_call\n", .{});
}
