// A slice parameter written through a `for (buf) |*b|` loop inside a leaf, called from a worker
// with a z_call: the slice header and the element pointer cross the suspend, and the arm that
// follows the loop is the leaf's own unreachable tail. Expect 3*7 = 21.
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
z_fn fill(buf: []u32, v: u32) u32 {
    _ = @yield();
    for (buf) |*b| b.* = v;
    return @intCast(buf.len);
}
// The spec's z-element classification forbids mixing z_call and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (z_call
// only connects; the leaf owns the parking).
z_fn yield_leaf() void {
    _ = @yield();
}
z_fn worker() u32 {
    var data: [6]u32 = undefined;
    const half = data[0..3];
    const rest = data[3..];
    _ = z_call fill(half, 1);
    _ = z_call fill(rest, 2);
    _ = z_call yield_leaf();
    var sum: u32 = 0;
    for (data) |x| sum += x * x;
    return sum + @as(u32, @intCast(data.len));
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 21) return error.Want21;
}
