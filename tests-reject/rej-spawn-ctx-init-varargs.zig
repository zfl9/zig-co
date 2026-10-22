// error: ZTaskContext.init must be neither generic nor variadic
// The spawn site assembles the `init` call from the declared parameters plus the `&task.ctx`
// receiver, and the fourth spawn argument supplies exactly the remaining ones; a variadic tail has
// no declared count, so nothing says what the tuple should carry. The generic half of this message
// is unreachable through this guard: a generic function always has a comptime parameter, and that
// is reported first, one check above.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};

    pub fn init(self: *@This(), ...) callconv(.c) void {
        _ = self;
    }
};

z_fn leaf() u32 {
    _ = @yield();
    return 1;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, leaf, .{}, .{});
    while (rt.state == .yielded) @resume(rt, .{});
}
