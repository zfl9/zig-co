const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// defer interacting with a zcall result: the defer writes a global; after the suspend the main
// path and the defer each
// take a copy of the zcall result; expect r=42 and g_result=42.
var g_result: u32 = 0;

zfn helper() u32 {
    _ = @yield();
    return 42;
}

// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    _ = @yield();
}
zfn job() u32 {
    const r = zcall helper();
    defer g_result = r;
    _ = zcall yield_leaf();
    if (r != 42) @panic("defer zcall result violated");
    return r;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 42 or g_result != 42) return error.WrongResult;
}
