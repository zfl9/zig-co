const std = @import("std");
// [task head budget] The dominant corpus shape: Result=u32, empty ResumeArg and ctx. With the
// 16-bit alignment field the head is 24 bytes (the old head was 32), so 94% of the corpus frames
// sit one size class lower. The alignment still comes from the entry pointer (8), not the u32
// payload.
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
pub fn main() !void {
    const Task = @Task();
    std.debug.print("size={d} align={d}\n", .{ @sizeOf(Task), @alignOf(Task) });
    if (@sizeOf(Task) != 24) return error.HeadSizeDrifted;
    if (@alignOf(Task) != 8) return error.HeadAlignDrifted;
    std.debug.print("ok task-head-layout-u32\n", .{});
}
