const std = @import("std");
// [task head budget] Result=u8: the state union's payload is one byte, but the entry pointer,
// u32 size, u16 alignment, tag and cancel flag still round the head up to 24 bytes. This is the
// deliberate cost of the 16-bit bytes field versus a u8 log2 field (which would fit in 16);
// the dominant u32 shape pays 24 either way, and the u8 log2 form lost the resume benchmark.
pub const ZTaskContext = struct {
    pub const Result = u8;
    pub const ResumeArg = struct {};
};
pub fn main() !void {
    const Task = @Task();
    std.debug.print("size={d} align={d}\n", .{ @sizeOf(Task), @alignOf(Task) });
    if (@sizeOf(Task) != 24) return error.HeadSizeDrifted;
    if (@alignOf(Task) != 8) return error.HeadAlignDrifted;
    std.debug.print("ok task-head-layout-u8\n", .{});
}
