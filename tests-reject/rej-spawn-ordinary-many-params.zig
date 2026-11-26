// error: @spawn target must be a zfn, found 'fn (u32, u32, u32, u32, u32) void'
// @spawn orders its checks like the two zcall paths: the target being a zfn comes first, so an ordinary
// function is named as such instead of being measured against the hidden tail (which would have
// reported "expected 2 arguments, found 0" for a spawn that passed no arguments).
const std = @import("std");
fn ordinary_fn(a: u32, b: u32, c: u32, d: u32, e: u32) void {
    _ = a + b + c + d + e;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), ordinary_fn, .{});
    _ = t;
}
