// error: zcall callee must be a zfn, found 'fn (u32, u32, u32, u32, u32) void'
// The direct path's half of rej-zcall-field-ordinary_fn-callee.zig. Three of an ordinary function's five
// parameters are not a hidden tail, and counting them as one would report "expected 2 arguments,
// found 0" -- a number the program never wrote, for a callee that is not a zfn at all. The callee
// test runs first, so the shape is what gets named.
const std = @import("std");
fn ordinary_fn(a: u32, b: u32, c: u32, d: u32, e: u32) void {
    _ = a + b + c + d + e;
}
zfn comp() void {
    zcall ordinary_fn();
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), comp, .{});
    _ = t;
}
