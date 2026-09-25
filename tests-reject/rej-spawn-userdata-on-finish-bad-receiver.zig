// error: ztask_traits.on_finish must take *@This() as its first parameter
// The receiver is the head field's own address, supplied by the terminal call; a hook that
// takes anything else would be called with a pointer it cannot use.
const std = @import("std");
pub const ztask_traits = struct {
    value: u32,
    pub const Result = u32;
    pub const ResumeArg = struct {};

    pub fn on_finish(self: *u32, task: *@Task()) void {
        _ = self;
        _ = task;
    }
};

z_fn leaf() u32 {
    _ = @yield();
    return @task().userdata.value;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    _ = try @spawn(gpa, leaf, .{});
}
