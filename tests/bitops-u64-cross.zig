const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u64;
    pub const ResumeArg = struct {};
};
zfn leaf(v: u64) u64 {
    _ = @yield();
    return v;
}
// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    _ = @yield();
}
zfn worker() u64 {
    var m: u64 = 0xF0F0_F0F0_F0F0_F0F0;
    m ^= zcall leaf(0xFFFF_0000_0000_FFFF);
    _ = zcall yield_leaf();
    return @popCount(m) +% (@as(u64, @ctz(m)) & 63);
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, .{});
    // m = 0x0F0FF0FF_F0FF0F0F ; just sanity non-zero
    if (task.state.done == 0) return error.WantNonzero;
}
