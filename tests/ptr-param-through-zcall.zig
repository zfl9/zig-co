// A pointer parameter passed to a zcall callee (a buffer shared by caller and callee, both in the
// same task) -- the orchestrator passes main's &buf to the writer callee, which writes 999.

const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn writer(buf: *u32) void {
    _ = @yield();
    buf.* = 999;
}

// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    _ = @yield();
}
zfn orchestrator(buf: *u32) u32 {
    _ = zcall yield_leaf();
    zcall writer(buf); // pass the pointer to the callee
    return buf.*;
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const gpa = gpa_state.allocator();
    var buf: u32 = 0;
    const task = try @spawn(gpa, orchestrator, .{&buf});
    defer task.free(gpa);
    while (task.state == .yielded) @resume(task, .{});
    if (buf != 999 or task.state.done != 999) {
        return error.Want999;
    }
    std.debug.print("ok: ptr through zcall\n", .{});
}
