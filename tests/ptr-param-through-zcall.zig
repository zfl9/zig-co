// A pointer parameter passed to a z_call subtask (a buffer shared across tasks) --
// the orchestrator passes main's &buf to the writer subtask, which writes 999.

const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

z_fn writer(buf: *u32) void {
    _ = @yield();
    buf.* = 999;
}

// The spec's z-element classification forbids mixing z_call and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (z_call
// only connects; the leaf owns the parking).
z_fn yield_leaf() void {
    _ = @yield();
}
z_fn orchestrator(buf: *u32) u32 {
    _ = z_call yield_leaf();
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
