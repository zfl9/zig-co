const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Boundary: zcall directly inside a return expression (no const binding, no suspend afterwards)
zfn leaf(v: u32) u32 {
    _ = @yield();
    return v * 10;
}
zfn worker() u32 {
    return zcall leaf(5) + 1;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    defer rt.free(alloc);
    // One suspension; drive exactly to completion (the original second resume re-drove).
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 51) return error.Want51;
}
