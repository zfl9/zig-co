// error: ztask_traits.on_finish must take *@Task() as its second parameter
// The task is the only way into the hook (a hook is an ordinary function, so `@task()`
// is unavailable inside one); anything else leaves the hook with no task to inspect.
const std = @import("std");
pub const ztask_traits = struct {
    value: u32,
    pub const Result = u32;
    pub const ResumeArg = struct {};

    pub fn on_finish(self: *@This(), task: *u32) void {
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
