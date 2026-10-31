// error: ZTaskContext.on_finish must take *@This() and *@Task() as its two parameters
// The pass assembles the terminal call without re-reading this signature, so the argument count is
// fixed: receiver plus task, nothing else to feed.
const std = @import("std");
pub const ZTaskContext = struct {
    value: u32,
    pub const Result = u32;
    pub const ResumeArg = struct {};

    pub fn on_finish(self: *@This()) void {
        _ = self;
    }
};

zfn leaf() u32 {
    _ = @yield();
    return @task().ctx.value;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    _ = try @spawn(gpa, leaf, .{});
}
