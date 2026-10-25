const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
z_fn pick(a: bool, v: u32) u32 {
    _ = @yield();
    return if (a) v else v * 100;
}
// The spec's z-element classification forbids mixing z_call and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (z_call
// only connects; the leaf owns the parking).
z_fn yield_leaf() void {
    _ = @yield();
}
z_fn worker(n: u32) u32 {
    const x = if (n % 2 == 0) z_call pick(true, n) else z_call pick(false, n);
    _ = z_call yield_leaf();
    return x + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const r1 = try @spawn(alloc, worker, .{@as(u32, 4)});
    while (r1.state == .yielded) @resume(r1, .{});
    if (r1.state.done != 5) return error.Want5;
    const r2 = try @spawn(alloc, worker, .{@as(u32, 5)});
    while (r2.state == .yielded) @resume(r2, .{});
    if (r2.state.done != 501) return error.Want501;
}
