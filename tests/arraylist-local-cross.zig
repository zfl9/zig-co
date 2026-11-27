const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = error{OutOfMemory}!u32;
    pub const ResumeArg = struct {};
};
// ArrayList append across a suspend (the list itself lives on the stack -- pointer stability is
// guaranteed by the allocator). The `try` on each append is what reaches the tail of an error
// path that suspends in the middle, so the case pins the sum the appends actually carried.
zfn leaf(v: u32) u32 {
    _ = @yield();
    return v * 10;
}
// The spec's z-element classification forbids mixing zcall and @yield in one body, so the bare
// suspension this case was written with becomes a call into this leaf: the leaf owns the parking,
// the suspend point connects.
// The error set is explicit because an inferred one is rejected for a zfn.
zfn yield_leaf() void {
    _ = @yield();
}
zfn worker(alloc2: std.mem.Allocator) error{OutOfMemory}!u32 {
    var list: std.ArrayList(u32) = .empty;
    defer list.deinit(alloc2);
    try list.append(alloc2, zcall leaf(1));
    try list.append(alloc2, 2);
    _ = zcall yield_leaf();
    try list.append(alloc2, zcall leaf(3));
    var sum: u32 = 0;
    for (list.items) |x| sum += x;
    return sum;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{alloc});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, .{});
    if ((try task.state.done) != 42) return error.Want42;
}
