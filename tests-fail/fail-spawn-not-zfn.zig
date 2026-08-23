const std = @import("std");
// expect-fail: @spawn 目标必须是 z_fn(普通函数无帧类型)
fn plain() void {}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, plain, .{});
    _ = rt;
}