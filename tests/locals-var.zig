const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
zfn child() u32 {
    _ = @yield();
    return 5;
}
// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    _ = @yield();
}
zfn parent() u32 {
    var x: u32 = 1;
    const a = zcall child();
    x += a; // x is defined in segment 0 and used in interval 1 (crossing)
    _ = zcall yield_leaf(); // suspend point
    return x;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, parent, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 6) return error.ValueMismatch;
}
