// [R3 graduated] A pointer parameter passed to a z_call subtask (a buffer shared across tasks) --
// the orchestrator passes main's &buf to the writer subtask, which writes 999.

const std = @import("std");

z_fn writer(buf: *u32) void {
    @yield();
    buf.* = 999;
}

z_fn orchestrator(buf: *u32) u32 {
    @yield();
    z_call writer(buf);  // pass the pointer to the subtask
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
