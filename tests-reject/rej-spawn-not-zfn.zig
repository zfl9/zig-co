// error: @spawn target must be a zfn, found 'fn () void'
// An ordinary function has no frame type to synthesize a Task frame from.
const std = @import("std");
fn plain() void {}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, plain, .{});
    _ = rt;
}
