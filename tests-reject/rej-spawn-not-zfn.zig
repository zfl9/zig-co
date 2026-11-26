// error: @spawn target must be a zfn, found 'fn () void'
// An ordinary function has no frame type to synthesize a Task frame from.
const std = @import("std");
fn ordinary_fn() void {}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, ordinary_fn, .{});
    _ = rt;
}
