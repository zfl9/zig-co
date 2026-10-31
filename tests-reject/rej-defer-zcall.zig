// error: zcall is not allowed in a defer or errdefer
// Companion to rej-defer-suspend.zig: there are exactly two suspending primitives (@yield and
// zcall), so both must be rejected inside a defer body. The gate is the AstGen depth counter
// (zNoteCall runs before the callee/argument-count checks, so this is the first error); Sema alone cannot
// see the shape, because a defer body is analyzed first at depth 0 and re-analyzed only at the
// exit point.
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
var g: u32 = 0;

zfn helper(v: u32) void {
    g += v;
    _ = @yield();
}
zfn leaf(v: u32) void {
    defer {
        zcall helper(v);
    }
    g += v;
    _ = @yield();
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, leaf, .{1});
    while (t.state == .yielded) @resume(t, .{});
}
