const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
zfn leaf_a(v: u32) u32 {
    _ = @yield();
    return v + 1;
}
zfn leaf_b(v: u32) u32 {
    _ = @yield();
    return v * 2;
}
zfn caller() u32 {
    var acc: u32 = 100;
    acc += zcall leaf_a(10);
    acc += zcall leaf_b(20);
    return acc;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, caller, .{});
    defer task.free(alloc);
    // NOTE: two zcall sites (multi-site compositors NYI); migrates as-is.
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 151) return error.ValueMismatch;
}
