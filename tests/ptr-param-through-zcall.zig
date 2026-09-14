// [R3 graduated] A pointer parameter passed to a z_call subtask (a buffer shared across tasks) --
// the orchestrator passes main's &buf to the writer subtask, which writes 999.

const std = @import("std");

pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};

z_fn writer(buf: *u32) void {
    _ = @yield();
    buf.* = 999;
}

z_fn orchestrator(buf: *u32) u32 {
    _ = @yield();
    z_call writer(buf); // pass the pointer to the subtask
    return buf.*;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    var buf: u32 = 0;
    const rt = try @spawn(gpa, orchestrator, .{&buf});
    while (rt.state == .yielded) @resume(rt, .{});
    if (buf != 999 or rt.state.done != 999) {
        return error.Want999;
    }
    std.debug.print("ok: ptr through z_call\n", .{});
}
