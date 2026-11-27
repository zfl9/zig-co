const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Boundary: zcall inside an if branch (one suspending callee per branch)
zfn leaf(v: u32) u32 {
    _ = @yield();
    return v * 10;
}
// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    _ = @yield();
}
zfn worker(flag: bool) u32 {
    if (flag) {
        const a = zcall leaf(1);
        _ = zcall yield_leaf();
        return a;
    } else {
        const b = zcall leaf(2);
        _ = zcall yield_leaf();
        _ = zcall yield_leaf();
        return b;
    }
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const rt1 = try @spawn(alloc, worker, .{true});
    defer rt1.free(alloc);
    const rt2 = try @spawn(alloc, worker, .{false});
    defer rt2.free(alloc);
    // True branch: 2 suspends; false branch: 3 suspends. Drive each exactly
    // to completion (re-driving done is UB; the original extra resumes re-drove).
    while (rt1.state == .yielded) @resume(rt1, .{});
    while (rt2.state == .yielded) @resume(rt2, .{});
    std.debug.print("VAL[rt1]={d}\n", .{rt1.state.done});
    if (rt1.state.done != 10) return error.ValueMismatch1;
    std.debug.print("VAL[rt2]={d}\n", .{rt2.state.done});
    if (rt2.state.done != 20) return error.ValueMismatch2;
}
