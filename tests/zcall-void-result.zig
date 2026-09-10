const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// A void-returning z_call as a statement (no result binding; control against zcall-discard's u32 discard)
z_fn leaf() void {
    _ = @yield();
    std.debug.print("L", .{});
}
z_fn worker() u32 {
    z_call leaf();
    _ = @yield();
    std.debug.print("W", .{});
    return 3;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    // leaf suspends -> leaf prints L on completion, worker suspends -> worker prints
    // W on completion. Drive exactly to completion (signals are gone).
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 3) return error.ValueMismatch;
}
