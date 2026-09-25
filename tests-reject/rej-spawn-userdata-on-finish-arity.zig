// error: ztask_traits.on_finish must take *@This() and *@Task() as its two parameters
// The pass assembles the terminal call without re-reading this signature, so the arity is
// fixed: receiver plus task, nothing else to feed.
const std = @import("std");
pub const ztask_traits = struct {
    value: u32,
    pub const Result = u32;
    pub const ResumeArg = struct {};

    pub fn on_finish(self: *@This()) void {
        _ = self;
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
