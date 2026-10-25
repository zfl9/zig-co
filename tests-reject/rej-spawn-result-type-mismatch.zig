// error: @spawn target must return Result 'u32', found 'bool'
// The spawn site compares the actor's declared return type against the module's
// ZTaskContext.Result, so a mismatch is reported where the task is created.
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

z_fn leaf(v: u32) bool {
    _ = @yield();
    return v != 0;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa_state.allocator();
    _ = try @spawn(a, leaf, .{@as(u32, 41)});
}
