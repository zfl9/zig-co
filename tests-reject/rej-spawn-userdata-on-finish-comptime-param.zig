// error: ztask_traits.on_finish must not take comptime parameters
// A comptime argument arrives as an interned value and the terminal call has none to pass;
// a hook spelled this way is a mistake rather than a deliberate generic.
const std = @import("std");
pub const ztask_traits = struct {
    value: u32,
    pub const Result = u32;
    pub const ResumeArg = struct {};

    pub fn on_finish(self: *@This(), comptime task: *@Task()) void {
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
