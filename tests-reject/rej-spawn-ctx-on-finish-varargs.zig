// error: ZTaskContext.on_finish must be neither generic nor variadic
// The lowering pass assembles the terminal hook call itself, on every route into a final state,
// with the two declared parameters and the `&task.ctx` receiver -- and it never re-reads the
// declaration while doing so. A variadic tail would leave that call's argument list undefined at
// the one place that cannot ask. As with `init`, the generic half of this message cannot be the one
// reported: a generic function carries a comptime parameter, which is refused one check earlier.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};

    pub fn on_finish(self: *@This(), task: *@Task(), ...) callconv(.c) void {
        _ = self;
        _ = task;
    }
};

z_fn leaf() u32 {
    _ = @yield();
    return 1;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, leaf, .{});
    while (rt.state == .yielded) @resume(rt, .{});
}
