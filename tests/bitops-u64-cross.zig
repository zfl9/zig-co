const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u64;
    pub const ResumeArg = struct {};
};
z_fn leaf(v: u64) u64 {
    _ = @yield();
    return v;
}
// The spec's z-element classification forbids mixing z_call and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (z_call
// only connects; the leaf owns the parking).
z_fn yield_leaf() void {
    _ = @yield();
}
z_fn worker() u64 {
    var m: u64 = 0xF0F0_F0F0_F0F0_F0F0;
    m ^= z_call leaf(0xFFFF_0000_0000_FFFF);
    _ = z_call yield_leaf();
    return @popCount(m) +% (@as(u64, @ctz(m)) & 63);
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    // m = 0x0F0FF0FF_F0FF0F0F ; just sanity non-zero
    if (rt.state.done == 0) return error.WantNonzero;
}
