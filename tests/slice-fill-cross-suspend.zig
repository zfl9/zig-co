// A slice parameter written through a `for (buf) |*b|` loop inside a leaf, called from a worker
// with a zcall: the slice header and the element pointer cross the suspend, and the arm that
// follows the loop is the leaf's own unreachable tail. Expect 3*7 = 21.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
zfn fill(buf: []u32, v: u32) u32 {
    _ = @yield();
    for (buf) |*b| b.* = v;
    return @intCast(buf.len);
}
// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    _ = @yield();
}
zfn worker() u32 {
    var data: [6]u32 = undefined;
    const half = data[0..3];
    const rest = data[3..];
    _ = zcall fill(half, 1);
    _ = zcall fill(rest, 2);
    _ = zcall yield_leaf();
    var sum: u32 = 0;
    for (data) |x| sum += x * x;
    return sum + @as(u32, @intCast(data.len));
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 21) return error.Want21;
}
