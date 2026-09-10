const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Stress: a long dependency chain -- const-promoted values plus arithmetic-dependent instructions
// carried segment by
// segment across 4 suspend points. Every boundary has to re-analyze the dependencies of b=a+1, c=b+1, d=c+1.
// Expect result = 4.
z_fn leaf(v: u32) u32 {
    _ = @yield();
    return v;
}
z_fn chain() u32 {
    const a = z_call leaf(1);
    _ = @yield();
    const b = a + 1;
    _ = @yield();
    const c = b + 1;
    _ = @yield();
    const d = c + 1;
    _ = @yield();
    return d;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const r = try @spawn(alloc, chain, .{});
    while (r.state == .yielded) @resume(r, .{});
    if (r.state.done != 4) return error.ValueMismatch;
    std.debug.print("t:ok\n", .{});
}
