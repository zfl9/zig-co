const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Boundary: z_call inside an if branch (one suspending subtask per branch)
z_fn leaf(v: u32) u32 {
    _ = @yield();
    return v * 10;
}
// The spec's z-element classification forbids mixing z_call and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (z_call
// only connects; the leaf owns the parking).
z_fn yield_leaf() void {
    _ = @yield();
}
z_fn worker(flag: bool) u32 {
    if (flag) {
        const a = z_call leaf(1);
        _ = z_call yield_leaf();
        return a;
    } else {
        const b = z_call leaf(2);
        _ = z_call yield_leaf();
        _ = z_call yield_leaf();
        return b;
    }
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt1 = try @spawn(alloc, worker, .{true});
    const rt2 = try @spawn(alloc, worker, .{false});
    // True branch: 2 suspends; false branch: 3 suspends. Drive each exactly
    // to completion (re-driving done is UB; the original extra resumes re-drove).
    while (rt1.state == .yielded) @resume(rt1, .{});
    while (rt2.state == .yielded) @resume(rt2, .{});
    std.debug.print("VAL[rt1]={d}\n", .{rt1.state.done});
    if (rt1.state.done != 10) return error.ValueMismatch1;
    std.debug.print("VAL[rt2]={d}\n", .{rt2.state.done});
    if (rt2.state.done != 20) return error.ValueMismatch2;
}
