const std = @import("std");
// [task head budget] Result=u64 moves the state union's payload to 8 bytes; with the 16-bit
// alignment field the head is 32 bytes (the old head was 40). The u16 field still saves the
// same 8 bytes because the state payload, not the alignment, is what forces the larger class.
pub const ZTaskContext = struct {
    pub const Result = u64;
    pub const ResumeArg = struct {};
};
pub fn main() !void {
    const Task = @Task();
    std.debug.print("size={d} align={d}\n", .{ @sizeOf(Task), @alignOf(Task) });
    if (@sizeOf(Task) != 32) return error.HeadSizeDrifted;
    if (@alignOf(Task) != 8) return error.HeadAlignDrifted;
    std.debug.print("ok task-head-layout-u64\n", .{});
}
