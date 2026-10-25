const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// An inferred-type var binding a z_call result, used across a suspend: the replay layer already
// handles it
// (the replay garbage read that expect-fail once feared no longer occurs -- boundary reload and
// promotion take over);
// this case verifies that the accumulation is correct after crossing two segments.
z_fn leaf() u32 {
    _ = @yield();
    return 5;
}
// The spec's z-element classification forbids mixing z_call and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (z_call
// only connects; the leaf owns the parking).
z_fn yield_leaf() void {
    _ = @yield();
}
z_fn worker() u32 {
    var a = z_call leaf();
    a += 1;
    _ = z_call yield_leaf();
    return a;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    // Re-driving a done task is UB, so drive exactly to completion.
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 6) return error.Want6;
    std.debug.print("ok {d}\n", .{rt.state.done});
}
