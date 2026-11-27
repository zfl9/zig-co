const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
zfn pick(a: bool, v: u32) u32 {
    @yield();
    return if (a) v else v * 100;
}
// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    @yield();
}
zfn worker(n: u32) u32 {
    const x = if (n % 2 == 0) zcall pick(true, n) else zcall pick(false, n);
    _ = zcall yield_leaf();
    return x + 1;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t1 = try @spawn(alloc, worker, .{@as(u32, 4)});
    defer t1.free(alloc);
    while (t1.state == .yielded) @resume(t1, {});
    if (t1.state.done != 5) return error.Want5;
    const t2 = try @spawn(alloc, worker, .{@as(u32, 5)});
    defer t2.free(alloc);
    while (t2.state == .yielded) @resume(t2, {});
    if (t2.state.done != 501) return error.Want501;
}
