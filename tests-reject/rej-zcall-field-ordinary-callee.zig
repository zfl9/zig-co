// error: zcall callee must be a zfn, found 'fn (u32, u32, u32, u32, u32) void'
// The callee test runs before any argument-count arithmetic. An ordinary function reached through field syntax
// has no hidden tail, so measuring its arguments against one would report a count that belongs to
// the zfn ABI ("expected 5 argument(s), found 3" for a call with no arguments at all); naming the
// callee shape is the whole answer instead.
const std = @import("std");
const ns = struct {
    fn ordinary_fn(a: u32, b: u32, c: u32, d: u32, e: u32) void {
        _ = a + b + c + d + e;
    }
};
zfn comp() void {
    zcall ns.ordinary_fn();
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), comp, .{});
    _ = t;
}
