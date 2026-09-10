const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// An inferred-type var binding a z_call result, used across a suspend: the V69 replay layer already
// handles it
// (the replay garbage read that expect-fail once feared no longer occurs -- boundary reload and
// promotion take over);
// this case verifies that the accumulation is correct after crossing two segments.
z_fn leaf() u32 {
    _ = @yield();
    return 5;
}
// NOTE: single-z_call form (multi-site compositors NYI): a still crosses leaf's
// suspension, which is the inferred-binding shape under test.
z_fn worker() u32 {
    var a = z_call leaf();
    a += 1;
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