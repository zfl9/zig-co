const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = error{OutOfMemory}!u32;
    pub const ResumeArg = struct {};
};
// ArrayList append across a suspend (the list itself lives on the stack -- pointer stability is
// guaranteed by the allocator)
z_fn leaf(v: u32) u32 { _ = @yield(); return v * 10; }
// NOTE: inferred error set explicitized (z_fn with inferred error set is rejected).
// The bare suspension this case was written with now rides the `yield_leaf` call above
// (spec 1.1 forbids mixing), so the multiple z_call sites stay compositor stations.
// Spec 1.1 forbids mixing z_call and @yield in one body: the bare suspension becomes a call
// into this leaf, which suspends the same number of times (z_call only connects; the leaf
// owns the parking).
z_fn yield_leaf() void {
    _ = @yield();
}
z_fn worker(alloc2: std.mem.Allocator) error{OutOfMemory}!u32 {
    var list: std.ArrayList(u32) = .empty;
    defer list.deinit(alloc2);
    try list.append(alloc2, z_call leaf(1));
    try list.append(alloc2, 2);
    _ = z_call yield_leaf();
    try list.append(alloc2, z_call leaf(3));
    var sum: u32 = 0;
    for (list.items) |x| sum += x;
    return sum;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{alloc});
    while (rt.state == .yielded) @resume(rt, .{});
    if ((try rt.state.done) != 42) return error.Want42;
}
