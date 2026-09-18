const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// implicit-type const: a z_call result across a suspend (no .as wrapper; the use site references
// the z_call instruction directly)
z_fn leaf(v: u32) u32 {
    _ = @yield();
    return v * 10;
}
z_fn worker() u32 {
    const a = z_call leaf(1);
    const b = z_call leaf(2);
    return a + b;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    // Two suspensions; drive exactly to completion (signals are gone).
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 30) return error.ValueMismatch;
}
