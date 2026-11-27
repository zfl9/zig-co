const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
zfn pick(a: bool, v: u32) u32 {
    _ = @yield();
    return if (a) v else v * 100;
}
// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    _ = @yield();
}
zfn worker(n: u32) u32 {
    const x = if (n % 2 == 0) zcall pick(true, n) else zcall pick(false, n);
    _ = zcall yield_leaf();
    return x + 1;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const r1 = try @spawn(alloc, worker, .{@as(u32, 4)});
    defer r1.free(alloc);
    while (r1.state == .yielded) @resume(r1, .{});
    if (r1.state.done != 5) return error.Want5;
    const r2 = try @spawn(alloc, worker, .{@as(u32, 5)});
    defer r2.free(alloc);
    while (r2.state == .yielded) @resume(r2, .{});
    if (r2.state.done != 501) return error.Want501;
}
