// error: @yield outside z_fn
// A hook is an ordinary function, so suspension inside one is refused by the existing
// gate (no new check needed); the terminal call runs to completion and never re-enters
// the driver.
const std = @import("std");
pub const ztask_traits = struct {
    value: u32,
    pub const Result = u32;
    pub const ResumeArg = struct {};

    pub fn on_finish(self: *@This(), task: *@Task()) void {
        _ = self;
        _ = task;
        _ = @yield();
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
