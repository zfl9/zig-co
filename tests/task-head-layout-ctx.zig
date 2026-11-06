const std = @import("std");
// [task head budget] An inline ctx body is part of the head; a single u32 field with the dominant
// u32 Result lands at 32 bytes. The constant is a budget for "context plus dominant result", not
// a layout oracle: the pass addresses fields by name and measures the head, so a context that
// grows changes this pin only when the budget itself changes.
pub const ZTaskContext = struct {
    value: u32 = 7,
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
pub fn main() !void {
    const Task = @Task();
    std.debug.print("size={d} align={d}\n", .{ @sizeOf(Task), @alignOf(Task) });
    if (@sizeOf(Task) != 32) return error.HeadSizeDrifted;
    if (@alignOf(Task) != 8) return error.HeadAlignDrifted;
    std.debug.print("ok task-head-layout-ctx\n", .{});
}
